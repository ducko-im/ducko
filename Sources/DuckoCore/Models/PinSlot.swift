import Foundation

/// A pinned conversation's place among the pinned ones. Two conversations pinned at once can share a position, so the
/// conversation's id settles their order and every reader shows them the same way.
public struct PinSlot: Hashable, Sendable, Comparable {
    public let position: Int
    public let conversationID: UUID

    public init(position: Int, conversationID: UUID) {
        self.position = position
        self.conversationID = conversationID
    }

    public static func < (lhs: PinSlot, rhs: PinSlot) -> Bool {
        if lhs.position != rhs.position { return lhs.position < rhs.position }
        return lhs.conversationID.uuidString < rhs.conversationID.uuidString
    }
}
