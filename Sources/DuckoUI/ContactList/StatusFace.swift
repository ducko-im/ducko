import DuckoCore

/// The duck's face for a status, as the Dock icon and the menu bar item draw it. The raw value is the name the artwork
/// files carry.
public enum StatusFace: String, CaseIterable, Sendable {
    case available = "Available"
    case idle = "Idle"
    case away = "Away"
    case doNotDisturb = "DoNotDisturb"
    case offline = "Offline"

    static func resolve(status: PresenceService.PresenceStatus, isAutoAway: Bool) -> StatusFace {
        switch status {
        case .available: .available
        case .away: isAutoAway ? .idle : .away
        case .xa: .away
        case .dnd: .doNotDisturb
        case .offline: .offline
        }
    }
}
