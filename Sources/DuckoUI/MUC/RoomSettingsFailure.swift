import Foundation

/// A Room Settings failure that needs more than the underlying error's text to make sense on its own.
enum RoomSettingsFailure: LocalizedError {
    case roleChange(address: String, any Error)

    var errorDescription: String? {
        switch self {
        case let .roleChange(address, error):
            "\(address): \(error.localizedDescription)"
        }
    }
}
