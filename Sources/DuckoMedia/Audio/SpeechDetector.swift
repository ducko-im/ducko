import Foundation

/// Tells speech from other sounds by its loudness: speech rises and falls with every syllable, a hum stays level, and a
/// click is over at once. Runs on the realtime thread, so it neither allocates nor waits.
struct SpeechDetector {
    /// Digital silence, in dB below full scale like every level here.
    static let silence: Float = -100

    private static let blocksPerSecond = 100
    private static let quietestSpeech: Float = -50
    private static let distanceToNoise: Float = 10
    /// Echo cancellation leaves less of the other side's voice than this, even while it still learns the room.
    private static let distanceToFarVoice: Float = 25
    /// Speech begins with this many loud blocks among the latest ones, some of them well off the average.
    private static let beginning = (latest: 80, loud: 30, uneven: 10, unevenness: Float(3))
    /// Speech ends when fewer blocks than this are left, so a pause between two words does not end it.
    private static let ending = (latest: 100, loud: 5)

    private(set) var isSpeaking = false

    private let blockLength: Int
    private var energy: Float = 0
    private var samplesInBlock = 0
    /// Rings of the last two seconds.
    private var levels = InlineArray<200, Float>(repeating: silence)
    private var isLoud = InlineArray<200, Bool>(repeating: false)
    private var blocks = 0

    init(sampleRate: Double) {
        self.blockLength = max(Int(sampleRate) / Self.blocksPerSecond, 1)
    }

    /// `farLevel` is how loud the other side's voice left the speaker a moment ago.
    mutating func process(_ samples: UnsafeBufferPointer<Int16>, farLevel: Float) {
        for sample in samples {
            let value = Float(sample) / 32768
            energy += value * value
            samplesInBlock += 1
            guard samplesInBlock == blockLength else { continue }
            finishBlock(level: Self.level(energy: energy, count: blockLength), farLevel: farLevel)
            energy = 0
            samplesInBlock = 0
        }
    }

    static func level(of samples: UnsafeBufferPointer<Int16>) -> Float {
        var energy: Float = 0
        for sample in samples {
            let value = Float(sample) / 32768
            energy += value * value
        }
        return level(energy: energy, count: samples.count)
    }

    private static func level(energy: Float, count: Int) -> Float {
        max(silence, 10 * log10(max(energy / Float(max(count, 1)), 1e-12)))
    }

    private mutating func finishBlock(level: Float, farLevel: Float) {
        let position = blocks % levels.count
        blocks += 1
        levels[position] = level
        let loudness = max(Self.quietestSpeech, noiseLevel() + Self.distanceToNoise, farLevel - Self.distanceToFarVoice)
        isLoud[position] = level > loudness
        isSpeaking = isSpeaking ? !hasEnded() : hasBegun()
    }

    /// The quietest moment of the last two seconds, which speech always leaves room for.
    private func noiseLevel() -> Float {
        var lowest: Float = 0
        for index in 0 ..< min(blocks, levels.count) {
            lowest = min(lowest, levels[index])
        }
        return lowest
    }

    private func hasBegun() -> Bool {
        var loud = 0
        var sum: Float = 0
        for age in 0 ..< min(blocks, Self.beginning.latest) {
            let index = index(age: age)
            guard isLoud[index] else { continue }
            loud += 1
            sum += levels[index]
        }
        guard loud >= Self.beginning.loud else { return false }
        let mean = sum / Float(loud)
        var uneven = 0
        for age in 0 ..< min(blocks, Self.beginning.latest) {
            let index = index(age: age)
            if isLoud[index], abs(levels[index] - mean) > Self.beginning.unevenness { uneven += 1 }
        }
        return uneven >= Self.beginning.uneven
    }

    private func hasEnded() -> Bool {
        var loud = 0
        for age in 0 ..< min(blocks, Self.ending.latest) where isLoud[index(age: age)] {
            loud += 1
        }
        return loud < Self.ending.loud
    }

    private func index(age: Int) -> Int {
        (blocks - 1 - age) % levels.count
    }
}
