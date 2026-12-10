import Foundation

/// A row in the Pinned section, which Move Up and Move Down swap with its neighbor there.
struct PinnedMove {
    let conversationID: UUID
    /// The Pinned section's conversations, top to bottom.
    let visibleOrder: [UUID]

    /// The Pinned section's order with the row moved up one place, or nil for the first row.
    var movedUp: [UUID]? {
        guard let index = visibleOrder.firstIndex(of: conversationID), index > visibleOrder.startIndex else { return nil }
        return PinnedOrder.moving(conversationID, to: index - 1, in: visibleOrder)
    }

    /// The Pinned section's order with the row moved down one place, or nil for the last row.
    var movedDown: [UUID]? {
        guard let index = visibleOrder.firstIndex(of: conversationID), index + 1 < visibleOrder.endIndex else { return nil }
        return PinnedOrder.moving(conversationID, to: index + 2, in: visibleOrder)
    }

    /// The move of the row at `index`, or nil when it is not in the Pinned section.
    static func make(rows: [ContactListRow], index: Int) -> PinnedMove? {
        guard rows.indices.contains(index), let conversationID = rows[index].pinnedConversationID else { return nil }
        return PinnedMove(conversationID: conversationID, visibleOrder: rows.compactMap(\.pinnedConversationID))
    }
}
