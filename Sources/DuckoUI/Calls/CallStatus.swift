import DuckoCore
import Foundation

/// What an open call is doing, as its row in the chat, its popover and the menu bar item tell it.
enum CallStatus: Equatable {
    /// Placed here, and no device of the other side is known to ring yet.
    case calling
    /// Placed here, and the other side rings.
    case ringing
    /// Someone calls, whether or not it rings here.
    case incoming
    /// Placed on another of the user's devices.
    case placedElsewhere
    case connecting
    case running(since: Date)
    case reconnecting
    /// The call runs, but the audio hardware does not respond.
    case noAudio

    /// Nil for a call that is over as far as this device can tell, which waits to learn how it ended.
    init?(_ call: Call) {
        switch call.phase {
        case .proposing: self = .calling
        case .peerRinging: self = .ringing
        case .ringingHere, .quiet: self = call.isAnswering ? .connecting : .incoming
        case .placedElsewhere: self = .placedElsewhere
        case .undecided: return nil
        case .connecting: self = .connecting
        case .live:
            if call.isReconnecting {
                self = .reconnecting
            } else if call.hasAudioTrouble {
                self = .noAudio
            } else {
                self = .running(since: call.connectedAt ?? call.startedAt)
            }
        }
    }

    /// Whether this device is in the call or placed it, so that muting and hanging up do something.
    var hasControls: Bool {
        switch self {
        case .calling, .ringing, .connecting, .running, .reconnecting, .noAudio: true
        case .incoming, .placedElsewhere: false
        }
    }

    var isWarning: Bool {
        switch self {
        case .reconnecting, .noAudio: true
        case .calling, .ringing, .incoming, .placedElsewhere, .connecting, .running: false
        }
    }

    /// The status in words. A running call shows its time in place of them, as it is at `date`.
    func text(at date: Date) -> String {
        switch self {
        case .calling: "Calling…"
        case .ringing: "Ringing…"
        case .incoming: "Calling you…"
        case .placedElsewhere: "Calling from another device…"
        case .connecting: "Connecting…"
        case let .running(start): CallRecord.time(Self.seconds(from: start, to: date))
        case .reconnecting: "Reconnecting…"
        case .noAudio: "Audio isn’t working"
        }
    }

    /// `text(at:)` as VoiceOver is to read it.
    func spokenText(at date: Date) -> String {
        guard case let .running(start) = self else { return text(at: date) }
        return CallRecord.spokenTime(Self.seconds(from: start, to: date))
    }

    /// The whole seconds of a call that began at `start`. A clock that ticks on the second can be a hair early.
    static func seconds(from start: Date, to date: Date) -> Int {
        max(0, Int(date.timeIntervalSince(start) + 0.05))
    }
}

extension CallRecord {
    /// A call's length in words, since VoiceOver reads the "12:34" of `time(_:)` as a time of day.
    static func spokenTime(_ seconds: Int) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
    }
}
