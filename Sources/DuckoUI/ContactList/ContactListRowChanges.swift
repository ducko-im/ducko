import Foundation

/// How the table goes from one list of rows to the next. The indexes hold only when applied in this order inside one
/// `NSTableView` update, which applies each call to the rows the earlier ones left: the rows that leave, then the rows
/// that move, then the rows that arrive. A contact or room that changes section, as pinning it does, moves rather than
/// leaving one place and arriving at another, so the table shows one row travelling.
struct ContactListRowChanges: Equatable {
    struct Move: Equatable {
        let from: Int
        let to: Int
    }

    /// Indexes in the old rows.
    var removals = IndexSet()
    /// Applied one after another to the rows left after the removals.
    var moves: [Move] = []
    /// Indexes in the new rows.
    var insertions = IndexSet()
    /// Indexes in the new rows of rows that moved to another section, whose cells show the old row until re-hosted.
    var changedSections = IndexSet()

    init(old: [ContactListRow], new: [ContactListRow]) {
        // Each new row takes at most one old row, in order, so rows that repeat an id or an identity pair off one to
        // one and the table's row count always matches the new rows.
        var newIndexForOld: [Int: Int] = [:]
        var unclaimedByID = Self.indexes(of: new.indices) { new[$0].id }
        for (oldIndex, row) in old.enumerated() {
            if let newIndex = unclaimedByID[row.id]?.popFirst() { newIndexForOld[oldIndex] = newIndex }
        }
        // A row left unmatched that shows the same contact or room as a new unmatched row changed section. A contact
        // in two groups that is pinned moves one of its rows and loses the other, and unpinning it does the reverse.
        let matchedByID = Set(newIndexForOld.values)
        var unclaimedByIdentity = Self.indexes(of: new.indices.filter { !matchedByID.contains($0) }) { new[$0].moveIdentity }
        for (oldIndex, row) in old.enumerated() where newIndexForOld[oldIndex] == nil {
            guard let identity = row.moveIdentity, let newIndex = unclaimedByIdentity[identity]?.popFirst() else { continue }
            newIndexForOld[oldIndex] = newIndex
            changedSections.insert(newIndex)
        }

        let matched = Set(newIndexForOld.values)
        self.removals = IndexSet(old.indices.filter { newIndexForOld[$0] == nil })
        self.insertions = IndexSet(new.indices.filter { !matched.contains($0) })

        var current = old.indices.compactMap { newIndexForOld[$0] }
        for (position, target) in current.sorted().enumerated() where current[position] != target {
            guard let from = current.firstIndex(of: target) else { continue }
            moves.append(Move(from: from, to: position))
            current.remove(at: from)
            current.insert(target, at: position)
        }
    }

    /// The indexes under each key, in order. An index without a key is left out.
    private static func indexes(of indices: some Sequence<Int>, key: (Int) -> String?) -> [String: ArraySlice<Int>] {
        var indexes: [String: ArraySlice<Int>] = [:]
        for index in indices {
            if let key = key(index) { indexes[key, default: []].append(index) }
        }
        return indexes
    }
}
