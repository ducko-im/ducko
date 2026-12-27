import CWebRTCAudio
import DuckoCore
import Foundation
import Logging
import os

private let log = Logger(label: "im.ducko.media.audio")

/// Connects the engine to the user's microphone and speaker, follows device changes, and notices speech while muted.
///
/// The engine calls the `RTCAudioDevice` methods on its network thread, so nothing here waits for CoreAudio: what the
/// call wants is noted under the lock, and the `VoiceUnitKeeper` follows it on a queue of its own. Whatever that queue
/// hangs in, `end()` and `terminateDevice()` return, and no callback reaches the engine after the latter.
final class VoiceAudioDevice: NSObject, RTCAudioDevice, Sendable {
    struct Limits {
        /// How long audio may take to start until the call counts as without audio. On a MacBook Pro the first unit of a
        /// process took 4 to 9 seconds to make, and setting one up for AirPods 6 to 8.
        var start: Duration = .seconds(12)
        /// Devices come and go in bursts of changes, and a user clicks through a list.
        var settling: Duration = .milliseconds(300)
        /// How long a running unit may deliver nothing.
        var stall: Duration = .milliseconds(1500)
    }

    /// What the call wants of its audio at one moment.
    struct Wish {
        let selection: AudioDeviceSelection
        let isActive: Bool
        let needsRestart: Bool
        let hasEnded: Bool
    }

    private struct State {
        var delegate: (any RTCAudioDeviceDelegate)?
        var io: RealtimeIO?
        var format = VoiceIOFormat(sampleRate: VoiceIOFormat.engineSampleRate, bufferDuration: 0.01, inputLatency: 0, outputLatency: 0)
        var isPlayoutInitialized = false
        var isRecordingInitialized = false
        var hasEnded = false

        var selection = AudioDeviceSelection()
        var needsRestart = false
        /// Whether the keeper has yet to look at the latest wish.
        var isFollowing = false
        /// Counts the changes that let the devices settle, so that only the last one of a burst counts.
        var changes = 0

        var isRunning = false
        /// Changes whenever audio starts or stops, so that checks of an earlier run end.
        var run = 0
        /// Whether the time runs in which audio has to start.
        var isAwaited = false
        var stalls = 0
        var toldRunning: Bool?
        var toldDevices: CallAudioDevices?

        var isMuted = false
        var isListening = false
        var toldSpeaking = false

        mutating func noteStop() {
            run += 1
            isRunning = false
            isAwaited = false
        }
    }

    private static let maximumStallRestarts = 3
    private static let listeningInterval: Duration = .milliseconds(100)

    private let limits: Limits
    private let keeper: VoiceUnitKeeper
    private let onEvent: @Sendable (CallMediaEvent) -> Void
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    init(
        directory: any AudioDeviceDirectory, limits: Limits = Limits(), makeUnit: @escaping VoiceUnitKeeper.MakeUnit,
        onEvent: @escaping @Sendable (CallMediaEvent) -> Void
    ) {
        self.limits = limits
        self.keeper = VoiceUnitKeeper(directory: directory, makeUnit: makeUnit)
        self.onEvent = onEvent
    }

    deinit {
        Task { [keeper] in await keeper.release() }
    }

    // MARK: - For the Call, from Any Thread

    /// Makes the audio unit ahead of time, since that can take seconds. It opens no microphone.
    func prepare() {
        Task { await keeper.prepare(for: self) }
    }

    /// Takes the device with this UID, or the system's choice with `nil` and while that device is not there.
    func choose(_ uid: String?, for direction: AudioDirection) {
        state.withLockUnchecked {
            switch direction {
            case .input: $0.selection.inputUID = uid
            case .output: $0.selection.outputUID = uid
            }
            $0.stalls = 0
        }
        followSoon()
    }

    /// With `isMuted`, silences the microphone at once and begins to notice speech.
    func setMuted(_ isMuted: Bool) {
        let begins = state.withLockUnchecked { state in
            state.isMuted = isMuted
            state.io?.setMuted(isMuted)
            guard isMuted, !state.isListening, !state.hasEnded else { return false }
            state.isListening = true
            return true
        }
        guard begins else { return }
        Task { [weak self] in
            while self?.reportMutedSpeech() == true {
                try? await Task.sleep(for: Self.listeningInterval)
            }
        }
    }

    /// Ends the audio for good, without waiting for a running callback.
    func end() {
        state.withLockUnchecked {
            $0.hasEnded = true
            $0.io?.shut()
        }
        follow()
    }

    // MARK: - RTCAudioDevice, on the Engine's Thread

    // A direction counts as initialized and started also while no unit runs, so that audio can begin once one is there.

    var deviceInputSampleRate: Double { state.withLockUnchecked { $0.format.sampleRate } }
    var inputIOBufferDuration: TimeInterval { state.withLockUnchecked { $0.format.bufferDuration } }
    var inputNumberOfChannels: Int { 1 }
    var inputLatency: TimeInterval { state.withLockUnchecked { $0.format.inputLatency } }
    var deviceOutputSampleRate: Double { deviceInputSampleRate }
    var outputIOBufferDuration: TimeInterval { inputIOBufferDuration }
    var outputNumberOfChannels: Int { 1 }
    var outputLatency: TimeInterval { state.withLockUnchecked { $0.format.outputLatency } }

    var isInitialized: Bool { state.withLockUnchecked { $0.delegate != nil } }

    func initialize(with delegate: any RTCAudioDeviceDelegate) -> Bool {
        state.withLockUnchecked {
            guard !$0.hasEnded else { return false }
            $0.delegate = delegate
            $0.io = RealtimeIO(delegate: delegate, isMuted: $0.isMuted)
            return true
        }
    }

    func terminateDevice() -> Bool {
        end()
        let io = state.withLockUnchecked {
            $0.delegate = nil
            return $0.io
        }
        io?.waitForCallbacks()
        return true
    }

    var isPlayoutInitialized: Bool { state.withLockUnchecked { $0.isPlayoutInitialized } }

    func initializePlayout() -> Bool {
        state.withLockUnchecked { $0.isPlayoutInitialized = true }
        return true
    }

    var isPlaying: Bool { isActive(.output) }

    func startPlayout() -> Bool {
        start(.output)
        return true
    }

    func stopPlayout() -> Bool {
        state.withLockUnchecked { $0.isPlayoutInitialized = false }
        stop(.output)
        return true
    }

    var isRecordingInitialized: Bool { state.withLockUnchecked { $0.isRecordingInitialized } }

    func initializeRecording() -> Bool {
        state.withLockUnchecked { $0.isRecordingInitialized = true }
        return true
    }

    var isRecording: Bool { isActive(.input) }

    func startRecording() -> Bool {
        start(.input)
        return true
    }

    func stopRecording() -> Bool {
        state.withLockUnchecked { $0.isRecordingInitialized = false }
        stop(.input)
        return true
    }

    private func isActive(_ direction: AudioDirection) -> Bool {
        state.withLockUnchecked { $0.io }?.isActive(direction) ?? false
    }

    private func start(_ direction: AudioDirection) {
        state.withLockUnchecked { $0.io }?.activate(direction)
        awaitAudio()
        follow()
    }

    private func stop(_ direction: AudioDirection) {
        guard let io = state.withLockUnchecked({ $0.io }) else { return }
        io.deactivate(direction)
        guard !io.isActive else { return }
        state.withLockUnchecked { $0.noteStop() }
        follow()
    }

    // MARK: - For the Keeper

    var hasEnded: Bool { state.withLockUnchecked { $0.hasEnded } }
    var selection: AudioDeviceSelection { state.withLockUnchecked { $0.selection } }

    /// The gate while the call wants audio.
    var activeIO: RealtimeIO? {
        state.withLockUnchecked { $0.hasEnded || $0.io?.isActive != true ? nil : $0.io }
    }

    func takeWish() -> Wish {
        state.withLockUnchecked { state in
            defer {
                state.isFollowing = false
                state.needsRestart = false
            }
            return Wish(
                selection: state.selection, isActive: state.io?.isActive == true, needsRestart: state.needsRestart, hasEnded: state.hasEnded
            )
        }
    }

    /// Tells the engine about the format of a stopped unit, and then runs `start` on the engine's thread. The callbacks
    /// come from another thread afterwards, and maybe at another rate.
    func tellEngine(_ format: VoiceIOFormat, then start: @escaping @Sendable () -> Void) {
        // Queued under the lock, because the thread can end once `terminateDevice()` has returned.
        state.withLockUnchecked {
            $0.delegate?.dispatchAsync { [weak self] in
                guard let delegate = self?.take(format) else { return }
                delegate.notifyAudioInputInterrupted()
                delegate.notifyAudioOutputInterrupted()
                delegate.notifyAudioInputParametersChange()
                delegate.notifyAudioOutputParametersChange()
                start()
            }
        }
    }

    private func take(_ format: VoiceIOFormat) -> (any RTCAudioDeviceDelegate)? {
        state.withLockUnchecked {
            guard !$0.hasEnded else { return nil }
            $0.format = format
            return $0.delegate
        }
    }

    func tell(_ devices: [AudioDeviceInfo], inUse route: AudioRoute?) {
        func choices(_ direction: AudioDirection) -> [CallAudioDevice] {
            devices.filter { $0.isUsable(for: direction) }.map(CallAudioDevice.init)
        }
        let devices = CallAudioDevices(
            microphones: choices(.input), speakers: choices(.output),
            microphone: (route?.input).map(CallAudioDevice.init), speaker: (route?.output).map(CallAudioDevice.init)
        )
        state.withLockUnchecked {
            guard !$0.hasEnded, $0.toldDevices != devices else { return }
            $0.toldDevices = devices
            onEvent(.audioDevicesChanged(devices))
        }
    }

    // MARK: - Following Changes

    /// Lets the keeper look at what the call wants. While it is busy, one look afterwards is enough for all changes.
    private func follow() {
        let begins = state.withLockUnchecked { state in
            defer { state.isFollowing = true }
            return !state.isFollowing
        }
        if begins { Task { await keeper.follow(self) } }
    }

    /// Follows a change of the devices once no other change comes.
    func followSoon() {
        let change = state.withLockUnchecked {
            $0.changes += 1
            return $0.changes
        }
        after(limits.settling) { device in
            if device.state.withLockUnchecked({ $0.changes == change }) { device.follow() }
        }
    }

    // MARK: - Whether Audio Runs

    /// Notes that the unit runs, also when it never stopped while the engine stopped and started again.
    func audioStarted() {
        let run: Int? = state.withLockUnchecked { state in
            guard !state.isRunning else { return nil }
            state.run += 1
            state.isRunning = true
            state.isAwaited = false
            // After a stall only sound proves that the audio is back.
            if state.stalls == 0 { tell(isRunning: true, &state) }
            return state.run
        }
        if let run { watchForStalls(of: run) }
    }

    func audioStopped() {
        state.withLockUnchecked {
            if $0.isRunning { $0.noteStop() }
        }
        awaitAudio()
    }

    func audioFailed(_ error: VoiceIOError) {
        log.warning("Audio does not run: \(error)")
        state.withLockUnchecked {
            $0.noteStop()
            tell(isRunning: false, &$0)
        }
    }

    /// Reports the audio as missing when it has not started within the limit.
    private func awaitAudio() {
        let run: Int? = state.withLockUnchecked { state in
            guard !state.isRunning, !state.isAwaited, !state.hasEnded else { return nil }
            state.isAwaited = true
            return state.run
        }
        guard let run else { return }
        after(limits.start) { device in
            device.state.withLockUnchecked {
                guard $0.run == run, $0.isAwaited else { return }
                $0.isAwaited = false
                log.warning("Audio has not started in time")
                device.tell(isRunning: false, &$0)
            }
        }
    }

    /// A device can stop delivering without going away, for example when a headset changes its rate, or when CoreAudio
    /// hangs.
    private func watchForStalls(of run: Int) {
        let frames = state.withLockUnchecked { $0.io?.recordedFrames.load(ordering: .relaxed) } ?? 0
        after(limits.stall) { $0.checkProgress(since: frames, of: run) }
    }

    private func checkProgress(since frames: Int, of run: Int) {
        let (goesOn, restarts) = state.withLockUnchecked { state in
            guard state.run == run, !state.hasEnded, let io = state.io else { return (false, false) }
            guard io.recordedFrames.load(ordering: .relaxed) == frames else {
                state.stalls = 0
                tell(isRunning: true, &state)
                return (true, false)
            }
            state.stalls += 1
            guard state.stalls <= Self.maximumStallRestarts else {
                tell(isRunning: false, &state)
                return (true, false)
            }
            log.info("The audio stalled (\(io.lastRenderError.load(ordering: .relaxed))), starting it again")
            state.needsRestart = true
            return (true, true)
        }
        if restarts { follow() }
        if goesOn { watchForStalls(of: run) }
    }

    private func tell(isRunning: Bool, _ state: inout State) {
        guard !state.hasEnded, state.toldRunning != isRunning else { return }
        state.toldRunning = isRunning
        onEvent(.audioRunning(isRunning))
    }

    /// Looks regularly while muted, because the audio thread that notices the speech must not send events itself. Returns
    /// whether to look again.
    private func reportMutedSpeech() -> Bool {
        state.withLockUnchecked { state in
            state.isListening = state.isMuted && !state.hasEnded
            let isSpeaking = state.isListening && state.io?.hasNoticedMutedSpeech == true
            if !state.hasEnded, isSpeaking != state.toldSpeaking {
                state.toldSpeaking = isSpeaking
                onEvent(.speakingWhileMuted(isSpeaking))
            }
            return state.isListening
        }
    }

    /// Time that the Mac sleeps does not count.
    private func after(_ delay: Duration, _ work: @escaping @Sendable (VoiceAudioDevice) -> Void) {
        Task { [weak self] in
            try? await Task.sleep(for: delay, clock: .suspending)
            if let self { work(self) }
        }
    }
}

private extension CallAudioDevice {
    init(_ device: AudioDeviceInfo) {
        self.init(id: device.uid, name: device.name)
    }
}
