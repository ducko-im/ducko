import CoreVideo
import DuckoCore
import os
@preconcurrency import WebRTC

/// What a call sends as the picture of its camera or its screen: the frames of that while it is shown, and after that black
/// ones for half a second, so that no app keeps the last picture.
final class VideoFeed: Sendable {
    private static let darkFrameCount = 8
    private static let darkFrameInterval = Duration.milliseconds(66)
    /// The encoder needs a few frames until a picture that stands still is sharp.
    private static let sharpeningFrameCount = 5
    private static let sharpeningInterval = Duration.milliseconds(200)
    /// How long a peer waits at most that lost the picture, or began to watch, while nothing moves.
    private static let stillInterval = Duration.seconds(1)

    private struct Format {
        let width: Int
        let height: Int
        let rotation: RTCVideoRotation

        func hasSameSize(as other: Format?) -> Bool {
            width == other?.width && height == other?.height
        }
    }

    private struct State {
        /// The video that carries the picture or the last black frames.
        var contentName: String?
        /// Grows with every change, so that a frame meant for an earlier state goes nowhere.
        var run = 0
        var watch: VideoPictureWatch?
        var source: RTCVideoSource?
        /// The format of the last frame, which the black ones take.
        var format: Format?
        /// The format of the camera's frames that `source` is set up for.
        var limitedFormat: Format?
        var hasEnded = false
    }

    let kind: CallVideoKind
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    init(_ kind: CallVideoKind) {
        self.kind = kind
    }

    /// The video whose sender needs the feed's track, or `nil` when no sender does.
    var contentName: String? {
        state.withLock { $0.contentName }
    }

    /// Whether a picture is shown now, and not the black frames after one.
    var isShowing: Bool {
        state.withLock { $0.watch != nil }
    }

    /// Sends into `source` from now on.
    func use(_ source: RTCVideoSource) {
        state.withLockUnchecked { $0.source = source }
    }

    func show(_ picture: VideoPicture, in contentName: String) {
        let run = state.withLockUnchecked { state -> Int? in
            guard !state.hasEnded else { return nil }
            state.run += 1
            state.contentName = contentName
            state.format = nil
            return state.run
        }
        guard let run else { return }
        let watch = picture.watch { [weak self] in self?.send($0, in: run) }
        // Released outside the lock, where it takes the picture's own one.
        let previous = state.withLockUnchecked { state -> VideoPictureWatch? in
            guard state.run == run else { return watch }
            defer { state.watch = watch }
            return state.watch
        }
        withExtendedLifetime(previous) {}
        switch kind {
        case .camera: break
        case .screen: Task { await repeatStills(of: picture, in: run) }
        }
    }

    /// Lets no further frame of the picture out, and sends the black ones. Calls `onDark` after the last one, when no sender needs
    /// the track any more.
    func hide(onDark: @escaping @Sendable () async -> Void) {
        let (run, previous) = state.withLockUnchecked { state -> (Int?, VideoPictureWatch?) in
            guard state.watch != nil else { return (nil, nil) }
            state.run += 1
            defer { state.watch = nil }
            return (state.run, state.watch)
        }
        withExtendedLifetime(previous) {}
        guard let run else { return }
        Task {
            guard await darken(in: run) else { return }
            await onDark()
        }
    }

    func end() {
        let previous = state.withLockUnchecked { state -> VideoPictureWatch? in
            state.run += 1
            state.hasEnded = true
            state.contentName = nil
            state.source = nil
            defer { state.watch = nil }
            return state.watch
        }
        withExtendedLifetime(previous) {}
    }

    private func send(_ frame: RTCVideoFrame, in run: Int) {
        let source = state.withLockUnchecked { state -> RTCVideoSource? in
            guard state.run == run else { return nil }
            let format = Format(width: Int(frame.width), height: Int(frame.height), rotation: frame.rotation)
            state.format = format
            if case .camera = kind, let source = state.source, !format.hasSameSize(as: state.limitedFormat) {
                state.limitedFormat = format
                source.limitCamera(width: format.width, height: format.height)
            }
            return state.source
        }
        source?.capture(frame)
    }

    /// Sends the last frame of `picture` again while no other comes. A screen on which nothing moves gives none, and the encoder
    /// makes a new picture for a peer only out of a frame.
    @concurrent
    private func repeatStills(of picture: VideoPicture, in run: Int) async {
        var last: RTCVideoFrame?
        var count = 0
        while true {
            try? await Task.sleep(for: count < Self.sharpeningFrameCount ? Self.sharpeningInterval : Self.stillInterval)
            guard state.withLock({ $0.run == run }) else { return }
            let latest = picture.latest
            count = latest === last ? count + 1 : 0
            last = latest
            guard count > 0, let latest else { continue }
            send(RTCVideoFrame(buffer: latest.buffer, rotation: latest.rotation, timeStampNs: RTCVideoFrame.now), in: run)
        }
    }

    /// Returns whether nothing is shown again meanwhile.
    @concurrent
    private func darken(in run: Int) async -> Bool {
        let format = state.withLockUnchecked { $0.run == run ? $0.format : nil }
        if let format, let black = CVPixelBuffer.black(width: format.width, height: format.height) {
            for _ in 0 ..< Self.darkFrameCount {
                let source = state.withLockUnchecked { $0.run == run ? $0.source : nil }
                guard let source else { break }
                source.capture(RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: black), rotation: format.rotation, timeStampNs: RTCVideoFrame.now))
                try? await Task.sleep(for: Self.darkFrameInterval)
            }
        }
        return state.withLock { state in
            guard state.run == run else { return false }
            state.contentName = nil
            return true
        }
    }
}

private extension RTCVideoSource {
    /// Has the source scale a camera's frames of this size down to what fits into 1280 by 720 pixels, or 720 by 1280. It crops
    /// whatever has another shape than it is asked for.
    func limitCamera(width: Int, height: Int) {
        let scale = min(1, 1280 / Double(max(width, height)), 720 / Double(min(width, height)))
        adaptOutputFormat(toWidth: Int32((Double(width) * scale).rounded()), height: Int32((Double(height) * scale).rounded()), fps: 30)
    }

    func capture(_ frame: RTCVideoFrame) {
        capturer(RTCVideoCapturer(delegate: self), didCapture: frame)
    }
}

extension CVPixelBuffer {
    /// An empty frame in the format of the cameras: brightness, then color at half the size.
    static func biplanar(width: Int, height: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attributes, &buffer)
        return buffer
    }

    static func black(width: Int, height: Int) -> CVPixelBuffer? {
        guard let buffer = biplanar(width: width, height: height), CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for (plane, value) in [(0, Int32(16)), (1, 128)] {
            guard let start = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else { return nil }
            memset(start, value, CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane))
        }
        return buffer
    }
}
