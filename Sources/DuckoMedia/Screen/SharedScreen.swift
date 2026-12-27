import CoreGraphics
import DuckoCore
import Foundation
import Logging
import os
@preconcurrency import WebRTC

private let log = Logger(label: "im.ducko.media.screen")

/// The screen the user shares, until it is closed. Whether a frame gets out is decided here, under a lock and without the
/// system, so closing it works at once in any state. The system's capture follows as soon as it can.
final class SharedScreen: CallScreen {
    struct Limits {
        /// How long the capture of what the user chose may take to begin.
        var start = Duration.seconds(10)
        /// How long the capture keeps its size while a window is being resized. Until then the window is shown whole within the
        /// old size, so that a picture is never stretched and the encoder does not begin anew with each step.
        var resizing = Duration.milliseconds(300)
    }

    private struct State {
        var size: ScreenSize?
        /// The size the content has now, while the capture still has another.
        var nextSize: ScreenSize?
        var isResizing = false
        /// Whether a frame came.
        var isRunning = false
        var hasEnded = false
    }

    let events: AsyncStream<CallScreenEvent>
    private let continuation: AsyncStream<CallScreenEvent>.Continuation
    private let frames = VideoPicture()
    private let location = ScreenPlace()
    private let limits: Limits
    private let unit: any ScreenUnit
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(_ unit: any ScreenUnit, limits: Limits = Limits()) {
        (self.events, self.continuation) = AsyncStream.makeStream()
        self.unit = unit
        self.limits = limits
        unit.open { [weak self] in self?.take($0) }
    }

    deinit {
        close()
    }

    // MARK: - CallScreen

    var picture: any CallPicture {
        frames
    }

    var place: any CallScreenPlace {
        location
    }

    func close() {
        guard end() else { return }
        log.debug("The screen is closed")
        continuation.finish()
    }

    // MARK: - What the Unit Reports

    private func take(_ event: ScreenUnitEvent) {
        switch event {
        case let .chosen(content): begin(with: content)
        case let .frame(frame): take(frame)
        case let .resized(size): follow(ScreenSize(fitting: size))
        case let .moved(frame): location.move(to: frame)
        case let .ended(ending): end(as: ending)
        }
    }

    private func begin(with content: ScreenContent) {
        let size = ScreenSize(fitting: content.size)
        let isWanted = state.withLock { state in
            state.size = size
            return !state.hasEnded
        }
        guard isWanted else { return }
        location.show(content)
        continuation.yield(.chosen(content.kind))
        unit.capture(in: size)
        Task { [weak self, limits] in
            try? await Task.sleep(for: limits.start)
            guard let self, state.withLock({ !$0.isRunning }) else { return }
            end(as: .failed)
        }
    }

    private func take(_ frame: RTCVideoFrame) {
        let wasRunning = state.withLock { state -> Bool? in
            guard !state.hasEnded else { return nil }
            defer { state.isRunning = true }
            return state.isRunning
        }
        guard let wasRunning else { return }
        frames.show(frame)
        if !wasRunning { continuation.yield(.running) }
    }

    private func follow(_ size: ScreenSize) {
        let begins = state.withLock { state in
            guard !state.hasEnded, let current = state.size else { return false }
            state.nextSize = size.isClose(to: current) ? nil : size
            guard state.nextSize != nil, !state.isResizing else { return false }
            state.isResizing = true
            return true
        }
        guard begins else { return }
        Task { [weak self, limits] in
            try? await Task.sleep(for: limits.resizing)
            self?.resize()
        }
    }

    private func resize() {
        let next = state.withLock { state -> ScreenSize? in
            state.isResizing = false
            guard !state.hasEnded, let size = state.nextSize else { return nil }
            state.nextSize = nil
            state.size = size
            return size
        }
        if let next { unit.capture(in: next) }
    }

    // MARK: - The End

    private func end(as ending: CallScreenEnding) {
        guard end() else { return }
        log.debug("Sharing ended: \(ending)")
        continuation.yield(.ended(ending))
        continuation.finish()
    }

    /// Lets nothing out any more. Returns `false` when that was so before.
    private func end() -> Bool {
        let hadEnded = state.withLock { state in
            defer { state.hasEnded = true }
            return state.hasEnded
        }
        guard !hadEnded else { return false }
        frames.end()
        location.end()
        unit.close()
        return true
    }
}

final class ScreenPlace: CallScreenPlace {
    private let value = LatestValue<CGRect?>()
    private let window = OSAllocatedUnfairLock<CGWindowID?>(initialState: nil)

    var frame: CGRect? {
        value.value.flatMap(\.self)
    }

    var windowID: CGWindowID? {
        window.withLock(\.self)
    }

    func frames() -> AsyncStream<CGRect?> {
        value.values()
    }

    func show(_ content: ScreenContent) {
        window.withLock { $0 = content.windowID }
        value.set(content.frame)
    }

    func move(to frame: CGRect?) {
        value.set(frame)
    }

    func end() {
        value.end()
    }
}
