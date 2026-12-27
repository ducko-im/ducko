import DuckoCore

/// What needs the user's attention in a call, in the few words that fit the menu bar and a title bar.
enum CallWarning: Equatable {
    case speakingWhileMuted
    case reconnecting
    case noAudio
    case noCamera
    case notSharing

    /// The most pressing one.
    init?(_ call: Call) {
        if call.isSpeakingWhileMuted {
            self = .speakingWhileMuted
        } else if case .reconnecting = CallStatus(call) {
            self = .reconnecting
        } else if case .noAudio = CallStatus(call) {
            self = .noAudio
        } else {
            switch CallNotice(call) {
            case .cameraOff, .cameraNotResponding: self = .noCamera
            case .notSharing: self = .notSharing
            case nil: return nil
            }
        }
    }

    var text: String {
        switch self {
        case .speakingWhileMuted: "You’re muted"
        case .reconnecting: "Reconnecting…"
        case .noAudio: "No audio"
        case .noCamera: "No camera"
        case .notSharing: "Not sharing"
        }
    }

    /// Whether the picture's corner in the video window tells it, and in more words.
    var isToldByNotice: Bool {
        switch self {
        case .noCamera, .notSharing: true
        case .speakingWhileMuted, .reconnecting, .noAudio: false
        }
    }
}
