import Foundation

/// Reorders the Pinned section's conversations, for a drag and for Move Up and Move Down alike.
enum PinnedOrder {
    /// `order` with `id` moved to `slot`, the gap before the item at that index in `order`, or after the last one when
    /// `slot` is `order.count`. An id `order` does not hold leaves it unchanged.
    static func moving(_ id: UUID, to slot: Int, in order: [UUID]) -> [UUID] {
        guard let index = order.firstIndex(of: id) else { return order }
        var moved = order
        moved.remove(at: index)
        moved.insert(id, at: slot > index ? slot - 1 : slot)
        return moved
    }

    /// The slot within the Pinned section a drop above table row `row` lands in: from above its first row to below
    /// its last one. Nil for a drop anywhere else.
    static func slot(forDropRow row: Int, in rows: [ContactListRow]) -> Int? {
        guard let first = rows.firstIndex(where: { $0.pinnedConversationID != nil }),
              let last = rows.lastIndex(where: { $0.pinnedConversationID != nil }),
              (first ... last + 1).contains(row) else { return nil }
        return row - first
    }
}
