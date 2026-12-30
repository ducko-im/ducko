import Foundation
import Synchronization
import Testing
@testable import DuckoCore
@testable import DuckoMedia

/// The audio device with scripted units and devices, without any hardware.
struct VoiceAudioDeviceTests {
    private final class Fixture: Sendable {
        let script = UnitScript()
        let devices = ScriptedDevices()
        let engine: ScriptedEngineAudio
        let device: VoiceAudioDevice
        private let log: EventLog

        private final class EventLog: Sendable {
            let events = Mutex<[CallMediaEvent]>([])
        }

        init(limits: VoiceAudioDevice.Limits = .untested, onReceive: @escaping @Sendable () -> Void = {}) {
            let log = EventLog()
            self.log = log
            self.engine = ScriptedEngineAudio(onReceive: onReceive)
            self.device = VoiceAudioDevice(directory: devices, limits: limits, makeUnit: script.makeUnit) { event in
                log.events.withLock { $0.append(event) }
            }
        }

        /// Has the engine ask for audio, as it does once a call is answered.
        func begin() {
            #expect(device.initialize(with: engine))
            #expect(device.startPlayout())
            #expect(device.startRecording())
        }

        /// Whether audio runs, each time that was reported.
        var running: [Bool] {
            log.events.withLock { $0 }.compactMap { if case let .audioRunning(isRunning) = $0 { isRunning } else { nil } }
        }

        var speaking: [Bool] {
            log.events.withLock { $0 }.compactMap { if case let .speakingWhileMuted(isSpeaking) = $0 { isSpeaking } else { nil } }
        }

        var deviceLists: [CallAudioDevices] {
            log.events.withLock { $0 }.compactMap { if case let .audioDevicesChanged(devices) = $0 { devices } else { nil } }
        }

        /// The microphones the units were set up with.
        var microphones: [String?] {
            script.routes.map { $0?.input.uid }
        }
    }

    // MARK: - Starting

    @Test func `preparing makes a unit and names the devices without starting it`() async throws {
        let fixture = Fixture()

        fixture.device.prepare()
        try await soon("No unit was made") { fixture.script.made == 1 }

        let devices = try #require(fixture.deviceLists.first)
        #expect(devices.microphones.map(\.id) == ["built-in", "headset", "display"])
        #expect(devices.microphone?.id == "built-in")
        #expect(fixture.script.routes.isEmpty)
        #expect(fixture.script.starts == 0)
        fixture.device.end()
    }

    @Test func `the call uses the unit that is still being prepared`() async throws {
        let fixture = Fixture()
        fixture.script.hold(at: .prepare)
        fixture.device.prepare()
        try await soon("The unit does not hang") { fixture.script.waiting == .prepare }

        fixture.begin()
        fixture.script.letGo()
        try await soon("Audio did not start") { fixture.running == [true] }

        #expect(fixture.script.made == 1)
        fixture.device.end()
    }

    @Test func `audio that takes too long is reported as missing and as back once it runs`() async throws {
        let fixture = Fixture(limits: .init(start: .milliseconds(50), settling: .milliseconds(10), stall: .seconds(3600)))
        fixture.script.hold(at: .configure)
        fixture.begin()
        try await soon("The missing audio was not reported") { fixture.running == [false] }

        fixture.script.letGo()

        try await soon("The returned audio was not reported") { fixture.running == [false, true] }
        fixture.device.end()
    }

    @Test func `a unit that delivers nothing is started again a few times before audio counts as missing`() async throws {
        let fixture = Fixture(limits: .init(start: .seconds(3600), settling: .milliseconds(10), stall: .milliseconds(50)))
        fixture.begin()

        try await soon("The missing audio was not reported") { fixture.running == [true, false] }
        #expect(fixture.script.starts == 4)

        try await soon("The returned audio was not reported") {
            fixture.script.deliver([1, 2, 3])
            return fixture.running == [true, false, true]
        }
        fixture.device.end()
    }

    @Test func `audio that the engine stops and starts again at once counts as running`() async throws {
        let fixture = Fixture(limits: .init(start: .milliseconds(50), settling: .milliseconds(10), stall: .seconds(3600)))
        fixture.begin()
        try await soon("Audio did not start") { fixture.running.last == true }
        let before = fixture.running
        fixture.devices.hold()
        fixture.device.choose(nil, for: .input)
        try await soon("Nobody reads the devices") { fixture.devices.isWaiting }

        #expect(fixture.device.stopRecording() && fixture.device.stopPlayout())
        #expect(fixture.device.startPlayout() && fixture.device.startRecording())
        try await soon("The time did not run out") { fixture.running == before + [false] }
        fixture.devices.letGo()

        try await soon("Audio does not count as running") { fixture.running == before + [false, true] }
        #expect(fixture.script.starts == 1)
        fixture.device.end()
    }

    // MARK: - Ending

    /// The engine takes a moment to let go of its audio, which the microphone must not stay open for.
    @Test func `ending a call frees the unit before the engine terminates the device`() async throws {
        let fixture = Fixture()
        fixture.begin()
        try await soon("Audio did not start") { fixture.running == [true] }

        fixture.device.end()

        try await soon("The unit was not freed") { fixture.script.gone == 1 }
        #expect(fixture.script.stops > 0)
        #expect(fixture.device.isInitialized)
    }

    @Test(arguments: [UnitScript.Stage.prepare, .configure, .start])
    func `a unit that CoreAudio returns after the call is freed again`(stage: UnitScript.Stage) async throws {
        let fixture = Fixture()
        fixture.script.hold(at: stage)
        fixture.device.prepare()
        // Otherwise the call could set the unit up first, which leaves nothing to prepare.
        try await soon("No unit was made") { fixture.script.made == 1 }
        fixture.begin()
        try await soon("The unit does not hang") { fixture.script.waiting == stage }

        // Would never return if it waited for the unit.
        #expect(fixture.device.stopRecording())
        #expect(fixture.device.stopPlayout())
        #expect(fixture.device.terminateDevice())
        #expect(fixture.script.gone == 0)
        fixture.script.letGo()

        try await soon("The unit was not freed") { fixture.script.gone == 1 }
        #expect(fixture.script.starts == (stage == .start ? 1 : 0))
        #expect(fixture.script.stops >= fixture.script.starts)
        fixture.script.deliver([1, 2, 3])
        #expect(fixture.engine.receivedFrames == 0)
    }

    @Test func `nothing reaches the engine once the device is terminated`() async throws {
        let isInside = Atomic(false)
        let isTerminated = Atomic(false)
        let wasLate = Atomic(false)
        let fixture = Fixture {
            isInside.store(true, ordering: .sequentiallyConsistent)
            usleep(100_000)
            if isTerminated.load(ordering: .sequentiallyConsistent) { wasLate.store(true, ordering: .sequentiallyConsistent) }
        }
        fixture.begin()
        try await soon("Audio did not start") { fixture.running == [true] }
        let isDone = Atomic(false)
        let script = fixture.script
        Thread {
            script.deliver([1, 2, 3])
            isDone.store(true, ordering: .sequentiallyConsistent)
        }.start()
        try await soon("The callback did not run") { isInside.load(ordering: .sequentiallyConsistent) }

        // A unit that hangs while it stops goes on calling.
        #expect(fixture.device.terminateDevice())
        isTerminated.store(true, ordering: .sequentiallyConsistent)
        script.deliver([1, 2, 3])

        try await soon("The callback did not return") { isDone.load(ordering: .sequentiallyConsistent) }
        let calledAfterwards = wasLate.load(ordering: .sequentiallyConsistent)
        #expect(!calledAfterwards)
        #expect(fixture.engine.receivedFrames == 3)
    }

    // MARK: - Devices

    @Test func `quick changes of the device lead to one switch, also while another one hangs`() async throws {
        let fixture = Fixture(limits: .init(start: .seconds(3600), settling: .milliseconds(200), stall: .seconds(3600)))
        fixture.begin()
        try await soon("Audio did not start") { fixture.running == [true] }
        fixture.script.hold(at: .configure)
        fixture.device.choose("headset", for: .input)
        try await soon("The unit does not hang") { fixture.script.waiting == .configure }

        for id in ["display", "built-in", "headset", "display"] {
            fixture.device.choose(id, for: .input)
        }
        fixture.script.letGo()

        try await soon("The last choice is not in use") { fixture.deviceLists.last?.microphone?.id == "display" }
        #expect(fixture.microphones == ["built-in", "headset", "display"])
        fixture.device.end()
    }

    @Test func `a chosen device that goes is replaced by the system's choice until it returns`() async throws {
        let fixture = Fixture()
        fixture.device.choose("headset", for: .input)
        fixture.device.choose("headset", for: .output)
        fixture.begin()
        try await soon("The headset is not in use") { fixture.deviceLists.last?.microphone?.id == "headset" }

        fixture.devices.connect([ScriptedDevices.builtIn])
        try await soon("The system's choice is not in use") { fixture.deviceLists.last?.microphone?.id == "built-in" }
        #expect(fixture.deviceLists.last?.speaker?.id == "built-in")

        fixture.devices.connect([ScriptedDevices.builtIn, ScriptedDevices.headset])
        try await soon("The headset is not in use again") { fixture.deviceLists.last?.microphone?.id == "headset" }
        fixture.device.end()
    }

    /// A unit that is set up shows for a moment in the system's list, which must not be taken for a reason to set up another.
    @Test func `a device that refuses is replaced by the system's choice, and left alone afterwards`() async throws {
        let fixture = Fixture()
        fixture.script.refuse("headset")
        fixture.device.choose("headset", for: .input)
        fixture.begin()
        try await soon("Audio did not start") { fixture.running == [true] }
        #expect(fixture.deviceLists.last?.microphone?.id == "built-in")
        let tried = fixture.microphones

        fixture.devices.connect(fixture.devices.devices())
        fixture.devices.connect([ScriptedDevices.builtIn, ScriptedDevices.headset])

        try await soon("The change was not followed") { fixture.deviceLists.last?.microphones.count == 2 }
        #expect(fixture.microphones == tried)
        fixture.device.end()
    }

    @Test func `audio no device takes is tried again once there is another one`() async throws {
        let fixture = Fixture()
        fixture.script.refuse("headset")
        fixture.devices.connect([ScriptedDevices.headset])
        fixture.begin()
        try await soon("The missing audio was not reported") { fixture.running == [false] }
        let tried = fixture.microphones

        fixture.devices.connect([ScriptedDevices.headset, ScriptedDevices.display])
        try await soon("The change was not followed") { fixture.deviceLists.last?.microphones.count == 2 }
        #expect(fixture.microphones == tried)

        fixture.devices.connect([ScriptedDevices.display])
        try await soon("The returned audio was not reported") { fixture.running == [false, true] }
        fixture.device.end()
    }

    // MARK: - Muting

    /// Loud and quiet moments in turn, 0.2 seconds each.
    private func speech(seconds: Double) -> [Int16] {
        (0 ..< Int(seconds * 48000)).map { index in
            let loudness: Double = [6000, 60, 1500, 60][index / 9600 % 4]
            return Int16(loudness * sin(Double(index) * 0.05))
        }
    }

    @Test func `speech is noticed while muted, but not the end of the word before`() async throws {
        let fixture = Fixture()
        fixture.begin()
        try await soon("Audio did not start") { fixture.running == [true] }
        fixture.device.setMuted(true)

        fixture.script.deliver(speech(seconds: 0.9))
        #expect(fixture.device.activeIO?.hasNoticedMutedSpeech == false)

        fixture.script.deliver(speech(seconds: 2.4))
        try await soon("The speech was not reported") { fixture.speaking == [true] }

        fixture.device.setMuted(false)
        try await soon("The end was not reported") { fixture.speaking == [true, false] }
        fixture.device.end()
    }

    enum Sound: CaseIterable {
        case hum, clicks, otherSide
    }

    @Test(arguments: Sound.allCases)
    func `only the user's speech is noticed while muted`(sound: Sound) async throws {
        let fixture = Fixture()
        fixture.begin()
        try await soon("Audio did not start") { fixture.running == [true] }
        fixture.device.setMuted(true)
        fixture.script.deliver([Int16](repeating: 0, count: 60000))
        let voice = speech(seconds: 4)

        for start in stride(from: 0, to: voice.count, by: 480) {
            let block = voice[start ..< start + 480]
            switch sound {
            case .hum: fixture.script.deliver(block.indices.map { Int16(3000 * sin(Double($0) * 0.02)) })
            case .clicks: fixture.script.deliver(block.indices.map { $0 % 48000 < 960 ? 20000 : 0 })
            case .otherSide:
                fixture.script.play(Array(block))
                // What echo cancellation leaves of it.
                fixture.script.deliver(block.map { $0 / 25 })
            }
            try #require(fixture.device.activeIO?.hasNoticedMutedSpeech == false, "after \(start / 48) ms")
        }

        fixture.script.deliver(sound == .otherSide ? voice : speech(seconds: 6))
        #expect(fixture.device.activeIO?.hasNoticedMutedSpeech == true)
        fixture.device.end()
    }
}
