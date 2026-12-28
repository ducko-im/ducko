/// How a room action went beyond the room itself. The action throws when the room part failed. A failed bookmark update
/// rides here, for the caller to report once the action is done.
public struct RoomActionOutcome: Sendable {
    public let bookmarkError: (any Error)?
    /// Why a destroyed room's history could not be deleted, or its row not hidden when the history is kept. The other
    /// actions throw such a failure.
    public let historyError: (any Error)?

    public init(bookmarkError: (any Error)?, historyError: (any Error)? = nil) {
        self.bookmarkError = bookmarkError
        self.historyError = historyError
    }
}
