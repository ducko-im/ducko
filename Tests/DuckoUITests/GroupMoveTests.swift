import DuckoCore
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoUI

struct GroupMoveTests {
    private static func contact(groups: [String]) -> Contact {
        Contact(id: UUID(), accountID: UUID(), jid: BareJID(localPart: "peer", domainPart: "example.com")!, subscription: .both, groups: groups, isBlocked: false, createdAt: Date())
    }

    @Test(arguments: [
        (GroupMoveMode.move(from: "Friends"), RosterGroupChange.edit(add: ["Family"], remove: ["Friends"])),
        (.move(from: nil), .set(["Family"])),
        (.add, .edit(add: ["Family"], remove: []))
    ])
    func `each mode changes the groups its own way`(mode: GroupMoveMode, expected: RosterGroupChange) {
        #expect(mode.change(to: "Family") == expected)
    }

    @Test(arguments: [
        (ContactListSection.group("Work"), ["Friends", "Work"], GroupMoveMode.move(from: "Work")),
        (.pinned, ["Friends", "Work"], .move(from: nil)),
        (.group(ContactGroup.ungroupedName), [], .move(from: nil)),
        (.group("Work"), ["Friends"], .move(from: nil))
    ])
    func `a move leaves the group of the row it began on, when the contact still holds it`(
        section: ContactListSection, groups: [String], expected: GroupMoveMode
    ) {
        #expect(GroupMoveMode(section: section, contact: Self.contact(groups: groups)) == expected)
    }

    @Test
    func `a New Group change is checked against the contact as the menu showed them`() {
        var shown = Self.contact(groups: ["Friends"])
        shown.name = "Peer"
        let ref = NewGroupRef(contact: shown, mode: .move(from: "Friends"))
        var live = shown
        live.id = UUID()
        live.name = "Renamed"
        live.groups = ["Work"]
        live.localAlias = "Buddy"

        let snapshot = ref.snapshot(over: live)

        #expect(snapshot.id == shown.id)
        #expect(snapshot.name == "Peer")
        #expect(snapshot.groups == ["Friends"])
        #expect(snapshot.localAlias == "Buddy")
        #expect(snapshot.jid == live.jid)
    }

    @Test(arguments: [
        // An add, or a move out of a group the contact still holds, means the same after groups changed elsewhere.
        AdoptionCase(mode: .add, shownGroups: ["Friends"], liveGroups: ["Friends", "Work"], adopts: true),
        AdoptionCase(mode: .move(from: "Friends"), shownGroups: ["Friends"], liveGroups: ["Friends", "Work"], adopts: true),
        // A move from no group keeps meaning the same only while the groups are unchanged; the name may change.
        AdoptionCase(mode: .move(from: nil), shownGroups: [], liveGroups: [], adopts: true),
        AdoptionCase(mode: .move(from: nil), shownGroups: [], liveGroups: ["Work"], adopts: false),
        AdoptionCase(mode: .move(from: nil), shownGroups: ["Friends", "Work"], liveGroups: ["Work", "Friends"], adopts: true),
        // A move out of a group the contact left would become an add.
        AdoptionCase(mode: .move(from: "Friends"), shownGroups: ["Friends"], liveGroups: ["Work"], adopts: false),
        // A contact removed and added again is never taken.
        AdoptionCase(mode: .add, shownGroups: ["Friends"], liveGroups: ["Friends"], isReplaced: true, adopts: false)
    ])
    func `after a failed press, New Group takes the current contact only while its change still means the same`(_ testCase: AdoptionCase) {
        let shown = Self.contact(groups: testCase.shownGroups)
        let ref = NewGroupRef(contact: shown, mode: testCase.mode)
        var live = shown
        live.name = "Renamed"
        live.groups = testCase.liveGroups
        if testCase.isReplaced { live.id = UUID() }

        let adopted = ref.adopting(live)

        #expect((adopted != nil) == testCase.adopts)
        if let adopted {
            #expect(adopted.groups == testCase.liveGroups)
            #expect(adopted.name == "Renamed")
            #expect(adopted.contactID == shown.id)
            #expect(adopted.mode == testCase.mode)
        }
    }
}

extension GroupMoveTests {
    @Test
    func `after a failed press, New Group keeps its value when the contact is gone or its change no longer applies`() {
        let shown = Self.contact(groups: ["Friends"])
        let ref = NewGroupRef(contact: shown, mode: .move(from: "Friends"))
        var left = shown
        left.groups = ["Work"]
        var gained = shown
        gained.groups = ["Friends", "Work"]

        #expect(ref.afterFailure(live: nil) == ref)
        #expect(ref.afterFailure(live: left) == ref)
        #expect(ref.afterFailure(live: gained).groups == ["Friends", "Work"])
    }
}

struct AdoptionCase {
    let mode: GroupMoveMode
    let shownGroups: [String]
    let liveGroups: [String]
    var isReplaced = false
    let adopts: Bool
}
