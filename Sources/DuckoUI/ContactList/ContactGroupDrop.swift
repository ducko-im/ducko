import DuckoCore
import Foundation

/// Decides the change a drop of a contact makes when it is dragged from a group's section onto another group's
/// section, its header or any of its rows. A drop moves by default and adds with Option.
enum ContactGroupDrop {
    enum Target: Equatable {
        case group(String)
        case ungrouped
    }

    /// The group whose section holds table row `row`, its header or one of its rows. Nil for a row of the Pinned or
    /// Rooms section.
    static func target(at row: Int, in rows: [ContactListRow]) -> Target? {
        guard rows.indices.contains(row) else { return nil }
        switch rows[row].section {
        case let .group(name): return name == ContactGroup.ungroupedName ? .ungrouped : .group(name)
        case .pinned, .rooms: return nil
        }
    }

    /// The table rows of the section that holds row `row`: its header and the rows shown under it.
    static func sectionRows(at row: Int, in rows: [ContactListRow]) -> ClosedRange<Int>? {
        guard rows.indices.contains(row) else { return nil }
        let section = rows[row].section
        var first = row
        while first > rows.startIndex, rows[first - 1].section == section {
            first -= 1
        }
        var last = row
        while last < rows.endIndex - 1, rows[last + 1].section == section {
            last += 1
        }
        return first ... last
    }

    /// The rows under a section's header, the ones the drop outline surrounds. Nil while the section shows none, as a
    /// collapsed one does.
    static func contactRows(inSection sectionRows: ClosedRange<Int>) -> ClosedRange<Int>? {
        sectionRows.count > 1 ? sectionRows.lowerBound + 1 ... sectionRows.upperBound : nil
    }

    /// The change a drop of `contact`, dragged from the section of `sourceGroup`, onto `target` makes. Nil when the drop
    /// is refused: onto the row's own section, onto a group the contact already has, an add to Ungrouped, or a clear of
    /// a contact without groups.
    static func change(contact: Contact, sourceGroup: String, target: Target, isCopy: Bool) -> RosterGroupChange? {
        switch target {
        case .ungrouped:
            guard sourceGroup != ContactGroup.ungroupedName, !isCopy, !contact.groups.isEmpty else { return nil }
            return .clear
        case let .group(name):
            guard name != sourceGroup, !contact.groups.contains(name) else { return nil }
            let mode = isCopy ? GroupMoveMode.add : GroupMoveMode(section: .group(sourceGroup), contact: contact)
            return mode.change(to: name)
        }
    }
}
