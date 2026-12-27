import DuckoCore
import Foundation
import Logging
import os
@preconcurrency import WebRTC

private let log = Logger(label: "im.ducko.media.camera")

/// A camera that is on until it is closed. Whether a frame gets out is decided here, under a lock and without the hardware, so
/// closing it works at once in any state. The hardware follows as soon as it can.
final class VideoCamera: CallCamera {
    struct Limits {
        /// A phone as a camera takes several seconds.
        var start = Duration.seconds(12)
        /// How long a running camera may send nothing.
        var stall = Duration.seconds(5)
    }

    /// What the keeper should bring about.
    struct Wish {
        let cameraID: String?
        /// Grows with every choice, also of the same camera.
        let choice: Int
        let hasEnded: Bool
    }

    private struct State {
        var cameraID: String?
        var choice = 0
        /// The latest choice the keeper is done with. Until that is `choice`, the frames can be of a camera the user no longer
        /// wants.
        var settledChoice = 0
        var hasEnded = false
        /// Grows whenever a camera is started or stopped. A frame of an earlier one goes nowhere.
        var run = 0
        var frameCount = 0
        var reported: CallCameraState?
        var devices: CallCameraDevices?
    }

    let events: AsyncStream<CallCameraEvent>
    private let continuation: AsyncStream<CallCameraEvent>.Continuation
    private let frames = VideoPicture()
    private let limits: Limits
    private let keeper: CameraKeeper
    private let state: OSAllocatedUnfairLock<State>

    init(_ id: String?, directory: any CameraDirectory, limits: Limits = Limits(), makeUnit: @escaping CameraKeeper.MakeUnit) {
        (self.events, self.continuation) = AsyncStream.makeStream()
        self.limits = limits
        self.keeper = CameraKeeper(directory: directory, makeUnit: makeUnit)
        self.state = OSAllocatedUnfairLock(initialState: State(cameraID: id))
        followSoon()
    }

    deinit {
        close()
    }

    // MARK: - CallCamera

    var picture: any CallPicture {
        frames
    }

    func choose(_ id: String?) {
        state.withLock { state in
            state.cameraID = id
            state.choice += 1
            report(.starting, in: &state)
        }
        followSoon()
    }

    func close() {
        let hadEnded = state.withLock { state in
            defer { state.hasEnded = true }
            return state.hasEnded
        }
        guard !hadEnded else { return }
        log.debug("The camera is closed")
        frames.end()
        continuation.finish()
        // The keeper outlives this camera for as long as the hardware takes.
        Task { [keeper] in await keeper.release() }
    }

    // MARK: - For the Keeper

    var wish: Wish {
        state.withLock { Wish(cameraID: $0.cameraID, choice: $0.choice, hasEnded: $0.hasEnded) }
    }

    func followSoon() {
        Task { [weak self, keeper] in
            guard let self else { return }
            await keeper.follow(self)
        }
    }

    /// Takes what came of `choice`. The keeper ends every choice with this, unless the camera was closed or chosen anew
    /// before it got to it.
    func tell(_ devices: CallCameraDevices, for choice: Int) {
        let isNews = state.withLock { state in
            defer { state.devices = devices }
            state.settledChoice = choice
            return state.devices != devices && !state.hasEnded
        }
        if isNews { continuation.yield(.devicesChanged(devices)) }
    }

    /// Begins to take the frames of a camera that is about to start. Returns the number they have to come with.
    func beginRun() -> Int {
        let run = endRun(as: .starting)
        Task { [weak self, limits] in
            var seen = 0
            var limit = limits.start
            while await (try? Task.sleep(for: limit)) != nil, let count = self?.frameCount(of: run) {
                if count == seen { self?.report(.failed, of: run) }
                seen = count
                limit = limits.stall
            }
        }
        return run
    }

    /// Takes no more frames of the camera that ran.
    @discardableResult
    func endRun(as newState: CallCameraState) -> Int {
        let run = state.withLock { state in
            state.run += 1
            state.frameCount = 0
            return state.run
        }
        report(newState, of: run)
        return run
    }

    func take(_ frame: RTCVideoFrame, of run: Int) {
        let isCurrent = state.withLock { state in
            guard state.run == run, !state.hasEnded else { return false }
            state.frameCount += 1
            return true
        }
        guard isCurrent else { return }
        // Whoever learns that the camera runs may show the last frame at once.
        frames.show(frame)
        report(.running, of: run)
    }

    private func frameCount(of run: Int) -> Int? {
        state.withLock { $0.run == run && !$0.hasEnded ? $0.frameCount : nil }
    }

    private func report(_ newState: CallCameraState, of run: Int) {
        state.withLock { state in
            guard state.run == run else { return }
            if case .running = newState, state.settledChoice != state.choice { return }
            report(newState, in: &state)
        }
    }

    /// Runs under the lock, so that the reports of several threads arrive in the order in which they were made.
    private func report(_ newState: CallCameraState, in state: inout State) {
        guard !state.hasEnded, state.reported != newState else { return }
        state.reported = newState
        log.debug("The camera is \(newState)")
        continuation.yield(.stateChanged(newState))
    }
}

/// Owns the camera hardware for one `VideoCamera` and brings it to what that wants. Everything that calls into the hardware
/// happens here, on a queue of its own, and nobody waits for it.
///
/// No method suspends. After every call that can block, it asks whether the camera was closed meanwhile.
actor CameraKeeper {
    typealias MakeUnit = @Sendable () -> any CameraUnit

    private struct Running {
        let unit: any CameraUnit
        let device: CallCameraDevice
        var choice: Int
    }

    private let directory: any CameraDirectory
    private let makeUnit: MakeUnit
    private let queue = DispatchSerialQueue(label: "im.ducko.media.camera", qos: .userInitiated, autoreleaseFrequency: .workItem)

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    private var running: Running?
    /// The choice whose camera went away or did not start. Another one needs another choice.
    private var givenUpChoice: Int?
    private var hasEnded = false
    private var observation: (any CameraObservation)?

    init(directory: any CameraDirectory, makeUnit: @escaping MakeUnit) {
        self.directory = directory
        self.makeUnit = makeUnit
    }

    func follow(_ camera: VideoCamera) {
        guard !hasEnded else { return }
        if observation == nil {
            observation = directory.observeChanges { [weak camera] in camera?.followSoon() }
        }
        let cameras = directory.cameras()
        let wish = camera.wish
        guard !wish.hasEnded else { return release() }
        let isMissing = wish.cameraID.map { id in !cameras.contains { $0.id == id } } ?? false
        if isMissing { running?.choice = wish.choice }
        if let running, running.choice == wish.choice, !cameras.contains(where: { $0.id == running.device.id }) {
            camera.endRun(as: .missing)
            running.unit.stop()
            self.running = nil
            givenUpChoice = wish.choice
        }
        guard running?.choice != wish.choice, givenUpChoice != wish.choice else {
            return camera.tell(CallCameraDevices(cameras: cameras, camera: running?.device), for: wish.choice)
        }
        // Another camera takes the place of a missing one only at the start, which the user sees in the preview.
        let ids = isMissing && givenUpChoice != nil ? [] : [wish.cameraID, directory.standardCameraID(), cameras.first?.id]
        let device = ids.lazy.compactMap { id in cameras.first { $0.id == id } }.first
        if let device, running?.device.id == device.id {
            running?.choice = wish.choice
        } else {
            start(device, for: wish.choice, of: camera)
        }
        guard !camera.wish.hasEnded else { return release() }
        camera.tell(CallCameraDevices(cameras: cameras, camera: running?.device), for: wish.choice)
    }

    private func start(_ device: CallCameraDevice?, for choice: Int, of camera: VideoCamera) {
        let run = device == nil ? camera.endRun(as: .missing) : camera.beginRun()
        running?.unit.stop()
        running = nil
        guard let device, !camera.wish.hasEnded else { return }
        let unit = makeUnit()
        do {
            try unit.start(device) { [weak camera] in camera?.take($0, of: run) }
            running = Running(unit: unit, device: device, choice: choice)
        } catch {
            log.debug("The camera did not start: \(error)")
            unit.stop()
            givenUpChoice = choice
            camera.endRun(as: .failed)
        }
    }

    func release() {
        hasEnded = true
        observation = nil
        running?.unit.stop()
        running = nil
    }
}
