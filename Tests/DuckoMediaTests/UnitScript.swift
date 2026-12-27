import CWebRTCAudio
import Foundation
import Synchronization
@testable import DuckoMedia

/// What a test decides about the units of one device, and what happened to them. The test plays the hardware by calling
/// `deliver(_:)`.
final class UnitScript: Sendable {
    enum Stage {
        case prepare
        case configure
        case start
    }

    private struct State {
        var held: Stage?
        var waiting: Stage?
        var made = 0
        var gone = 0
        var routes: [AudioRoute?] = []
        var refused: Set<String> = []
        var starts = 0
        var stops = 0
    }

    private let state = Mutex(State())
    private let io = Mutex<RealtimeIO?>(nil)
    private let release = DispatchSemaphore(value: 0)

    var made: Int { state.withLock { $0.made } }
    /// How many units were freed.
    var gone: Int { state.withLock { $0.gone } }
    var routes: [AudioRoute?] { state.withLock { $0.routes } }
    var starts: Int { state.withLock { $0.starts } }
    var stops: Int { state.withLock { $0.stops } }
    /// Where a unit hangs now.
    var waiting: Stage? { state.withLock { $0.waiting } }

    /// Lets the next call at `stage` hang until `letGo()`, as CoreAudio does.
    func hold(at stage: Stage) {
        state.withLock { $0.held = stage }
    }

    func letGo() {
        release.signal()
    }

    /// Makes the microphone with this UID refuse to be set up.
    func refuse(_ uid: String) {
        state.withLock { _ = $0.refused.insert(uid) }
    }

    /// Hands samples of the microphone to the unit that ran last, whether or not it still should.
    func deliver(_ samples: [Int16]) {
        guard let io = io.withLock({ $0 }) else { return }
        var samples = samples
        samples.withUnsafeMutableBytes { bytes in
            var flags = AudioUnitRenderActionFlags()
            var time = AudioTimeStamp()
            var buffers = AudioBufferList(
                mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress)
            )
            _ = io.record(&flags, &time, UInt32(bytes.count / 2), &buffers)
        }
    }

    /// Plays `samples`, as if the engine had them from the other side.
    func play(_ samples: [Int16]) {
        guard let io = io.withLock({ $0 }) else { return }
        var samples = samples
        samples.withUnsafeMutableBytes { bytes in
            var flags = AudioUnitRenderActionFlags()
            var time = AudioTimeStamp()
            var buffers = AudioBufferList(
                mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress)
            )
            _ = io.play(&flags, &time, UInt32(bytes.count / 2), &buffers)
        }
    }

    func makeUnit() -> any VoiceIOUnit {
        state.withLock { $0.made += 1 }
        return ScriptedUnit(script: self)
    }

    private func pass(_ stage: Stage) {
        let isHeld = state.withLock { state in
            guard state.held == stage else { return false }
            state.held = nil
            state.waiting = stage
            return true
        }
        guard isHeld else { return }
        release.wait()
        state.withLock { $0.waiting = nil }
    }

    private final class ScriptedUnit: VoiceIOUnit {
        private let script: UnitScript

        init(script: UnitScript) {
            self.script = script
        }

        deinit {
            script.state.withLock { $0.gone += 1 }
        }

        func prepare() {
            script.pass(.prepare)
        }

        func configure(for route: AudioRoute?) throws(VoiceIOError) -> VoiceIOFormat {
            script.pass(.configure)
            let isRefused = script.state.withLock { state in
                state.routes.append(route)
                return route.map { state.refused.contains($0.input.uid) } ?? false
            }
            if isRefused { throw VoiceIOError(operation: "Refusing", status: -1) }
            return VoiceIOFormat(sampleRate: 48000, bufferDuration: 0.01, inputLatency: 0, outputLatency: 0)
        }

        func start(_ io: RealtimeIO) {
            script.pass(.start)
            io.open(sampleRate: 48000)
            script.io.withLock { $0 = io }
            script.state.withLock { $0.starts += 1 }
        }

        func stop() {
            script.state.withLock { $0.stops += 1 }
        }
    }
}

/// Stands in for the engine's side of an audio device, with a queue as its thread.
final class ScriptedEngineAudio: NSObject, RTCAudioDeviceDelegate, Sendable {
    private let received = Atomic(0)
    /// Runs in every callback, after the samples were counted.
    private let onReceive: @Sendable () -> Void
    private let thread = DispatchQueue(label: "engine")

    init(onReceive: @escaping @Sendable () -> Void = {}) {
        self.onReceive = onReceive
    }

    var receivedFrames: Int {
        received.load(ordering: .sequentiallyConsistent)
    }

    var deliverRecordedData: RTCAudioDeviceDeliverRecordedDataBlock {
        { [self] _, _, _, frames, _, _, _ in
            received.add(Int(frames), ordering: .sequentiallyConsistent)
            onReceive()
            return noErr
        }
    }

    var getPlayoutData: RTCAudioDeviceGetPlayoutDataBlock {
        { _, _, _, _, _ in noErr }
    }

    var preferredInputSampleRate: Double { 48000 }
    var preferredInputIOBufferDuration: TimeInterval { 0.01 }
    var preferredOutputSampleRate: Double { 48000 }
    var preferredOutputIOBufferDuration: TimeInterval { 0.01 }

    func notifyAudioInputParametersChange() {}
    func notifyAudioOutputParametersChange() {}
    func notifyAudioInputInterrupted() {}
    func notifyAudioOutputInterrupted() {}

    func dispatchAsync(_ block: @escaping () -> Void) {
        nonisolated(unsafe) let block = block // Runs once, on the queue.
        thread.async { block() }
    }

    func dispatchSync(_ block: () -> Void) {
        thread.sync(execute: block)
    }
}

/// Devices a test connects and disconnects. The first one for a direction is the system's choice.
final class ScriptedDevices: AudioDeviceDirectory {
    static let builtIn = AudioDeviceInfo(
        id: 1, uid: "built-in", name: "Mac", transport: kAudioDeviceTransportTypeBuiltIn, sampleRate: 48000, hasInput: true, hasOutput: true
    )
    static let headset = AudioDeviceInfo(
        id: 2, uid: "headset", name: "Headset", transport: kAudioDeviceTransportTypeBluetooth, sampleRate: 24000, hasInput: true, hasOutput: true
    )
    static let display = AudioDeviceInfo(
        id: 3, uid: "display", name: "Display", transport: kAudioDeviceTransportTypeUSB, sampleRate: 48000, hasInput: true, hasOutput: true
    )

    private struct State {
        var devices = [builtIn, headset, display]
        var handlers: [ObjectIdentifier: @Sendable () -> Void] = [:]
        var isHeld = false
        var isWaiting = false
    }

    private final class Observation: AudioDeviceObservation {
        private let directory: ScriptedDevices

        init(_ directory: ScriptedDevices) {
            self.directory = directory
        }

        deinit {
            directory.state.withLock { $0.handlers[ObjectIdentifier(self)] = nil }
        }
    }

    private let state = Mutex(State())
    private let release = DispatchSemaphore(value: 0)

    /// Whether someone waits for the list.
    var isWaiting: Bool { state.withLock { $0.isWaiting } }

    /// Lets the next reading of the list hang until `letGo()`.
    func hold() {
        state.withLock { $0.isHeld = true }
    }

    func letGo() {
        release.signal()
    }

    func connect(_ devices: [AudioDeviceInfo]) {
        let handlers = state.withLock {
            $0.devices = devices
            return Array($0.handlers.values)
        }
        for handler in handlers {
            handler()
        }
    }

    func devices() -> [AudioDeviceInfo] {
        let isHeld = state.withLock { state in
            defer { state.isHeld = false }
            state.isWaiting = state.isHeld
            return state.isHeld
        }
        if isHeld { release.wait() }
        return state.withLock { $0.devices }
    }

    func defaultDevice(_: AudioDirection) -> AudioDeviceInfo? {
        state.withLock { $0.devices.first }
    }

    func observeChanges(of _: AudioRoute?, onChange: @escaping @Sendable () -> Void) -> any AudioDeviceObservation {
        let observation = Observation(self)
        state.withLock { $0.handlers[ObjectIdentifier(observation)] = onChange }
        return observation
    }
}
