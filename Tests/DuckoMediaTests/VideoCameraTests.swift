import CoreVideo
import DuckoTestSupport
import Foundation
import Synchronization
import Testing
@preconcurrency import WebRTC
@testable import DuckoCore
@testable import DuckoMedia

/// Cameras whose hardware a test plays.
private final class CameraScript: CameraDirectory {
    private struct State {
        var cameras = [CallCameraDevice(id: "a", name: "A"), CallCameraDevice(id: "b", name: "B")]
        var started: [String] = []
        var stopped = 0
        var refuses = false
        var onFrame: [@Sendable (RTCVideoFrame) -> Void] = []
        var onChange: (@Sendable () -> Void)?
        var held: Moment?
        var isWaiting = false
    }

    enum Moment {
        case lookup, start, stop
    }

    private final class Observation: CameraObservation {}

    private let state = Mutex(State())
    private let gate = DispatchSemaphore(value: 0)

    init(holdingAt held: Moment? = nil) {
        if let held { hold(at: held) }
    }

    var started: [String] { state.withLock(\.started) }
    var stopped: Int { state.withLock(\.stopped) }
    var isWaiting: Bool { state.withLock(\.isWaiting) }

    func refuse(_ refuses: Bool) {
        state.withLock { $0.refuses = refuses }
    }

    /// Has the hardware hang at `moment` until `letGo()`.
    func hold(at moment: Moment) {
        state.withLock { $0.held = moment }
    }

    func letGo() {
        gate.signal()
    }

    /// Has the camera that was started as the `index`th deliver a frame.
    func sendFrame(from index: Int) throws {
        let onFrame = state.withLock { $0.onFrame[index] }
        let buffer = try #require(CVPixelBuffer.black(width: 64, height: 36))
        onFrame(RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: buffer), rotation: ._0, timeStampNs: RTCVideoFrame.now))
    }

    func setCameras(_ ids: String...) {
        let onChange = state.withLock { state in
            state.cameras = ids.map { CallCameraDevice(id: $0, name: $0.uppercased()) }
            return state.onChange
        }
        onChange?()
    }

    func cameras() -> [CallCameraDevice] {
        hang(at: .lookup)
        return state.withLock(\.cameras)
    }

    func standardCameraID() -> String? { cameras().first?.id }

    func observeChanges(_ onChange: @escaping @Sendable () -> Void) -> any CameraObservation {
        state.withLock { $0.onChange = onChange }
        return Observation()
    }

    func open(_ id: String? = nil, limits: VideoCamera.Limits = .init()) -> VideoCamera {
        VideoCamera(id, directory: self, limits: limits) { ScriptedCameraUnit(script: self) }
    }

    fileprivate func start(_ camera: CallCameraDevice, onFrame: @escaping @Sendable (RTCVideoFrame) -> Void) throws(CameraUnitError) {
        hang(at: .start)
        let refuses = state.withLock { state in
            state.started.append(camera.id)
            state.onFrame.append(onFrame)
            return state.refuses
        }
        if refuses { throw .refused("test") }
    }

    fileprivate func stop() {
        hang(at: .stop)
        state.withLock { $0.stopped += 1 }
    }

    private func hang(at moment: Moment) {
        let isHeld = state.withLock { state in
            guard state.held == moment else { return false }
            state.isWaiting = true
            return true
        }
        guard isHeld else { return }
        gate.wait()
        gate.signal()
    }
}

private final class ScriptedCameraUnit: CameraUnit {
    private let script: CameraScript

    init(script: CameraScript) {
        self.script = script
    }

    func start(_ camera: CallCameraDevice, onFrame: @escaping @Sendable (RTCVideoFrame) -> Void) throws(CameraUnitError) {
        try script.start(camera, onFrame: onFrame)
    }

    func stop() {
        script.stop()
    }
}

/// What a camera reported.
private final class CameraLog: Sendable {
    private let events = Mutex<[CallCameraEvent]>([])

    init(_ camera: VideoCamera) {
        Task { [self, stream = camera.events] in
            for await event in stream {
                events.withLock { $0.append(event) }
            }
        }
    }

    var states: [CallCameraState] {
        events.withLock { $0.compactMap { if case let .stateChanged(state) = $0 { state } else { nil } } }
    }

    var state: CallCameraState? {
        states.last
    }

    var devices: CallCameraDevices? {
        events.withLock { $0.reversed().lazy.compactMap { if case let .devicesChanged(devices) = $0 { devices } else { nil } }.first }
    }
}

struct VideoCameraTests {
    @Test func `a camera reports what there is and runs from its first frame on`() async throws {
        let script = CameraScript()
        let camera = script.open("b")
        let log = CameraLog(camera)
        try await soon("The camera did not start") { script.started == ["b"] }
        #expect(log.state != .running)

        try script.sendFrame(from: 0)

        try await soon("The camera does not run") { log.state == .running }
        #expect(camera.picture.size == CGSize(width: 64, height: 36))
        #expect(log.devices?.camera?.id == "b")
        #expect(log.devices?.cameras.count == 2)
        camera.close()
        try await soon("The hardware goes on") { script.stopped == 1 }
    }

    enum Hang: CaseIterable {
        case start, stop
    }

    @Test(arguments: Hang.allCases)
    func `closing works at once while the hardware hangs, and stops that when it comes back`(hang: Hang) async throws {
        let script = CameraScript(holdingAt: hang == .start ? .start : .stop)
        let camera = script.open()
        if hang == .start {
            try await soon("The hardware does not hang") { script.isWaiting }
        } else {
            try await soon("The camera did not start") { script.started == ["a"] }
        }
        let count = Counter()
        let watch = try #require(camera.picture as? VideoPicture).watch { _ in count.increment() }

        camera.close()

        if hang == .start { script.letGo() }
        try await soon("The camera did not start") { script.started == ["a"] }
        try script.sendFrame(from: 0)
        #expect(count.value == 0)
        script.letGo()
        try await soon("The hardware goes on") { script.stopped == 1 }
        withExtendedLifetime(watch) {}
    }

    @Test func `a closed camera keeps no picture for whoever looks later`() async throws {
        let script = CameraScript()
        let camera = script.open()
        try await soon("The camera did not start") { script.started == ["a"] }
        try script.sendFrame(from: 0)

        camera.close()

        let count = Counter()
        let watch = try #require(camera.picture as? VideoPicture).watch { _ in count.increment() }
        #expect(count.value == 0)
        withExtendedLifetime(watch) {}
    }

    @Test func `after a switch, frames of the camera before go nowhere`() async throws {
        let script = CameraScript()
        let camera = script.open()
        try await soon("The camera did not start") { script.started == ["a"] }
        let count = Counter()
        let watch = try #require(camera.picture as? VideoPicture).watch { _ in count.increment() }

        camera.choose("b")
        try await soon("The other camera did not start") { script.started == ["a", "b"] }
        try script.sendFrame(from: 0)
        #expect(count.value == 0)
        try script.sendFrame(from: 1)
        #expect(count.value == 1)
        #expect(script.stopped == 1)
        camera.close()
        withExtendedLifetime(watch) {}
    }

    /// Whoever confirms the preview then would show the peer what the user no longer wants to.
    @Test(arguments: [CameraScript.Moment.lookup, .start])
    fileprivate func `from the choice of another camera on, only a frame of that one counts as running`(held: CameraScript.Moment) async throws {
        let script = CameraScript()
        let camera = script.open()
        let log = CameraLog(camera)
        try await soon("The camera did not start") { script.started == ["a"] }
        try script.sendFrame(from: 0)
        try await soon("The camera does not run") { log.state == .running }

        script.hold(at: held)
        camera.choose("b")
        try await soon("The hardware does not hang") { script.isWaiting }
        try await soon("The camera before still counts") { log.state == .starting }
        try script.sendFrame(from: 0)
        script.letGo()
        try await soon("The other camera did not start") { script.started == ["a", "b"] }

        try await soon("The other camera does not run") {
            try script.sendFrame(from: 1)
            return log.state == .running
        }
        #expect(log.states == [.starting, .running, .starting, .running])
        camera.close()
    }

    @Test(arguments: ["a", "gone"])
    func `a choice that keeps the camera comes back to running`(choice: String) async throws {
        let script = CameraScript()
        let camera = script.open("a")
        let log = CameraLog(camera)
        try await soon("The camera did not start") { script.started == ["a"] }
        try script.sendFrame(from: 0)
        try await soon("The camera does not run") { log.state == .running }

        camera.choose(choice)

        try await soon("The choice was not taken") { log.state == .starting }
        try await soon("The camera does not run any more") {
            try script.sendFrame(from: 0)
            return log.state == .running
        }
        #expect(script.started == ["a"] && script.stopped == 0)
        camera.close()
    }

    @Test func `a camera that sends nothing after a choice that keeps it counts as failed`() async throws {
        let script = CameraScript()
        let camera = script.open("a", limits: VideoCamera.Limits(start: .milliseconds(50), stall: .milliseconds(50)))
        let log = CameraLog(camera)
        try await soon("The delay was not reported") { log.state == .failed }

        camera.choose("a")

        try await soon("The delay was not reported again") { log.states == [.starting, .failed, .starting, .failed] }
        camera.close()
    }

    /// Another one would show what the user did not mean to.
    @Test func `when the camera in use goes away, no other takes its place before the user chooses one`() async throws {
        let script = CameraScript()
        let camera = script.open("b")
        let log = CameraLog(camera)
        try await soon("The camera did not start") { script.started == ["b"] }

        script.setCameras("a")
        try await soon("The loss was not reported") { log.state == .missing && log.devices == CallCameraDevices(cameras: [CallCameraDevice(id: "a", name: "A")], camera: nil) }
        script.setCameras("a", "b")
        try await soon("The return was not reported") { log.devices?.cameras.count == 2 }
        #expect(script.started == ["b"])

        camera.choose("a")
        try await soon("The chosen camera did not start") { script.started == ["b", "a"] }
        camera.close()
    }

    /// Whoever sees the picture would else see what the user did not choose.
    @Test func `a camera that runs goes on when the chosen one is gone, and no other starts by itself afterwards`() async throws {
        let script = CameraScript()
        let camera = script.open("b")
        let log = CameraLog(camera)
        try await soon("The camera did not start") { script.started == ["b"] }
        try script.sendFrame(from: 0)

        camera.choose("gone")
        script.setCameras("a", "b", "c")
        try await soon("The change was not followed") { log.devices?.cameras.count == 3 }
        #expect(script.started == ["b"] && script.stopped == 0)
        #expect(log.devices?.camera?.id == "b")
        try await soon("The camera does not run any more") {
            try script.sendFrame(from: 0)
            return log.state == .running
        }

        script.setCameras("a")
        try await soon("The loss was not reported") { log.state == .missing }
        camera.choose("gone")
        script.setCameras("a", "c")
        try await soon("The change was not followed") { log.devices?.cameras.count == 2 }
        #expect(script.started == ["b"])

        script.setCameras("a", "gone")
        try await soon("The chosen camera did not start") { script.started == ["b", "gone"] }
        camera.close()
    }

    @Test func `the system's camera is opened when the chosen one is not there`() async throws {
        let script = CameraScript()
        let camera = script.open("gone")

        try await soon("The camera did not start") { script.started == ["a"] }
        camera.close()
    }

    @Test func `the first camera to appear is used`() async throws {
        let script = CameraScript()
        script.setCameras()
        let camera = script.open()
        let log = CameraLog(camera)
        try await soon("The lack of a camera was not reported") { log.state == .missing }

        script.setCameras("c")

        try await soon("The new camera did not start") { script.started == ["c"] }
        camera.close()
    }

    @Test func `a camera that refuses is reported, and another one can be chosen`() async throws {
        let script = CameraScript()
        script.refuse(true)
        let camera = script.open()
        let log = CameraLog(camera)
        try await soon("The refusal was not reported") { log.state == .failed }
        #expect(script.started == ["a"])
        script.refuse(false)

        camera.choose("b")

        try await soon("The other camera did not start") { script.started == ["a", "b"] && log.state == .starting }
        camera.close()
    }

    @Test func `a camera that sends nothing counts as failed until a frame comes`() async throws {
        let script = CameraScript()
        let camera = script.open(limits: VideoCamera.Limits(start: .milliseconds(50), stall: .seconds(3600)))
        let log = CameraLog(camera)
        try await soon("The delay was not reported") { log.state == .failed }

        try script.sendFrame(from: 0)

        try await soon("The camera does not run") { log.state == .running }
        camera.close()
    }

    /// A window follows the shape of the picture, and nothing of it may follow every frame.
    @Test func `a picture tells its size upright, and only when it changes`() async throws {
        let picture = VideoPicture()
        let buffer = try RTCCVPixelBuffer(pixelBuffer: #require(CVPixelBuffer.biplanar(width: 64, height: 36)))
        func show(_ rotation: RTCVideoRotation) {
            picture.show(RTCVideoFrame(buffer: buffer, rotation: rotation, timeStampNs: RTCVideoFrame.now))
        }
        show(._0)
        var sizes = picture.sizes().makeAsyncIterator()

        #expect(await sizes.next() == CGSize(width: 64, height: 36))
        show(._0)
        show(._180)
        show(._90)
        #expect(await sizes.next() == CGSize(width: 36, height: 64))
        picture.end()
        #expect(await sizes.next() == nil)
    }

    @Test func `a frame of a software decoder keeps its colors for the screen`() throws {
        let source = try #require(CVPixelBuffer.biplanar(width: 16, height: 8))
        CVPixelBufferLockBaseAddress(source, [])
        memset(CVPixelBufferGetBaseAddressOfPlane(source, 0), 77, CVPixelBufferGetBytesPerRowOfPlane(source, 0) * 8)
        let colors = try #require(CVPixelBufferGetBaseAddressOfPlane(source, 1)).assumingMemoryBound(to: UInt8.self)
        for index in 0 ..< CVPixelBufferGetBytesPerRowOfPlane(source, 1) * 4 {
            colors[index] = index.isMultiple(of: 2) ? 190 : 60
        }
        CVPixelBufferUnlockBaseAddress(source, [])
        let copy = try #require(CVPixelBuffer.biplanar(width: 16, height: 8))

        RTCCVPixelBuffer(pixelBuffer: source).toI420().copy(into: copy)

        CVPixelBufferLockBaseAddress(copy, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(copy, .readOnly) }
        let brightness = try #require(CVPixelBufferGetBaseAddressOfPlane(copy, 0)).assumingMemoryBound(to: UInt8.self)
        let copied = try #require(CVPixelBufferGetBaseAddressOfPlane(copy, 1)).assumingMemoryBound(to: UInt8.self)
        #expect(brightness[0] == 77 && brightness[15] == 77)
        #expect([copied[0], copied[1], copied[14], copied[15]] == [190, 60, 190, 60])
    }
}

private final class Counter: Sendable {
    private let count = Atomic(0)

    var value: Int {
        count.load(ordering: .relaxed)
    }

    func increment() {
        count.add(1, ordering: .relaxed)
    }
}
