import DuckoCore

/// The duck's face for a status, as the Dock icon and the menu bar item draw it. The duck wears a straw hat for Away and
/// headphones for Do Not Disturb. While the user is idle, it sleeps in every status but Offline. The raw value is the name
/// the artwork files carry.
public enum StatusFace: String, CaseIterable, Sendable {
    case available = "Available"
    case idle = "Idle"
    case away = "Away"
    case awayIdle = "AwayIdle"
    case doNotDisturb = "DoNotDisturb"
    case doNotDisturbIdle = "DoNotDisturbIdle"
    case offline = "Offline"

    /// `isAutoAway` tells an Away that replaced Available from one the user picked.
    static func resolve(status: PresenceService.PresenceStatus, isUserIdle: Bool, isAutoAway: Bool) -> StatusFace {
        switch status {
        case .available: isUserIdle ? .idle : .available
        case .away where isAutoAway: .idle
        case .away, .xa: isUserIdle ? .awayIdle : .away
        case .dnd: isUserIdle ? .doNotDisturbIdle : .doNotDisturb
        case .offline: .offline
        }
    }

    /// The face a sleeping duck wakes up with, or `nil` for a face that is not asleep.
    public var awakened: StatusFace? {
        switch self {
        case .idle: .available
        case .awayIdle: .away
        case .doNotDisturbIdle: .doNotDisturb
        case .available, .away, .doNotDisturb, .offline: nil
        }
    }
}
