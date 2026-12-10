import DuckoCore
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoUI

struct PinnedOrderTests {
    private static let a = UUID()
    private static let b = UUID()
    private static let c = UUID()

    @Test(arguments: [
        (a, 0, [a, b, c]), (a, 1, [a, b, c]), (a, 2, [b, a, c]), (a, 3, [b, c, a]),
        (c, 0, [c, a, b]), (c, 1, [a, c, b]), (c, 2, [a, b, c]), (c, 3, [a, b, c]),
        (b, 0, [b, a, c]), (b, 3, [a, c, b])
    ])
    func `a drag lands the row in the gap it was dropped into`(dragged: UUID, slot: Int, expected: [UUID]) {
        #expect(PinnedOrder.moving(dragged, to: slot, in: [Self.a, Self.b, Self.c]) == expected)
    }

    private static func pinnedRows(_ ids: [UUID]) -> [ContactListRow] {
        let header = ContactListRow.header(ContactListSectionHeader(section: .pinned, title: "Pinned", online: 0, total: 0, showCount: false, isExpanded: true))
        let contacts = ids.map { id in
            ContactListRow.contact(
                section: .pinned,
                contact: Contact(id: UUID(), accountID: UUID(), jid: BareJID(localPart: "peer", domainPart: "example.com")!, subscription: .both, groups: [], isBlocked: false, createdAt: Date()),
                conversationID: id
            )
        }
        let groupHeader = ContactListRow.header(ContactListSectionHeader(section: .group("Friends"), title: "Friends", online: 0, total: 0, showCount: true, isExpanded: true))
        return [header] + contacts + [groupHeader]
    }

    @Test func `each pinned row knows its neighbors`() throws {
        let rows = Self.pinnedRows([Self.a, Self.b, Self.c])

        let first = try #require(PinnedMove.make(rows: rows, index: 1))
        let middle = try #require(PinnedMove.make(rows: rows, index: 2))
        let last = try #require(PinnedMove.make(rows: rows, index: 3))

        #expect(first.movedUp == nil && first.movedDown == [Self.b, Self.a, Self.c])
        #expect(middle.movedUp == [Self.b, Self.a, Self.c])
        #expect(middle.movedDown == [Self.a, Self.c, Self.b])
        #expect(last.movedUp == [Self.a, Self.c, Self.b] && last.movedDown == nil)
    }

    @Test func `a sole pin can move nowhere, and a header has no move`() throws {
        let rows = Self.pinnedRows([Self.a])

        let sole = try #require(PinnedMove.make(rows: rows, index: 1))
        #expect(sole.movedUp == nil && sole.movedDown == nil)
        #expect(PinnedMove.make(rows: rows, index: 0) == nil)
        #expect(PinnedMove.make(rows: rows, index: 2) == nil)
    }

    /// Rows: the Pinned header, a, b, c, then a group's header.
    @Test(arguments: [(0, nil), (1, 0), (2, 1), (3, 2), (4, 3), (5, nil)] as [(Int, Int?)])
    func `a drop lands in a Pinned slot only from above the first pin to below the last`(row: Int, slot: Int?) {
        #expect(PinnedOrder.slot(forDropRow: row, in: Self.pinnedRows([Self.a, Self.b, Self.c])) == slot)
    }

    @Test func `with the Pinned section collapsed, no drop lands in it`() {
        let header = ContactListRow.header(ContactListSectionHeader(section: .pinned, title: "Pinned", online: 0, total: 0, showCount: false, isExpanded: false))

        #expect(PinnedOrder.slot(forDropRow: 0, in: [header]) == nil)
        #expect(PinnedOrder.slot(forDropRow: 1, in: [header]) == nil)
    }
}
