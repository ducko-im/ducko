import DuckoCore
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoUI

struct ContactGroupDropTests {
    private static func contact(groups: [String]) -> Contact {
        Contact(id: UUID(), accountID: UUID(), jid: BareJID(localPart: "peer", domainPart: "example.com")!, subscription: .both, groups: groups, isBlocked: false, createdAt: Date())
    }

    private static func header(_ section: ContactListSection, title: String) -> ContactListRow {
        .header(ContactListSectionHeader(section: section, title: title, online: 0, total: 0, showCount: true, isExpanded: true))
    }

    /// Rows: the Pinned header, Friends' header and a contact row, the Ungrouped header, then the Rooms header.
    private static let rows: [ContactListRow] = [
        header(.pinned, title: "Pinned"),
        header(.group("Friends"), title: "Friends"),
        .contact(section: .group("Friends"), contact: contact(groups: ["Friends"]), conversationID: nil),
        header(.group(ContactGroup.ungroupedName), title: ContactGroup.ungroupedName),
        header(.rooms, title: "Rooms")
    ]

    @Test(arguments: [
        (0, nil), (1, ContactGroupDrop.Target.group("Friends")), (2, .group("Friends")), (3, .ungrouped), (4, nil), (5, nil)
    ] as [(Int, ContactGroupDrop.Target?)])
    func `a group's header and its rows are its drop target`(row: Int, expected: ContactGroupDrop.Target?) {
        #expect(ContactGroupDrop.target(at: row, in: Self.rows) == expected)
    }

    @Test(arguments: [(1, 1 ... 2), (2, 1 ... 2), (3, 3 ... 3), (0, 0 ... 0)] as [(Int, ClosedRange<Int>)])
    func `the outlined rows are the section's header and the rows under it`(row: Int, expected: ClosedRange<Int>) {
        #expect(ContactGroupDrop.sectionRows(at: row, in: Self.rows) == expected)
    }

    @Test(arguments: [(2, 1 ... 2), (1, 1 ... 2), (0, 0 ... 0)] as [(Int, ClosedRange<Int>)])
    func `a section that ends the list ends at its last row`(row: Int, expected: ClosedRange<Int>) {
        #expect(ContactGroupDrop.sectionRows(at: row, in: Array(Self.rows.prefix(3))) == expected)
    }

    @Test(arguments: [(1 ... 2, 2 ... 2), (1 ... 4, 2 ... 4), (3 ... 3, nil)] as [(ClosedRange<Int>, ClosedRange<Int>?)])
    func `the outline surrounds the rows under the header, and nothing for a section showing none`(
        section: ClosedRange<Int>, expected: ClosedRange<Int>?
    ) {
        #expect(ContactGroupDrop.contactRows(inSection: section) == expected)
    }

    @Test(arguments: [
        // A move out of one of several groups keeps the others.
        GroupDropCase(groups: ["Friends", "Work"], sourceGroup: "Work", target: .group("Family"), isCopy: false, expected: .edit(add: ["Family"], remove: ["Work"])),
        // Option adds the group, keeping every other one.
        GroupDropCase(groups: ["Friends", "Work"], sourceGroup: "Friends", target: .group("Family"), isCopy: true, expected: .edit(add: ["Family"], remove: [])),
        // From the Ungrouped section, a contact without groups moves into the group alone.
        GroupDropCase(groups: [], sourceGroup: ContactGroup.ungroupedName, target: .group("Family"), isCopy: false, expected: .set(["Family"])),
        GroupDropCase(groups: ["Friends", "Work"], sourceGroup: "Friends", target: .ungrouped, isCopy: false, expected: .clear),
        // Refused: Option onto Ungrouped, a group the contact has, and the row's own section.
        GroupDropCase(groups: ["Friends"], sourceGroup: "Friends", target: .ungrouped, isCopy: true, expected: nil),
        GroupDropCase(groups: ["Friends", "Work"], sourceGroup: "Friends", target: .group("Work"), isCopy: false, expected: nil),
        GroupDropCase(groups: ["Friends", "Work"], sourceGroup: "Friends", target: .group("Work"), isCopy: true, expected: nil),
        GroupDropCase(groups: ["Friends"], sourceGroup: "Friends", target: .group("Friends"), isCopy: false, expected: nil),
        GroupDropCase(groups: [], sourceGroup: ContactGroup.ungroupedName, target: .ungrouped, isCopy: false, expected: nil),
        // A real group named Ungrouped shares the section: from it onto its own header is refused, from Friends it
        // clears every group.
        GroupDropCase(groups: [ContactGroup.ungroupedName, "Friends"], sourceGroup: ContactGroup.ungroupedName, target: .ungrouped, isCopy: false, expected: nil),
        GroupDropCase(groups: [ContactGroup.ungroupedName, "Friends"], sourceGroup: "Friends", target: .ungrouped, isCopy: false, expected: .clear)
    ])
    func `a drop moves, adds or clears, or is refused`(_ testCase: GroupDropCase) {
        let contact = Self.contact(groups: testCase.groups)
        #expect(ContactGroupDrop.change(contact: contact, sourceGroup: testCase.sourceGroup, target: testCase.target, isCopy: testCase.isCopy) == testCase.expected)
    }
}

struct GroupDropCase {
    let groups: [String]
    let sourceGroup: String
    let target: ContactGroupDrop.Target
    let isCopy: Bool
    let expected: RosterGroupChange?
}
