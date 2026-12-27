import AudioToolbox
import CWebRTCAudio
import Foundation
import Synchronization

/// The gate between the hardware's audio thread and the engine. The callbacks work with constants, atomics and state that
/// only they touch, so they never wait for another thread. The engine's two blocks do take short locks of their own.
///
/// The engine's blocks run only while the gate lets them through, and whoever shuts it can wait for the last one. That
/// wait is short, since no call into CoreAudio happens in between.
final class RealtimeIO: Sendable {
    static let maximumFrames = 8192
    /// How fast the memory of a loud moment of the other side fades, in dB per second. Its echo comes up to 300 ms later.
    private static let farLevelFading: Float = 20
    /// How long the user's speech goes unnoticed after they muted, in seconds: they may still finish the last word.
    private static let muteHoldOff = 1.0

    /// All that arrived from the microphone, also what the gate kept back.
    let recordedFrames = Atomic(0)
    let lastRenderError = Atomic<OSStatus>(noErr)

    private let isPlaying = Atomic(false)
    private let isRecording = Atomic(false)
    /// Whether a unit runs whose format the engine knows.
    private let isOpen = Atomic(false)
    /// Whether the call is over, which no unit that starts late can change.
    private let isShut = Atomic(false)
    private let runningCallbacks = Atomic(0)
    private let isMuted: Atomic<Bool>
    private let hasNoticedSpeech = Atomic(false)
    private let farLevel = Atomic(SpeechDetector.silence.bitPattern)

    // Constant, and the engine's to call from any one thread.
    private nonisolated(unsafe) let getPlayoutData: RTCAudioDeviceGetPlayoutDataBlock
    private nonisolated(unsafe) let deliverRecordedData: RTCAudioDeviceDeliverRecordedDataBlock

    // Only the callbacks of the one unit that runs touch these, and `open(sampleRate:)` while none runs. The gate's atomics
    // order the two.
    private nonisolated(unsafe) var sampleRate = 0.0
    private nonisolated(unsafe) var detector: SpeechDetector?
    private nonisolated(unsafe) var framesSinceMuting = 0.0
    private nonisolated(unsafe) var gain: Float = 1

    init(delegate: any RTCAudioDeviceDelegate, isMuted: Bool) {
        self.getPlayoutData = delegate.getPlayoutData
        self.deliverRecordedData = delegate.deliverRecordedData
        self.isMuted = Atomic(isMuted)
    }

    // MARK: - The Gate

    /// Lets the callbacks of a unit through to the engine, unless the call is over, and forgets what was heard before.
    func open(sampleRate: Double) {
        self.sampleRate = sampleRate
        detector = nil
        gain = isMuted.load(ordering: .relaxed) ? 0 : 1
        hasNoticedSpeech.store(false, ordering: .relaxed)
        farLevel.store(SpeechDetector.silence.bitPattern, ordering: .relaxed)
        isOpen.store(true, ordering: .sequentiallyConsistent)
    }

    /// Waits for a running callback, since the engine replaces the buffers a callback uses when the format changes.
    func close() {
        isOpen.store(false, ordering: .sequentiallyConsistent)
        waitForCallbacks()
    }

    /// Closes the gate for good, without waiting.
    func shut() {
        isShut.store(true, ordering: .sequentiallyConsistent)
    }

    /// Returns once no callback uses the engine that came through before the gate was closed.
    func waitForCallbacks() {
        while runningCallbacks.load(ordering: .sequentiallyConsistent) > 0 {
            usleep(200)
        }
    }

    // MARK: - What the Call Wants

    var isActive: Bool {
        isActive(.input) || isActive(.output)
    }

    func isActive(_ direction: AudioDirection) -> Bool {
        switch direction {
        case .input: isRecording.load(ordering: .sequentiallyConsistent)
        case .output: isPlaying.load(ordering: .sequentiallyConsistent)
        }
    }

    func activate(_ direction: AudioDirection) {
        setActive(direction, true)
    }

    /// Waits for a running callback, because the engine resets what it uses before it starts the direction again.
    func deactivate(_ direction: AudioDirection) {
        setActive(direction, false)
        waitForCallbacks()
    }

    private func setActive(_ direction: AudioDirection, _ isActive: Bool) {
        switch direction {
        case .input: isRecording.store(isActive, ordering: .sequentiallyConsistent)
        case .output: isPlaying.store(isActive, ordering: .sequentiallyConsistent)
        }
    }

    func setMuted(_ isMuted: Bool) {
        self.isMuted.store(isMuted, ordering: .relaxed)
    }

    /// Whether the user speaks although they are muted.
    var hasNoticedMutedSpeech: Bool {
        hasNoticedSpeech.load(ordering: .relaxed)
    }

    // MARK: - Callbacks

    func play(
        _ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>, _ time: UnsafePointer<AudioTimeStamp>,
        _ frames: UInt32, _ buffers: UnsafeMutablePointer<AudioBufferList>
    ) -> OSStatus {
        let status = throughGate(.output) {
            let status = getPlayoutData(flags, time, 0, frames, buffers)
            if isMuted.load(ordering: .relaxed) { rememberFarLevel(buffers, frames) }
            return status
        }
        if let status { return status }
        for buffer in UnsafeMutableAudioBufferListPointer(buffers) {
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        }
        flags.pointee.insert(.unitRenderAction_OutputIsSilence)
        return noErr
    }

    func record(
        _ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>, _ time: UnsafePointer<AudioTimeStamp>,
        _ frames: UInt32, _ buffers: UnsafePointer<AudioBufferList>
    ) -> OSStatus {
        recordedFrames.add(Int(frames), ordering: .relaxed)
        return throughGate(.input) {
            if let samples = Self.samples(buffers, frames) {
                let isMuted = isMuted.load(ordering: .relaxed)
                listenForSpeech(samples, isMuted: isMuted)
                silence(samples, isMuted: isMuted)
            }
            return deliverRecordedData(flags, time, 1, frames, buffers, nil, nil)
        } ?? noErr
    }

    private func throughGate(_ direction: AudioDirection, _ body: () -> OSStatus) -> OSStatus? {
        runningCallbacks.add(1, ordering: .sequentiallyConsistent)
        defer { runningCallbacks.subtract(1, ordering: .sequentiallyConsistent) }
        guard isOpen.load(ordering: .sequentiallyConsistent), !isShut.load(ordering: .sequentiallyConsistent), isActive(direction) else { return nil }
        return body()
    }

    // MARK: - Muting

    private func listenForSpeech(_ samples: UnsafeMutableBufferPointer<Int16>, isMuted: Bool) {
        guard isMuted else {
            detector = nil
            hasNoticedSpeech.store(false, ordering: .relaxed)
            return
        }
        if detector == nil {
            detector = SpeechDetector(sampleRate: sampleRate)
            framesSinceMuting = 0
        }
        framesSinceMuting += Double(samples.count)
        guard framesSinceMuting > Self.muteHoldOff * sampleRate else { return }
        detector?.process(UnsafeBufferPointer(samples), farLevel: Float(bitPattern: farLevel.load(ordering: .relaxed)))
        hasNoticedSpeech.store(detector?.isSpeaking ?? false, ordering: .relaxed)
    }

    /// Fades out or in over one buffer, since a hard cut clicks.
    private func silence(_ samples: UnsafeMutableBufferPointer<Int16>, isMuted: Bool) {
        let target: Float = isMuted ? 0 : 1
        guard gain != 1 || target != 1 else { return }
        let step = (target - gain) / Float(samples.count)
        for index in samples.indices {
            gain += step
            samples[index] = Int16(Float(samples[index]) * min(max(gain, 0), 1))
        }
        gain = target
    }

    private func rememberFarLevel(_ buffers: UnsafePointer<AudioBufferList>, _ frames: UInt32) {
        guard let samples = Self.samples(buffers, frames) else { return }
        let faded = Float(bitPattern: farLevel.load(ordering: .relaxed)) - Self.farLevelFading * Float(Double(frames) / sampleRate)
        farLevel.store(max(SpeechDetector.level(of: UnsafeBufferPointer(samples)), faded).bitPattern, ordering: .relaxed)
    }

    private static func samples(_ buffers: UnsafePointer<AudioBufferList>, _ frames: UInt32) -> UnsafeMutableBufferPointer<Int16>? {
        guard let data = buffers.pointee.mBuffers.mData, frames > 0 else { return nil }
        return UnsafeMutableBufferPointer(start: data.assumingMemoryBound(to: Int16.self), count: Int(frames))
    }
}
