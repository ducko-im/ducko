import Foundation

/// Messages that no longer need the user's attention, so a notification of them can go.
public enum SettledMessages: Sendable, Equatable {
    /// A chat was read, here or on another device. `later` holds the ids of the messages after the read position, which are
    /// not settled.
    case read(conversationID: UUID, later: Set<UUID>)
    /// A message was retracted by its sender or a room's moderator.
    case retracted(messageID: UUID)
}
