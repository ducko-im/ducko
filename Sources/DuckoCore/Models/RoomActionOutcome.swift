/// How a room action went beyond the room itself. The action throws when the room part failed. A bookmark update that
/// failed after it rides here, for the caller to report once the action is done.
public struct RoomActionOutcome: Sendable {
    public let bookmarkError: (any Error)?

    public init(bookmarkError: (any Error)?) {
        self.bookmarkError = bookmarkError
    }
}
