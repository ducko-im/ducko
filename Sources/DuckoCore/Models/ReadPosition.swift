import Foundation

/// The newest message the user has read in a chat, sent or received.
public struct ReadPosition: Sendable, Equatable {
    public let messageID: UUID
    /// When that message was sent.
    public let timestamp: Date

    public init(messageID: UUID, timestamp: Date) {
        self.messageID = messageID
        self.timestamp = timestamp
    }
}
