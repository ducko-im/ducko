import Foundation

/// A change to a contact's roster groups. Group names are compared verbatim.
public enum RosterGroupChange: Equatable, Sendable {
    /// Makes the given names the contact's only groups.
    case set([String])
    /// Takes the contact out of every group.
    case clear
    /// Takes the contact out of the groups in `remove` and puts them in those in `add`, keeping their other groups.
    case edit(add: [String], remove: [String])

    /// The groups a contact in `current` ends up in, without duplicates. Kept groups stay first, in their order.
    public func applied(to current: [String]) -> [String] {
        switch self {
        case let .set(names):
            Self.deduplicated(names)
        case .clear:
            []
        case let .edit(add, remove):
            Self.deduplicated(current.filter { !remove.contains($0) } + add)
        }
    }

    private static func deduplicated(_ names: [String]) -> [String] {
        var seen: Set<String> = []
        return names.filter { seen.insert($0).inserted }
    }
}
