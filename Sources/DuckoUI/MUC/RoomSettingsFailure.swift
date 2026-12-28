import Foundation

/// A Room Settings failure that needs more than the underlying error's text to make sense on its own.
enum RoomSettingsFailure: LocalizedError {
    case roleChange(address: String, any Error)
    /// What failed after the room was destroyed: its bookmark, its history, or both. One failure carries both because
    /// Contacts holds one notice. Without `includeHistory`, `history` is why the room could not be taken off the list.
    case destroyedRoom(bookmark: (any Error)?, history: (any Error)?, includeHistory: Bool)

    var errorDescription: String? {
        switch self {
        case let .roleChange(address, error):
            "\(address): \(error.localizedDescription)"
        case let .destroyedRoom(bookmark, history, includeHistory):
            "The room was destroyed. " + [
                bookmark.map { "Its bookmark could not be updated: \($0.localizedDescription)" },
                history.map {
                    "\(includeHistory ? "Its history could not be deleted" : "It could not be removed from the list"): \($0.localizedDescription)"
                }
            ].compactMap(\.self).joined(separator: "\n")
        }
    }
}
