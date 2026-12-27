import Foundation

/// The devices for calls, by the id of a `CallAudioDevice` or `CallCameraDevice`, or `nil` for the system's choice.
@MainActor @Observable
final class CallPreferences {
    private enum Keys {
        static let microphoneID = "callMicrophoneID"
        static let speakerID = "callSpeakerID"
        static let cameraID = "callCameraID"
    }

    static let shared = CallPreferences(defaults: PreferencesDefaults.store)

    private let defaults: UserDefaults

    var microphoneID: String? {
        didSet { defaults.set(microphoneID, forKey: Keys.microphoneID) }
    }

    var speakerID: String? {
        didSet { defaults.set(speakerID, forKey: Keys.speakerID) }
    }

    var cameraID: String? {
        didSet { defaults.set(cameraID, forKey: Keys.cameraID) }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        self.microphoneID = defaults.string(forKey: Keys.microphoneID)
        self.speakerID = defaults.string(forKey: Keys.speakerID)
        self.cameraID = defaults.string(forKey: Keys.cameraID)
    }
}
