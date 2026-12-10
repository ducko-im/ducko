import Foundation

/// What `GroupPicker` has chosen. Its cases are distinct tags, so a group the user named "None" or "New Group…" never
/// stands for the picker's own items.
enum GroupChoice: Hashable {
    case none
    case group(String)
    /// The contact's several groups, left as they are.
    case multiple
    case newGroup

    /// The choice that shows `groups` as they are.
    init(groups: [String]) {
        switch groups.count {
        case 0: self = .none
        case 1: self = .group(groups[0])
        default: self = .multiple
        }
    }

    /// The groups this choice stands for, given the contact's `current` groups and the typed `newGroupName`. Nil while
    /// New Group… has no name yet.
    func groups(current: [String], newGroupName: String) -> [String]? {
        switch self {
        case .none:
            return []
        case let .group(name):
            return [name]
        case .multiple:
            return current
        case .newGroup:
            let name = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : [name]
        }
    }
}
