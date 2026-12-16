import DuckoCore
import Foundation

/// Presentation value for the New Group window, which moves or adds a contact to a group it names. Carries the contact
/// as the menu showed it, so the change is refused when the contact changed since.
public struct NewGroupRef: Codable, Hashable {
    public var accountID: UUID
    public var jid: String
    public var mode: GroupMoveMode
    public var contactID: UUID
    public var name: String?
    public var groups: [String]

    public init(accountID: UUID, jid: String, mode: GroupMoveMode, contactID: UUID, name: String?, groups: [String]) {
        self.accountID = accountID
        self.jid = jid
        self.mode = mode
        self.contactID = contactID
        self.name = name
        self.groups = groups
    }
}

extension NewGroupRef {
    init(contact: Contact, mode: GroupMoveMode) {
        self.init(
            accountID: contact.accountID, jid: contact.jid.description, mode: mode, contactID: contact.id, name: contact.name,
            groups: contact.groups
        )
    }
}

extension NewGroupRef {
    /// The contact as this value shows them, on top of `live`, the roster's copy at the same address. `RosterService`
    /// refuses a change made for it when the contact changed since.
    func snapshot(over live: Contact) -> Contact {
        var snapshot = live
        snapshot.id = contactID
        snapshot.name = name
        snapshot.groups = groups
        return snapshot
    }

    /// This value for `live`, the roster's copy after a refused or failed press, when the change still means the same
    /// for them. That holds for the same contact with an add, a move out of a group they still hold, or a move from no
    /// group while their groups are unchanged. Otherwise nil, so the window keeps this value and `RosterService` keeps
    /// checking later presses against it. A move from no group would replace groups this window never showed, and a
    /// move out of a group they left would become an add.
    func adopting(_ live: Contact) -> NewGroupRef? {
        guard live.id == contactID else { return nil }
        switch mode {
        case .add:
            break
        case let .move(from: source?):
            guard live.groups.contains(source) else { return nil }
        case .move(from: nil):
            guard Set(live.groups) == Set(groups) else { return nil }
        }
        return NewGroupRef(contact: live, mode: mode)
    }

    /// The value a New Group window checks its next press against after a refused or failed one, given `live`, the
    /// roster's copy then: the adopted one, or this one when the contact is gone or its change no longer means the same.
    func afterFailure(live: Contact?) -> NewGroupRef {
        live.flatMap(adopting) ?? self
    }
}
