import AppKit
import DuckoCore

/// Makes and plays sounds off the main thread, since the audio system can block while a call's audio is made ready at the same
/// time.
enum SoundPlayer {
    /// A sound that had to wait for longer than this is out of date.
    private static let patience: Duration = .seconds(1)
    private static let queue = DispatchQueue(label: "im.ducko.app.sounds", qos: .userInitiated)
    private static let sounds = CallSound.allCases.reduce(into: [:]) { $0[$1] = NSSound(data: $1.wave) }

    /// Plays `sound` from its beginning on the speaker with the id of a `CallAudioDevice`, or on the system's with `nil` or
    /// when that one is gone.
    static func play(_ sound: CallSound, on speakerID: String? = nil) {
        // Even a sound makes macOS ask for the microphone where one device is both speaker and microphone, as in a VM.
        guard !BuildEnvironment.usesSyntheticCallMedia else { return }
        let requested = ContinuousClock.now
        queue.async {
            guard requested.duration(to: .now) < patience, let sound = sounds[sound] else { return }
            sound.stop()
            sound.playbackDeviceIdentifier = speakerID
            if !sound.play(), speakerID != nil {
                sound.playbackDeviceIdentifier = nil
                sound.play()
            }
        }
    }

    static func stop(_ sound: CallSound) {
        guard !BuildEnvironment.usesSyntheticCallMedia else { return }
        queue.async { sounds[sound]?.stop() }
    }
}

/// A sound that repeats until it is stopped.
@MainActor
final class RepeatedSound {
    private let sound: CallSound
    private let interval: Duration
    private var repeating: Task<Void, Never>?

    init(_ sound: CallSound, every interval: Duration) {
        self.sound = sound
        self.interval = interval
    }

    /// Plays each time on what `speakerID` gives then, as in `SoundPlayer`. While it repeats already, it goes on.
    func start(on speakerID: @escaping @MainActor () -> String? = { nil }) {
        guard repeating == nil else { return }
        repeating = Task { [sound, interval] in
            while !Task.isCancelled {
                SoundPlayer.play(sound, on: speakerID())
                try? await Task.sleep(for: interval)
            }
        }
    }

    func stop() {
        guard let repeating else { return }
        repeating.cancel()
        self.repeating = nil
        SoundPlayer.stop(sound)
    }
}
