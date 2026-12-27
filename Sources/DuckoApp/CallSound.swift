import Foundation

/// A sound of a call, made from a few notes.
enum CallSound: CaseIterable {
    /// Repeats while someone calls.
    case ringtone
    /// Repeats while the other side rings.
    case ringback
    case connected
    case ended
    case muted
    case unmuted

    /// A tone within a note, which fades to a third within `decay` seconds.
    private struct Partial {
        let ratio: Double
        let strength: Double
        let decay: Double
    }

    private struct Note {
        let frequency: Double
        let start: Double
        let length: Double
        let strength: Double
        /// The time the note takes to reach its full strength, since a sudden start clicks.
        let attack: Double
        let partials: [Partial]

        /// A little of the octave and the twelfth above keeps it from sounding like a test tone.
        static func soft(_ frequency: Double, at start: Double, decay: Double, strength: Double) -> Note {
            Note(frequency: frequency, start: start, length: 6 * decay, strength: strength, attack: 0.006, partials: [
                Partial(ratio: 1, strength: 1, decay: decay), Partial(ratio: 2, strength: 0.25, decay: decay),
                Partial(ratio: 3, strength: 0.08, decay: decay)
            ])
        }

        /// A wooden bar, whose overtones are gone long before its tone. `key` counts semitones, and 69 is the A of 440 Hz.
        static func marimba(_ key: Int, at start: Double, decay: Double, strength: Double) -> Note {
            Note(frequency: 440 * pow(2, Double(key - 69) / 12), start: start, length: 5 * decay, strength: strength, attack: 0.002, partials: [
                Partial(ratio: 1, strength: 1, decay: decay), Partial(ratio: 3.93, strength: 0.35, decay: 0.22 * decay),
                Partial(ratio: 9.2, strength: 0.12, decay: 0.012)
            ])
        }
    }

    private static let sampleRate = 44100
    /// The time a note takes to fall silent at its end, since a sudden end clicks too.
    private static let release = 0.02

    private var notes: [Note] {
        switch self {
        case .ringtone: Self.tune
        case .ringback: [.soft(440, at: 0, decay: 0.28, strength: 0.16), .soft(554.37, at: 0.22, decay: 0.34, strength: 0.16)]
        case .connected: [.soft(523.25, at: 0, decay: 0.1, strength: 0.22), .soft(783.99, at: 0.11, decay: 0.18, strength: 0.22)]
        case .ended: [.soft(659.26, at: 0, decay: 0.1, strength: 0.22), .soft(440, at: 0.13, decay: 0.2, strength: 0.22)]
        case .muted: [.soft(392, at: 0, decay: 0.05, strength: 0.14)]
        case .unmuted: [.soft(587.33, at: 0, decay: 0.05, strength: 0.14)]
        }
    }

    /// A bouncy tune over a bass, whose notes are given by the step they begin on.
    private static var tune: [Note] {
        let step = 0.15
        let melody = [(0, 72), (2, 76), (3, 79), (5, 81), (6, 79), (8, 76), (10, 79), (11, 84), (13, 81), (14, 84)]
        let bass = [(0, 48), (3, 55), (6, 48), (8, 53), (11, 55), (14, 48)]
        return melody.map { .marimba($1, at: Double($0) * step, decay: 0.22, strength: 0.108) }
            + bass.map { .marimba($1, at: Double($0) * step, decay: 0.3, strength: 0.095) }
    }

    /// The sound as mono samples of 16 bits.
    private var samples: [Int16] {
        let rate = Double(Self.sampleRate)
        let notes = notes
        var levels = [Double](repeating: 0, count: Int((notes.map { $0.start + $0.length }.max() ?? 0) * rate))
        for note in notes {
            let first = Int(note.start * rate)
            for index in first ..< min(levels.count, first + Int(note.length * rate)) {
                let time = Double(index - first) / rate
                let tone = note.partials.reduce(0) { sum, partial in
                    sum + partial.strength * exp(-time / partial.decay) * sin(2 * .pi * note.frequency * partial.ratio * time)
                }
                levels[index] += note.strength * tone * min(1, time / note.attack, (note.length - time) / Self.release)
            }
        }
        return levels.map { Int16(max(-1, min(1, $0)) * Double(Int16.max)) }
    }

    /// The sound as a WAV file.
    var wave: Data {
        let samples = samples
        let bytes = UInt32(samples.count * MemoryLayout<Int16>.size)
        var data = Data()
        func append(_ value: some FixedWidthInteger) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        append(36 + bytes)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1)) // PCM
        append(UInt16(1)) // Channels
        append(UInt32(Self.sampleRate))
        append(UInt32(Self.sampleRate * MemoryLayout<Int16>.size))
        append(UInt16(MemoryLayout<Int16>.size))
        append(UInt16(Int16.bitWidth))
        data.append(contentsOf: "data".utf8)
        append(bytes)
        samples.forEach { append($0) }
        return data
    }
}
