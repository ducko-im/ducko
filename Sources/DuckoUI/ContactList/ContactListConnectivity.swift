import DuckoCore
import Foundation

/// The `contact-list` element's accessibility value, which UI integration tests poll to gate on the live handshake
/// completing: `contact-row-*` can render from the cached roster before the new client finishes binding, so it is not
/// a safe connectivity gate by itself.
enum ContactListConnectivity: String {
    case connected
    case connecting
    case offline

    /// Connected while any account is connected, connecting while none is and one is connecting, else offline.
    init(states: [UUID: AccountService.ConnectionState]) {
        var isConnecting = false
        for state in states.values {
            switch state {
            case .connected:
                self = .connected
                return
            case .connecting: isConnecting = true
            case .disconnected, .error: break
            }
        }
        self = isConnecting ? .connecting : .offline
    }
}
