import DuckoCore
import Foundation

/// How choosing a group regroups a contact: a move out of the group the action began in, or an add that keeps all
/// their groups.
public enum GroupMoveMode: Codable, Hashable, Sendable {
    /// `from` is the group the contact leaves, or nil when the move makes the chosen group their only one.
    case move(from: String?)
    case add

    /// A move from the group of the row the action began on. A row outside the contact's groups, such as a pinned row or
    /// the Ungrouped row of a contact without groups, moves them into the chosen group alone.
    init(section: ContactListSection, contact: Contact) {
        switch section {
        case let .group(name) where contact.groups.contains(name):
            self = .move(from: name)
        case .group, .pinned, .rooms:
            self = .move(from: nil)
        }
    }

    func change(to group: String) -> RosterGroupChange {
        switch self {
        case let .move(from?): .edit(add: [group], remove: [from])
        case .move(from: nil): .set([group])
        case .add: .edit(add: [group], remove: [])
        }
    }
}
