import DuckoCore
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoUI

struct ContactListRowTests {
    private func contact(_ local: String, name: String? = nil, accountID: UUID = UUID()) -> Contact {
        Contact(
            id: UUID(),
            accountID: accountID,
            jid: BareJID(localPart: local, domainPart: "example.com")!,
            name: name,
            subscription: .both,
            groups: [],
            isBlocked: false,
            createdAt: Date()
        )
    }

    private func contact(jid: BareJID, accountID: UUID = UUID()) -> Contact {
        Contact(
            id: UUID(),
            accountID: accountID,
            jid: jid,
            name: nil,
            subscription: .both,
            groups: [],
            isBlocked: false,
            createdAt: Date()
        )
    }

    private func group(_ contacts: [Contact], name: String = "Friends") -> ContactGroup {
        ContactGroup(id: name, name: name, contacts: contacts)
    }

    private func room(_ local: String, name: String? = nil, accountID: UUID? = UUID()) -> Conversation {
        Conversation(
            id: UUID(),
            accountID: accountID,
            jid: BareJID(localPart: local, domainPart: "conference.example.com")!,
            type: .groupchat,
            displayName: name,
            isMuted: false,
            unreadCount: 0,
            createdAt: Date()
        )
    }

    private func build(
        pinned: [ContactListPinnedItem] = [],
        groups: [ContactGroup],
        rooms: [Conversation] = [],
        expanded: Set<ContactListSection> = [],
        counts: @escaping (ContactGroup) -> (online: Int, total: Int) = { ($0.contacts.count, $0.contacts.count) }
    ) -> [ContactListRow] {
        ContactListRowBuilder.rows(
            pinned: pinned,
            groups: groups,
            rooms: rooms,
            isExpanded: { expanded.contains($0) },
            counts: counts
        )
    }

    private func isRoomsHeader(_ row: ContactListRow) -> Bool {
        if case let .header(header) = row { return header.section == .rooms }
        return false
    }

    private func isRoom(_ row: ContactListRow) -> Bool {
        if case .room = row { return true }
        return false
    }

    private func headerSections(_ rows: [ContactListRow]) -> [ContactListSection] {
        rows.compactMap { row in
            if case let .header(header) = row { return header.section }
            return nil
        }
    }

    private func header(_ section: ContactListSection, title: String = "x") -> ContactListRow {
        .header(ContactListSectionHeader(section: section, title: title, online: 0, total: 0, showCount: true, isExpanded: true))
    }

    // MARK: - ContactListRowBuilder.rows ordering

    @Test func `expanded group emits its header then its contacts`() {
        let rows = build(groups: [group([contact("alice"), contact("bob")])], expanded: [.group("Friends")])
        #expect(rows.count == 3)
        guard case let .header(header) = rows[0] else { Issue.record("row 0 is not a header"); return }
        #expect(header.section == .group("Friends"))
        #expect(header.showCount == true)
        guard case .contact = rows[1], case .contact = rows[2] else {
            Issue.record("rows 1-2 are not contacts"); return
        }
    }

    @Test func `collapsed group emits only its header`() {
        let rows = build(groups: [group([contact("alice"), contact("bob")])], expanded: [])
        #expect(rows.count == 1)
        #expect(isRoomsHeader(rows[0]) == false)
        guard case let .header(header) = rows[0] else { Issue.record("not a header"); return }
        #expect(header.section == .group("Friends"))
    }

    @Test func `rooms section appears only when rooms exist`() {
        let g = group([contact("alice")])
        #expect(!build(groups: [g], rooms: [], expanded: [.group("Friends")]).contains(where: isRoomsHeader))

        let withRooms = build(groups: [g], rooms: [room("lobby")], expanded: [.group("Friends"), .rooms])
        guard let header = withRooms.first(where: isRoomsHeader),
              case let .header(roomsHeader) = header else { Issue.record("rooms header missing"); return }
        #expect(roomsHeader.title == "Rooms")
        #expect(roomsHeader.showCount == false)
    }

    @Test func `rooms header respects its own expand state independently`() {
        let g = group([contact("alice")])
        let collapsed = build(groups: [g], rooms: [room("lobby")], expanded: [.group("Friends")])
        #expect(collapsed.contains(where: isRoomsHeader))
        #expect(!collapsed.contains(where: isRoom))

        let expanded = build(groups: [g], rooms: [room("lobby")], expanded: [.group("Friends"), .rooms])
        #expect(expanded.contains(where: isRoom))
    }

    @Test func `group header carries the provided online and total counts`() {
        let rows = build(groups: [group([contact("a"), contact("b"), contact("c")])], counts: { _ in (2, 3) })
        guard case let .header(header) = rows[0] else { Issue.record("not a header"); return }
        #expect(header.online == 2)
        #expect(header.total == 3)
    }

    @Test func `headers appear in group order with the rooms section last`() {
        let groupA = group([contact("alice")], name: "A")
        let groupB = group([contact("bob")], name: "B")
        let rows = build(groups: [groupA, groupB], rooms: [room("lobby")], expanded: [.group("A"), .group("B"), .rooms])
        #expect(headerSections(rows) == [.group("A"), .group("B"), .rooms])
    }

    // MARK: - Pinned section

    @Test func `pinned contacts and rooms come first under their header in the given order`() {
        let pinnedContact = contact("alice")
        let pinnedRoom = room("lobby")
        let contactChatID = UUID()
        let rows = build(
            pinned: [.room(pinnedRoom), .contact(pinnedContact, conversationID: contactChatID)],
            groups: [group([contact("bob")])],
            expanded: [.pinned, .group("Friends")]
        )

        #expect(headerSections(rows) == [.pinned, .group("Friends")])
        guard case let .header(pinnedHeader) = rows[0] else { Issue.record("row 0 is not a header"); return }
        #expect(pinnedHeader.title == "Pinned")
        #expect(pinnedHeader.showCount == false)
        #expect(rows[1].pinnedConversationID == pinnedRoom.id)
        #expect(rows[2].pinnedConversationID == contactChatID)
        #expect(rows[2].selectionKey == ConversationKey(accountID: pinnedContact.accountID, jid: pinnedContact.jid.description))
    }

    @Test func `nothing pinned shows no Pinned header, and a collapsed Pinned section shows only its header`() {
        let g = group([contact("bob")])
        #expect(!headerSections(build(groups: [g], expanded: [.pinned, .group("Friends")])).contains(.pinned))

        let collapsed = build(pinned: [.room(room("lobby"))], groups: [g], expanded: [.group("Friends")])
        #expect(headerSections(collapsed) == [.pinned, .group("Friends")])
        #expect(collapsed.compactMap(\.pinnedConversationID).isEmpty)
    }

    @Test func `a room's id differs between Pinned and Rooms while its selection key does not`() {
        let lobby = room("lobby")
        let pinned = ContactListRow.room(section: .pinned, room: lobby)
        let listed = ContactListRow.room(section: .rooms, room: lobby)
        #expect(pinned.id != listed.id)
        #expect(pinned.selectionKey == listed.selectionKey)
    }

    @Test func `only rows in the Pinned section carry a pinned conversation`() {
        let lobby = room("lobby")
        let chatID = UUID()
        let bob = contact("bob")
        #expect(ContactListRow.room(section: .pinned, room: lobby).pinnedConversationID == lobby.id)
        #expect(ContactListRow.contact(section: .pinned, contact: bob, conversationID: chatID).pinnedConversationID == chatID)
        let others: [ContactListRow] = [
            header(.pinned),
            header(.group("Friends")),
            header(.rooms),
            .contact(section: .group("Friends"), contact: bob, conversationID: nil),
            .room(section: .rooms, room: lobby)
        ]
        #expect(others.allSatisfy { $0.pinnedConversationID == nil })
    }

    @Test(arguments: ["__pinned__", "__rooms__", "p", "r"])
    func `a roster group named like an added section has its own header id`(groupName: String) {
        let ids = Set([header(.group(groupName)), header(.pinned), header(.rooms)].map(\.id))
        #expect(ids.count == 3)
    }

    @MainActor
    @Test(arguments: ["__pinned__", "__rooms__"])
    func `a roster group named like an added section keeps its own expand state`(groupName: String) {
        let preferences = ContactListPreferences()
        let stored = (preferences.collapsedGroups, preferences.isPinnedCollapsed, preferences.isRoomsCollapsed)
        defer {
            preferences.collapsedGroups = stored.0
            preferences.isPinnedCollapsed = stored.1
            preferences.isRoomsCollapsed = stored.2
        }
        preferences.collapsedGroups = []
        preferences.isPinnedCollapsed = false
        preferences.isRoomsCollapsed = false

        preferences.toggleExpanded(.group(groupName))

        #expect(!preferences.isExpanded(.group(groupName)))
        #expect(preferences.isExpanded(.pinned))
        #expect(preferences.isExpanded(.rooms))
    }

    // MARK: - ContactListRow.id

    @Test func `header id is tagged and includes its group name`() {
        #expect(header(.group("Friends"), title: "Friends").id.contains("Friends"))
    }

    @Test func `a header id never collides with a contact or room id across kinds`() {
        let accountID = UUID()
        let contactRow = ContactListRow.contact(section: .group("Friends"), contact: contact("bob", accountID: accountID), conversationID: nil)
        let roomRow = ContactListRow.room(section: .rooms, room: room("lobby", accountID: accountID))
        // A hostile group named exactly like another row's encoded id must still
        // produce a distinct header id (the kind tag + re-length-prefixing).
        #expect(header(.group(contactRow.id)).id != contactRow.id)
        #expect(header(.group(roomRow.id)).id != roomRow.id)
    }

    @Test func `contact id includes its section, JID, and account`() {
        let accountID = UUID()
        let row = ContactListRow.contact(section: .group("Friends"), contact: contact("bob", accountID: accountID), conversationID: nil)
        #expect(row.id.contains("Friends"))
        #expect(row.id.contains("bob@example.com"))
        #expect(row.id.contains(accountID.uuidString))
    }

    @Test func `a same-JID contact in two sections has distinct ids`() {
        let contact = contact("bob", accountID: UUID())
        let inFriends = ContactListRow.contact(section: .group("Friends"), contact: contact, conversationID: nil)
        let inWork = ContactListRow.contact(section: .group("Work"), contact: contact, conversationID: nil)
        let inPinned = ContactListRow.contact(section: .pinned, contact: contact, conversationID: UUID())
        #expect(Set([inFriends.id, inWork.id, inPinned.id]).count == 3)
    }

    @Test func `hostile group and JID delimiters cannot forge an id collision`() throws {
        // A naive "section|jid|account" join would collide these two distinct
        // rows: "A|b" + "c@x" vs "A" + "b|c@x". `|` is valid in a JID localpart.
        let accountID = UUID()
        let jidA = try #require(BareJID(localPart: "c", domainPart: "x.example.com"))
        let jidB = try #require(BareJID(localPart: "b|c", domainPart: "x.example.com"))
        let rowA = ContactListRow.contact(section: .group("A|b"), contact: contact(jid: jidA, accountID: accountID), conversationID: nil)
        let rowB = ContactListRow.contact(section: .group("A"), contact: contact(jid: jidB, accountID: accountID), conversationID: nil)
        #expect(rowA.id != rowB.id)
    }

    @Test func `room id distinguishes a nil account`() {
        let row = ContactListRow.room(section: .rooms, room: room("lobby", accountID: nil))
        #expect(row.id.contains("lobby@conference.example.com"))
        #expect(row.id != ContactListRow.room(section: .rooms, room: room("lobby", accountID: UUID())).id)
    }

    // MARK: - selectionKey / isSelectable

    @Test func `header is not selectable and has no selection key`() {
        let row = header(.group("g"))
        #expect(row.selectionKey == nil)
        #expect(row.isSelectable == false)
    }

    @Test func `contact selection key matches its account and JID`() {
        let accountID = UUID()
        let row = ContactListRow.contact(section: .group("Friends"), contact: contact("bob", accountID: accountID), conversationID: nil)
        #expect(row.selectionKey == ConversationKey(accountID: accountID, jid: "bob@example.com"))
        #expect(row.isSelectable == true)
    }

    // MARK: - typeSelectString

    @Test func `type-select string is the contact display name`() {
        #expect(ContactListRow.contact(section: .group("Friends"), contact: contact("bob", name: "Bobby"), conversationID: nil).typeSelectString == "Bobby")
    }

    @Test func `type-select string is the room display title with a local-part fallback`() {
        #expect(ContactListRow.room(section: .rooms, room: room("lobby", name: "The Lobby")).typeSelectString == "The Lobby")
        #expect(ContactListRow.room(section: .rooms, room: room("lobby", name: nil)).typeSelectString == "lobby")
    }
}
