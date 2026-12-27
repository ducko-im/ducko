import CoreVideo
import DuckoCore
import Foundation
import os
@preconcurrency import WebRTC

/// A display that exists in this process only, chosen as soon as anyone asks. It shows thin dark lines on pale green, as
/// fine as text, over which a dark bar moves down.
final class SyntheticScreenUnit: ScreenUnit {
    /// The content, before it is scaled to the frames.
    static let size = CGSize(width: 2560, height: 1440)
    private static let interval = DispatchTimeInterval.milliseconds(100)

    private struct State {
        var onEvent: (@Sendable (ScreenUnitEvent) -> Void)?
        var timer: (any DispatchSourceTimer)?
    }

    private let contentSize: CGSize
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let queue = DispatchQueue(label: "im.ducko.media.synthetic-screen")

    init(size: CGSize = SyntheticScreenUnit.size) {
        self.contentSize = size
    }

    func open(onEvent: @escaping @Sendable (ScreenUnitEvent) -> Void) {
        state.withLock { $0.onEvent = onEvent }
        queue.async { [contentSize] in
            onEvent(.chosen(ScreenContent(kind: .display, size: contentSize, frame: CGDisplayBounds(CGMainDisplayID()), windowID: nil)))
        }
    }

    func capture(in size: ScreenSize) {
        guard let onEvent = state.withLock({ $0.onEvent }) else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        var number = 0
        timer.setEventHandler {
            number += 1
            guard let buffer = Self.draw(size, number: number) else { return }
            onEvent(.frame(RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: buffer), rotation: ._0, timeStampNs: RTCVideoFrame.now)))
        }
        timer.schedule(deadline: .now(), repeating: Self.interval)
        timer.activate()
        let outdated = state.withLockUnchecked { state -> (any DispatchSourceTimer)? in
            guard state.onEvent != nil else { return timer }
            defer { state.timer = timer }
            return state.timer
        }
        outdated?.cancel()
    }

    func close() {
        let timer = state.withLockUnchecked { state in
            state.onEvent = nil
            defer { state.timer = nil }
            return state.timer
        }
        timer?.cancel()
    }

    private static func draw(_ size: ScreenSize, number: Int) -> CVPixelBuffer? {
        guard let buffer = CVPixelBuffer.biplanar(width: size.width, height: size.height),
              CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let brightness = CVPixelBufferGetBaseAddressOfPlane(buffer, 0), let colors = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
        let barHeight = max(2, size.height / 40)
        let bar = number * barHeight % size.height
        for row in 0 ..< size.height {
            let isDark = row % 16 < 2 || (bar ..< bar + barHeight).contains(row)
            memset(brightness + row * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), isDark ? 40 : 210, size.width)
        }
        memset(colors, 90, CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * size.height / 2)
        return buffer
    }
}
