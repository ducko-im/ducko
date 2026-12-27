import CoreMedia
import DuckoCore
import Foundation
import Logging
import os
@preconcurrency import ScreenCaptureKit
@preconcurrency import WebRTC

private let log = Logger(label: "im.ducko.media.screen")

/// Captures with ScreenCaptureKit what the user picks in the system's own picker. That picker alone gives Ducko access, to
/// nothing but the choice. The user can stop in the system's menu, too.
final class SystemScreenUnit: NSObject, ScreenUnit {
    private static let frameRate: CMTimeScale = 30
    private static let lockNotification = Notification.Name("com.apple.screenIsLocked")
    /// The picker belongs to the whole app. A unit that is done leaves it alone once another one asks.
    @MainActor private weak static var asking: SystemScreenUnit?

    private struct State {
        var onEvent: (@Sendable (ScreenUnitEvent) -> Void)?
        /// What the user chose first, which counts. Nothing says that the picker never reports a second choice.
        var filter: SCContentFilter?
        var stream: SCStream?
        var place: ScreenPlaceWatch?
        var frame: CGRect?
        /// The pixels to a point of the display that `frame` is on.
        var scale: CGFloat = 1
        var lockObservation: (any NSObjectProtocol)?
        var isClosed = false
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    /// Calls into ScreenCaptureKit can block.
    private let queue = DispatchQueue(label: "im.ducko.media.screen", qos: .userInitiated)
    private let frameQueue = DispatchQueue(label: "im.ducko.media.screen-frames", qos: .userInteractive)

    private func report(_ event: ScreenUnitEvent) {
        state.withLock { $0.isClosed ? nil : $0.onEvent }?(event)
    }

    private var isClosed: Bool {
        state.withLock { $0.isClosed }
    }

    // MARK: - ScreenUnit

    func open(onEvent: @escaping @Sendable (ScreenUnitEvent) -> Void) {
        let lockObservation = DistributedNotificationCenter.default().addObserver(forName: Self.lockNotification, object: nil, queue: nil) { [weak self] _ in
            self?.report(.ended(.locked))
        }
        state.withLockUnchecked { state in
            state.onEvent = onEvent
            state.lockObservation = lockObservation
        }
        Task { await present() }
    }

    func capture(in size: ScreenSize) {
        queue.async { [self] in
            let (filter, stream) = state.withLockUnchecked { ($0.filter, $0.stream) }
            guard let filter else { return }
            let configuration = SCStreamConfiguration(size: size, frameRate: Self.frameRate)
            if let stream {
                stream.updateConfiguration(configuration) { error in
                    if let error { log.debug("The capture keeps its old size: \(error)") }
                }
            } else {
                start(filter, with: configuration)
            }
        }
    }

    func close() {
        let (stream, place, lockObservation) = state.withLockUnchecked { state in
            state.isClosed = true
            defer {
                state.stream = nil
                state.place = nil
                state.filter = nil
                state.onEvent = nil
                state.lockObservation = nil
            }
            return (state.stream, state.place, state.lockObservation)
        }
        withExtendedLifetime(place) {}
        if let lockObservation { DistributedNotificationCenter.default().removeObserver(lockObservation) }
        if let stream {
            queue.async { stream.stopCapture { _ in } }
        }
        Task { await dismiss() }
    }

    // MARK: - The Picker

    @MainActor
    private func present() {
        guard !isClosed else { return }
        let picker = SCContentSharingPicker.shared
        var configuration = picker.defaultConfiguration
        configuration.allowedPickerModes = [.singleWindow, .singleDisplay]
        // The system's menu would else add further windows whatever the modes say, and ask for access to the whole screen.
        configuration.allowsChangingSelectedContent = false
        picker.defaultConfiguration = configuration
        picker.maximumStreamCount = 1
        Self.asking = self
        picker.add(self)
        picker.isActive = true
        picker.present()
    }

    @MainActor
    private func dismiss() {
        let picker = SCContentSharingPicker.shared
        picker.remove(self)
        guard Self.asking === self || Self.asking == nil else { return }
        Self.asking = nil
        picker.isActive = false
    }

    // MARK: - The Stream

    private func start(_ filter: SCContentFilter, with configuration: SCStreamConfiguration) {
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: frameQueue)
        } catch {
            return end(after: error, otherwise: .failed)
        }
        let isWanted = state.withLockUnchecked { state in
            guard !state.isClosed else { return false }
            state.stream = stream
            return true
        }
        guard isWanted else { return }
        stream.startCapture { [self] error in
            if let error {
                end(after: error, otherwise: .failed)
            } else if isClosed {
                // Closing came before there was anything to stop.
                queue.async { stream.stopCapture { _ in } }
            }
        }
    }

    /// Reports the end that `error` stands for, or `ending` when it does not say.
    private func end(after error: any Error, otherwise ending: CallScreenEnding) {
        log.debug("The capture ended: \(error)")
        report(.ended(CallScreenEnding(error) ?? ending))
    }
}

extension SystemScreenUnit: SCContentSharingPickerObserver {
    func contentSharingPicker(_: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for _: SCStream?) {
        let scale = CGFloat(filter.pointPixelScale)
        let isFirst = state.withLockUnchecked { state in
            guard !state.isClosed, state.filter == nil else { return false }
            state.filter = filter
            state.scale = scale
            return true
        }
        guard isFirst else { return }
        let target = ScreenPlaceWatch.Target(filter)
        let size = CGSize(width: filter.contentRect.width * scale, height: filter.contentRect.height * scale)
        report(.chosen(ScreenContent(kind: filter.style == .window ? .window : .display, size: size, frame: filter.contentRect, windowID: target.windowID)))
        let watch = ScreenPlaceWatch(target) { [weak self] place in
            switch place {
            case let .at(frame):
                self?.noteScale(at: frame)
                self?.report(.moved(frame))
            case .gone: self?.report(.ended(.contentGone))
            }
        }
        state.withLock { $0.place = $0.isClosed ? nil : watch }
    }

    /// A window can go to a display with another scale.
    private func noteScale(at frame: CGRect?) {
        guard let frame, state.withLock({ $0.frame != frame }) else { return }
        let scale = ScreenPlaceWatch.scale(at: frame)
        state.withLock { state in
            state.frame = frame
            state.scale = scale ?? state.scale
        }
    }

    func contentSharingPicker(_: SCContentSharingPicker, didCancelFor _: SCStream?) {
        if state.withLockUnchecked({ $0.filter == nil }) { report(.ended(.byUser)) }
    }

    func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        end(after: error, otherwise: .failed)
    }
}

extension SystemScreenUnit: SCStreamOutput, SCStreamDelegate {
    func stream(_: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
        report(.frame(RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: buffer), rotation: ._0, timeStampNs: RTCVideoFrame.now)))
        if let size = sample.sizeOfCapturedContent {
            let scale = state.withLock(\.scale)
            report(.resized(CGSize(width: size.width * scale, height: size.height * scale)))
        }
    }

    func stream(_: SCStream, didStopWithError error: any Error) {
        let target = state.withLockUnchecked { $0.place?.target }
        // The system says that the user stopped also when the shared window was closed.
        if let target, ScreenPlaceWatch.look(for: target) == .gone { report(.ended(.contentGone)) }
        end(after: error, otherwise: .bySystem)
    }

    /// All shared windows were closed.
    func streamDidBecomeInactive(_: SCStream) {
        report(.ended(.contentGone))
    }
}

private extension SCStreamConfiguration {
    /// Sound is not captured, neither the Mac's nor the microphone's.
    convenience init(size: ScreenSize, frameRate: CMTimeScale) {
        self.init()
        width = size.width
        height = size.height
        minimumFrameInterval = CMTime(value: 1, timescale: frameRate)
        pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        captureResolution = .best
        // While a window has another shape than the frames, the rest of them is black.
        preservesAspectRatio = true
        backgroundColor = .black
        ignoreShadowsSingleWindow = true
        capturesAudio = false
        captureMicrophone = false
    }
}

private extension CallScreenEnding {
    init?(_ error: any Error) {
        switch (error as? SCStreamError)?.code {
        case .userStopped: self = .byUser
        case .userDeclined, .missingEntitlements: self = .notAllowed
        case .noWindowList, .noDisplayList, .noCaptureSource: self = .contentGone
        case .failedToStart: self = .failed
        default: return nil
        }
    }
}

private extension CMSampleBuffer {
    /// The size of what the frame shows, in points and before it was scaled to fit. The scale factor beside it is no help: it grows
    /// where the frame has room for more pixels than the display.
    var sizeOfCapturedContent: CGSize? {
        let attachments = CMSampleBufferGetSampleAttachmentsArray(self, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]]
        guard let info = attachments?.first, let rect = (info[.contentRect] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }),
              let contentScale = info[.contentScale] as? CGFloat, contentScale > 0 else { return nil }
        return CGSize(width: rect.width / contentScale, height: rect.height / contentScale)
    }
}
