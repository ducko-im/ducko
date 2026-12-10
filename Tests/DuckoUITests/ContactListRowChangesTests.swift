import DuckoCore
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoUI

struct ContactListRowChangesTests {
    private static let accountID = UUID()

    private static func contact(_ local: String) -> Contact {
        Contact(
            id: UUID(), accountID: accountID, jid: BareJID(localPart: local, domainPart: "example.com")!,
            subscription: .both, groups: [], isBlocked: false, createdAt: Date()
        )
    }

    private static let bob = contact("bob")
    private static let carol = contact("carol")
    private static let dave = contact("dave")

    private static func header(_ section: ContactListSection) -> ContactListRow {
        .header(ContactListSectionHeader(section: section, title: "x", online: 0, total: 0, showCount: false, isExpanded: true))
    }

    private static func row(_ contact: Contact, in section: ContactListSection) -> ContactListRow {
        .contact(section: section, contact: contact, conversationID: section == .pinned ? UUID() : nil)
    }

    /// The ids `changes` leaves when the table applies them to `old` one after another, as `NSTableView` does.
    private static func applying(_ changes: ContactListRowChanges, from old: [ContactListRow], to new: [ContactListRow]) -> [String] {
        var ids: [String?] = old.map(\.id)
        for index in changes.removals.reversed() {
            ids.remove(at: index)
        }
        for move in changes.moves {
            ids.insert(ids.remove(at: move.from), at: move.to)
        }
        for index in changes.insertions {
            ids.insert(nil, at: index)
        }
        // A moved row keeps its old id in the table until re-hosted, so compare by position against the new rows.
        return ids.enumerated().map { index, id in
            changes.changedSections.contains(index) || id == nil ? new[index].id : id ?? ""
        }
    }

    @Test func `pinning a contact moves its row into the new Pinned section`() {
        let group = ContactListSection.group("Friends")
        let old = [Self.header(group), Self.row(Self.bob, in: group), Self.row(Self.carol, in: group)]
        let new = [Self.header(.pinned), Self.row(Self.bob, in: .pinned), Self.header(group), Self.row(Self.carol, in: group)]

        let changes = ContactListRowChanges(old: old, new: new)

        #expect(changes.removals.isEmpty)
        #expect(changes.insertions == [0])
        #expect(changes.changedSections == [1])
        #expect(changes.moves == [.init(from: 1, to: 0)])
        #expect(Self.applying(changes, from: old, to: new) == new.map(\.id))
    }

    @Test func `unpinning the last pin moves the row back and removes the Pinned header`() {
        let group = ContactListSection.group("Friends")
        let old = [Self.header(.pinned), Self.row(Self.bob, in: .pinned), Self.header(group), Self.row(Self.carol, in: group)]
        let new = [Self.header(group), Self.row(Self.bob, in: group), Self.row(Self.carol, in: group)]

        let changes = ContactListRowChanges(old: old, new: new)

        #expect(changes.removals == [0])
        #expect(changes.insertions.isEmpty)
        #expect(changes.changedSections == [1])
        #expect(Self.applying(changes, from: old, to: new) == new.map(\.id))
    }

    @Test func `reordering pins moves rows without removing any`() {
        let old = [Self.header(.pinned), Self.row(Self.bob, in: .pinned), Self.row(Self.carol, in: .pinned), Self.row(Self.dave, in: .pinned)]
        let new = [old[0], old[3], old[1], old[2]]

        let changes = ContactListRowChanges(old: old, new: new)

        #expect(changes.removals.isEmpty)
        #expect(changes.insertions.isEmpty)
        #expect(changes.changedSections.isEmpty)
        #expect(changes.moves.count == 1)
        #expect(Self.applying(changes, from: old, to: new) == new.map(\.id))
    }

    @Test func `pinning a contact shown in two groups moves one of its rows and removes the other`() {
        let friends = ContactListSection.group("Friends")
        let work = ContactListSection.group("Work")
        let old = [Self.header(friends), Self.row(Self.bob, in: friends), Self.header(work), Self.row(Self.bob, in: work)]
        let new = [Self.header(.pinned), Self.row(Self.bob, in: .pinned), Self.header(friends), Self.header(work)]

        let changes = ContactListRowChanges(old: old, new: new)

        #expect(changes.changedSections == [1])
        #expect(changes.removals == [3])
        #expect(changes.insertions == [0])
        #expect(Self.applying(changes, from: old, to: new) == new.map(\.id))
    }

    @Test func `unpinning a contact shown in two groups moves its row into one and inserts the other`() {
        let friends = ContactListSection.group("Friends")
        let work = ContactListSection.group("Work")
        let old = [Self.header(.pinned), Self.row(Self.bob, in: .pinned), Self.header(friends), Self.header(work)]
        let new = [Self.header(friends), Self.row(Self.bob, in: friends), Self.header(work), Self.row(Self.bob, in: work)]

        let changes = ContactListRowChanges(old: old, new: new)

        #expect(changes.changedSections == [1])
        #expect(changes.removals == [0])
        #expect(changes.insertions == [3])
        #expect(Self.applying(changes, from: old, to: new) == new.map(\.id))
    }

    /// A roster item can name the same group twice, which shows the contact twice there under one id.
    @Test func `rows repeating an id pair off one to one, so the table keeps the new row count`() {
        let friends = ContactListSection.group("Friends")
        let old = [Self.header(friends), Self.row(Self.bob, in: friends), Self.row(Self.bob, in: friends)]
        let new = old + [Self.row(Self.carol, in: friends)]

        let changes = ContactListRowChanges(old: old, new: new)

        #expect(changes.removals.isEmpty)
        #expect(changes.moves.isEmpty)
        #expect(changes.insertions == [3])
        #expect(Self.applying(changes, from: old, to: new) == new.map(\.id))
    }

    @Test func `collapsing a group removes its rows and keeps the others in place`() {
        let group = ContactListSection.group("Friends")
        let old = [Self.header(group), Self.row(Self.bob, in: group), Self.row(Self.carol, in: group), Self.header(.rooms)]
        let new = [Self.header(group), Self.header(.rooms)]

        let changes = ContactListRowChanges(old: old, new: new)

        #expect(changes.removals == [1, 2])
        #expect(changes.moves.isEmpty)
        #expect(changes.insertions.isEmpty)
    }
}
