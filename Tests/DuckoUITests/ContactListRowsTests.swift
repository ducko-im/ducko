import DuckoCore
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoUI

/// The contact list's rows as `ContactListRows.build` assembles them from the roster and the open conversations.
struct ContactListRowsTests {
    private static let accountID = UUID()

    private static func contact(_ local: String) -> Contact {
        Contact(
            id: UUID(), accountID: accountID, jid: BareJID(localPart: local, domainPart: "example.com")!,
            subscription: .both, groups: ["Friends"], isBlocked: false, createdAt: Date()
        )
    }

    private static func chat(with contact: Contact, unreadCount: Int = 0, isMuted: Bool = false, pinPosition: Int? = nil) -> Conversation {
        Conversation(
            id: UUID(), accountID: accountID, jid: contact.jid, type: .chat,
            pinPosition: pinPosition, isMuted: isMuted, unreadCount: unreadCount, createdAt: Date()
        )
    }

    private static func room(_ local: String, pinPosition: Int?, isListed: Bool) -> Conversation {
        Conversation(
            id: UUID(), accountID: accountID, jid: BareJID(localPart: local, domainPart: "conference.example.com")!, type: .groupchat,
            pinPosition: pinPosition, isMuted: false, unreadCount: 0, isListed: isListed, createdAt: Date()
        )
    }

    private static func rows(
        conversations: [Conversation], contacts: [Contact], searchText: String = "", hideOffline: Bool = false,
        isOnline: @escaping (Contact) -> Bool = { _ in false }
    ) -> [ContactListRow] {
        ContactListRows.build(
            ContactListRows.Inputs(
                conversations: conversations,
                groups: ContactGroup.grouping(contacts),
                searchText: searchText,
                hideOffline: hideOffline,
                sortMode: .alphabetical,
                isOnline: isOnline,
                statusPriority: { _ in 4 }
            ),
            isExpanded: { _ in true }
        )
    }

    @Test func `a group's count leaves out its contacts pinned into the Pinned section, whatever the search`() {
        let alice = Self.contact("alice")
        let bob = Self.contact("bob")
        let carol = Self.contact("carol")
        let conversations = [Self.chat(with: alice, pinPosition: 0)]

        let online: Set = [alice.jid, bob.jid]

        for searchText in ["", "bob"] {
            let rows = Self.rows(conversations: conversations, contacts: [alice, bob, carol], searchText: searchText) { online.contains($0.jid) }

            let friends = rows.compactMap { row -> ContactListSectionHeader? in
                if case let .header(header) = row, header.section == .group("Friends") { return header }
                return nil
            }
            #expect(friends.map(\.total) == [2])
            #expect(friends.map(\.online) == [1])
        }
    }

    @Test func `only a listed pinned room shows in the Pinned section, whatever the search`() {
        let listed = Self.room("listed", pinPosition: 0, isListed: true)
        let unlisted = Self.room("unlisted", pinPosition: 1, isListed: false)
        let index = ContactListConversationIndex([listed, unlisted])
        #expect(index.pinnedRooms.map(\.id) == [listed.id])

        let rows = Self.rows(conversations: [listed, unlisted], contacts: [Self.contact("alice")], searchText: "nothing-matches")

        #expect(rows.compactMap(\.pinnedConversationID) == [listed.id])
    }

    @Test(arguments: [false, true])
    func `with hideOffline, only an unmuted chat's unread messages keep an offline contact`(isMuted: Bool) {
        let alice = Self.contact("alice")
        let conversations = [Self.chat(with: alice, unreadCount: 2, isMuted: isMuted)]
        #expect(ContactListConversationIndex(conversations).unreadChats.isEmpty == isMuted)

        let rows = Self.rows(conversations: conversations, contacts: [alice], hideOffline: true)

        let showsAlice = rows.contains { $0.selectionKey == ConversationKey(accountID: alice.accountID, jid: alice.jid.description) }
        #expect(showsAlice == !isMuted)
    }

    @Test func `a pinned contact shows in the Pinned section with its chat, and leaves its group`() {
        let alice = Self.contact("alice")
        let bob = Self.contact("bob")
        let aliceChat = Self.chat(with: alice, pinPosition: 0)

        let rows = Self.rows(conversations: [aliceChat], contacts: [alice, bob])

        #expect(rows.compactMap(\.pinnedConversationID) == [aliceChat.id])
        let groupContacts = rows.compactMap { row -> String? in
            if case let .contact(.group, contact, _) = row { return contact.jid.localPart }
            return nil
        }
        #expect(groupContacts == ["bob"])
    }
}
