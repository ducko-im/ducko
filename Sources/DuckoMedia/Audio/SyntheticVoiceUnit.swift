import AudioToolbox
import Foundation
import Logging
import Synchronization

private let log = Logger(label: "im.ducko.media.audio")

/// What a `SyntheticVoiceUnit` records and plays instead of a microphone and a speaker. Called every 10 ms on its thread.
protocol SyntheticAudio: Sendable {
    func record(into samples: UnsafeMutableBufferPointer<Int16>, sampleRate: Double)
    func play(_ samples: UnsafeBufferPointer<Int16>, sampleRate: Double)
}

/// A tone in place of the microphone. Nothing is played, but the debug log says every second how loud it would have been.
final class ToneAudio: SyntheticAudio {
    private static let frequency = 440.0
    private static let amplitude = 8000.0

    private let position = Atomic(0)
    private let heard = Mutex((peak: 0, frames: 0))

    func record(into samples: UnsafeMutableBufferPointer<Int16>, sampleRate: Double) {
        let start = position.add(samples.count, ordering: .relaxed).oldValue
        for index in samples.indices {
            samples[index] = Int16(Self.amplitude * sin(2 * .pi * Self.frequency * Double(start + index) / sampleRate))
        }
    }

    func play(_ samples: UnsafeBufferPointer<Int16>, sampleRate: Double) {
        let loudest = samples.reduce(0) { max($0, abs(Int($1))) }
        let peak: Int? = heard.withLock { heard in
            heard = (max(heard.peak, loudest), heard.frames + samples.count)
            guard heard.frames >= Int(sampleRate) else { return nil }
            defer { heard = (0, 0) }
            return heard.peak
        }
        if let peak { log.debug("Heard a second of the call, peak \(peak)") }
    }
}

/// Runs the engine's audio from a clock, without hardware.
final class SyntheticVoiceUnit: VoiceIOUnit {
    private static let defaultSampleRate = 48000.0
    private static let period = 0.01

    private let audio: any SyntheticAudio
    private var sampleRate = defaultSampleRate
    private var io: RealtimeIO?
    private var clock: Clock?

    init(audio: any SyntheticAudio) {
        self.audio = audio
    }

    deinit {
        stop()
    }

    func prepare() {}

    func configure(for route: AudioRoute?) -> VoiceIOFormat {
        sampleRate = route?.input.sampleRate ?? Self.defaultSampleRate
        return VoiceIOFormat(sampleRate: sampleRate, bufferDuration: Self.period, inputLatency: 0, outputLatency: 0)
    }

    func start(_ io: RealtimeIO) {
        guard clock == nil else { return }
        io.open(sampleRate: sampleRate)
        self.io = io
        let clock = Clock()
        self.clock = clock
        let thread = Thread { [audio, sampleRate] in
            Self.run(io, audio: audio, sampleRate: sampleRate, clock: clock)
            clock.hasEnded.signal()
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        guard let clock else { return }
        clock.isStopped.store(true, ordering: .relaxed)
        io?.close()
        clock.hasEnded.wait()
        self.clock = nil
    }

    private static func run(_ io: RealtimeIO, audio: any SyntheticAudio, sampleRate: Double, clock: Clock) {
        let samples = UnsafeMutableBufferPointer<Int16>.allocate(capacity: Int(sampleRate * period))
        defer { samples.deallocate() }
        let frames = UInt32(samples.count)
        var next = Date()
        var sampleTime = 0.0
        while !clock.isStopped.load(ordering: .relaxed) {
            var flags = AudioUnitRenderActionFlags()
            var time = AudioTimeStamp()
            time.mHostTime = mach_absolute_time()
            time.mSampleTime = sampleTime
            time.mFlags = .sampleHostTimeValid
            var buffers = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: frames * 2, mData: UnsafeMutableRawPointer(samples.baseAddress))
            )
            audio.record(into: samples, sampleRate: sampleRate)
            _ = io.record(&flags, &time, frames, &buffers)
            _ = io.play(&flags, &time, frames, &buffers)
            audio.play(UnsafeBufferPointer(samples), sampleRate: sampleRate)
            sampleTime += Double(frames)
            next += period
            Thread.sleep(until: next)
        }
    }

    private final class Clock: Sendable {
        let isStopped = Atomic(false)
        let hasEnded = DispatchSemaphore(value: 0)
    }
}
