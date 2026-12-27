import AppKit
import CoreVideo
import Foundation
import ScreenCaptureKit
import Synchronization
import Testing
@preconcurrency import WebRTC
@testable import DuckoCore
@testable import DuckoMedia

/// A picker and a capture that a test plays. It reports what it is told to, whether anyone still wants that or not, like a
/// system that hangs and then goes on.
final class ScreenScript: ScreenUnit {
    private struct State {
        var onEvent: (@Sendable (ScreenUnitEvent) -> Void)?
        var captures: [ScreenSize] = []
        var isClosed = false
    }

    private let state = Mutex(State())

    /// The sizes of the frames it was asked for.
    var captures: [ScreenSize] { state.withLock(\.captures) }
    var isClosed: Bool { state.withLock(\.isClosed) }

    func open(onEvent: @escaping @Sendable (ScreenUnitEvent) -> Void) {
        state.withLock { $0.onEvent = onEvent }
    }

    func capture(in size: ScreenSize) {
        state.withLock { $0.captures.append(size) }
    }

    func close() {
        state.withLock { $0.isClosed = true }
    }

    func report(_ event: ScreenUnitEvent) {
        state.withLock { $0.onEvent }?(event)
    }

    func choose(_ kind: CallScreenKind = .window) {
        report(.chosen(ScreenContent(kind: kind, size: CGSize(width: 1000, height: 600), frame: CGRect(x: 10, y: 20, width: 500, height: 300), windowID: kind == .window ? 1 : nil)))
    }

    func sendFrame() throws {
        let buffer = try #require(CVPixelBuffer.black(width: 1000, height: 600))
        report(.frame(RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: buffer), rotation: ._0, timeStampNs: RTCVideoFrame.now)))
    }
}

/// What a screen reported, and how many frames got out of it.
private final class ScreenLog: Sendable {
    private let log = Mutex<[CallScreenEvent]>([])
    private let count = Atomic(0)
    /// Keeps the frames coming.
    private let watch = Mutex<VideoPictureWatch?>(nil)

    init(_ screen: SharedScreen) {
        Task { [self, stream = screen.events] in
            for await event in stream {
                log.withLock { $0.append(event) }
            }
        }
        let watch = (screen.picture as? VideoPicture)?.watch { [weak self] _ in self?.count.add(1, ordering: .relaxed) }
        self.watch.withLock { $0 = watch }
    }

    var events: [CallScreenEvent] { log.withLock(\.self) }
    var frames: Int { count.load(ordering: .relaxed) }
}

struct SharedScreenTests {
    private static let patient = SharedScreen.Limits(start: .seconds(3600), resizing: .milliseconds(20))

    /// A screen whose user chose a window, and which runs.
    private func running(_ script: ScreenScript) async throws -> (screen: SharedScreen, log: ScreenLog) {
        let screen = SharedScreen(script, limits: Self.patient)
        let log = ScreenLog(screen)
        script.choose()
        try script.sendFrame()
        try await soon("The screen does not run") { log.events == [.chosen(.window), .running] }
        return (screen, log)
    }

    // MARK: - Choosing

    @Test func `nothing is captured before the user chose, and only the first frame begins the picture`() async throws {
        let script = ScreenScript()
        let screen = SharedScreen(script, limits: Self.patient)
        let log = ScreenLog(screen)
        #expect(script.captures.isEmpty)
        #expect(screen.place.frame == nil)

        script.choose(.display)
        #expect(script.captures == [ScreenSize(fitting: CGSize(width: 1000, height: 600))])
        #expect(screen.place.frame == CGRect(x: 10, y: 20, width: 500, height: 300))
        #expect(screen.place.windowID == nil)
        try await soon("The choice was not reported") { log.events == [.chosen(.display)] }
        try script.sendFrame()

        try await soon("The screen does not run") { log.events == [.chosen(.display), .running] }
        #expect(log.frames == 1)
        screen.close()
        #expect(script.isClosed)
    }

    /// The picker is never shown: closing the unit, before the main actor does anything else, calls that off.
    @MainActor
    @Test func `the first choice in the picker counts, and closing the picker ends only a screen without one`() {
        final class Filter: SCContentFilter {
            private let rect: CGRect

            init(_ rect: CGRect) {
                self.rect = rect
                super.init()
            }

            override var contentRect: CGRect { rect }
            override var pointPixelScale: Float { 2 }
            override var style: SCShareableContentStyle { .none }
            override var includedDisplays: [SCDisplay] { [] }
        }
        let first = CGRect(x: 10, y: 20, width: 500, height: 300)
        let events = Mutex<[String]>([])
        func open() -> SystemScreenUnit {
            let unit = SystemScreenUnit()
            unit.open { event in
                switch event {
                case let .chosen(content): events.withLock { $0.append("chosen \(content.size) \(content.frame ?? .zero)") }
                case let .ended(ending): events.withLock { $0.append("ended \(ending)") }
                case .frame, .resized, .moved: events.withLock { $0.append("other") }
                }
            }
            return unit
        }

        let unit = open()
        unit.contentSharingPicker(.shared, didUpdateWith: Filter(first), for: nil)
        unit.contentSharingPicker(.shared, didUpdateWith: Filter(CGRect(x: 0, y: 0, width: 640, height: 480)), for: nil)
        unit.contentSharingPicker(.shared, didCancelFor: nil)
        unit.close()
        let abandoned = open()
        abandoned.contentSharingPicker(.shared, didCancelFor: nil)
        abandoned.close()

        #expect(events.withLock(\.self) == ["chosen \(CGSize(width: 1000, height: 600)) \(first)", "ended byUser"])
    }

    @Test func `a picker that answers after the end starts no capture`() throws {
        let script = ScreenScript()
        let screen = SharedScreen(script, limits: Self.patient)
        let log = ScreenLog(screen)

        screen.close()
        script.choose()
        try script.sendFrame()

        #expect(script.captures.isEmpty)
        #expect(log.frames == 0)
        #expect(screen.place.frame == nil)
    }

    // MARK: - The End

    @Test(arguments: [CallScreenEnding.byUser, .contentGone, .bySystem])
    func `when the system ends the capture, the picture ends and the reason is told once`(ending: CallScreenEnding) async throws {
        let script = ScreenScript()
        let (screen, log) = try await running(script)

        script.report(.ended(ending))
        script.report(.ended(.failed))
        try script.sendFrame()

        try await soon("The end was not reported") { log.events.last == .ended(ending) }
        #expect(log.events.count == 3)
        #expect(log.frames == 1)
        #expect((screen.picture as? VideoPicture)?.latest == nil)
        #expect(script.isClosed)
    }

    @Test func `closing lets no further frame out while the system goes on`() async throws {
        let script = ScreenScript()
        let (screen, log) = try await running(script)

        screen.close()
        try script.sendFrame()

        #expect(log.frames == 1)
        #expect((screen.picture as? VideoPicture)?.latest == nil)
    }

    @Test func `a capture that does not begin in time ends the screen`() async throws {
        let script = ScreenScript()
        let screen = SharedScreen(script, limits: SharedScreen.Limits(start: .milliseconds(50), resizing: .zero))
        let log = ScreenLog(screen)
        script.choose()

        try await soon("The delay was not reported") { log.events.last == .ended(.failed) }
        #expect(script.isClosed)
        try script.sendFrame()
        #expect(log.frames == 0)
        withExtendedLifetime(screen) {}
    }

    // MARK: - Size and Place

    @Test func `the capture takes the size a window has after it was resized, and not each one on the way`() async throws {
        let script = ScreenScript()
        let (screen, log) = try await running(script)

        for step in 1 ... 20 {
            script.report(.resized(CGSize(width: 1000 + step * 10, height: 600)))
        }

        try await soon("The size was not followed") { script.captures.last == ScreenSize(fitting: CGSize(width: 1200, height: 600)) }
        #expect(script.captures.count < 5)
        #expect(log.events == [.chosen(.window), .running])
        screen.close()
    }

    @Test func `a difference that rounding makes changes nothing`() async throws {
        let script = ScreenScript()
        let (screen, _) = try await running(script)

        script.report(.resized(CGSize(width: 1001.4, height: 598.9)))

        try await Task.sleep(for: .milliseconds(200))
        #expect(script.captures.count == 1)
        screen.close()
    }

    @Test func `the place follows the window until the screen ends`() async throws {
        let script = ScreenScript()
        let (screen, _) = try await running(script)
        var frames = screen.place.frames().makeAsyncIterator()
        #expect(await frames.next() == CGRect(x: 10, y: 20, width: 500, height: 300))

        script.report(.moved(CGRect(x: 40, y: 20, width: 500, height: 300)))
        #expect(await frames.next() == CGRect(x: 40, y: 20, width: 500, height: 300))
        script.report(.moved(nil))
        #expect(await frames.next() == .some(nil))
        #expect(screen.place.frame == nil)

        screen.close()
        #expect(await frames.next() == nil)
    }

    /// One in the Dock or on another Space is on no screen either.
    @MainActor
    @Test func `a window that is on no screen is not taken for a closed one`() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 100), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let target = try ScreenPlaceWatch.Target.window(#require(CGWindowID(exactly: window.windowNumber)))

        #expect(ScreenPlaceWatch.look(for: target) == .at(nil))
    }

    @Test func `a window that is gone is reported as gone`() {
        #expect(ScreenPlaceWatch.look(for: .window(.max)) == .gone)
    }

    /// The hardware encoder gives nothing for frames of more than 36864 blocks.
    @Test(arguments: [
        (CGSize(width: 1728, height: 1117), 1728, 1116), (CGSize(width: 3840, height: 2160), 3840, 2160), (CGSize(width: 5120, height: 2880), 3840, 2160),
        (CGSize(width: 6016, height: 3384), 3840, 2160), (CGSize(width: 5120, height: 3200), 3840, 2400), (CGSize(width: 0, height: 0), 2, 2)
    ])
    func `frames have the size of the content, at most 3840 wide and even`(content: CGSize, width: Int, height: Int) {
        let size = ScreenSize(fitting: content)

        #expect(size.width == width)
        #expect(size.height == height)
    }

    @Test(arguments: [CGSize(width: 2880, height: 5120), CGSize(width: 3840, height: 2560), CGSize(width: 1000, height: 20000)])
    func `a tall display or window is scaled down to what the hardware encodes, in its own shape`(content: CGSize) {
        let size = ScreenSize(fitting: content)

        #expect((size.width + 15) / 16 * ((size.height + 15) / 16) <= 36864)
        #expect(size.width * size.height > 8_500_000)
        #expect(abs(Double(size.width) / Double(size.height) / (content.width / content.height) - 1) < 0.005)
    }
}
