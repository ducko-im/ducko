import DuckoCore
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoUI

struct ContactListFilterTests {
    private static func contact(_ local: String, name: String? = nil, accountID: UUID = UUID(), domain: String = "example.com") -> Contact {
        Contact(
            id: UUID(),
            accountID: accountID,
            jid: BareJID(localPart: local, domainPart: domain)!,
            name: name,
            subscription: .both,
            groups: [],
            isBlocked: false,
            createdAt: Date()
        )
    }

    private static func group(_ contacts: [Contact], id: String = "g", name: String = "Friends") -> ContactGroup {
        ContactGroup(id: id, name: name, contacts: contacts)
    }

    private static func run(
        _ groups: [ContactGroup],
        searchText: String = "",
        hideOffline: Bool = false,
        sortMode: ContactListSortMode = .alphabetical,
        online: Set<String> = [],
        unread: Set<String> = [],
        priority: [String: Int] = [:],
        dates: [String: Date] = [:]
    ) -> [ContactGroup] {
        filter(
            groups, searchText: searchText, hideOffline: hideOffline, sortMode: sortMode,
            online: online, unread: unread, priority: priority, dates: dates
        ).groups
    }

    /// `pins` gives the pin of each contact by local part.
    private static func filter(
        _ groups: [ContactGroup],
        searchText: String = "",
        hideOffline: Bool = false,
        sortMode: ContactListSortMode = .alphabetical,
        online: Set<String> = [],
        unread: Set<String> = [],
        priority: [String: Int] = [:],
        dates: [String: Date] = [:],
        pins: [String: PinSlot] = [:]
    ) -> ContactListFilter.Result {
        ContactListFilter.sortedAndFiltered(
            groups: groups,
            searchText: searchText,
            hideOffline: hideOffline,
            sortMode: sortMode,
            context: ContactListFilter.PresenceContext(
                isOnline: { online.contains($0.jid.localPart ?? "") },
                hasUnread: { unread.contains($0.jid.localPart ?? "") },
                statusPriority: { priority[$0.jid.localPart ?? ""] ?? 4 },
                lastMessageDate: { dates[$0.jid.localPart ?? ""] },
                pin: { pins[$0.jid.localPart ?? ""] }
            )
        )
    }

    private static func pin(_ position: Int, id: UUID = UUID()) -> PinSlot {
        PinSlot(position: position, conversationID: id)
    }

    // MARK: - Search

    @Test func `search filters contacts by display name`() {
        let result = Self.run(
            [Self.group([Self.contact("alice", name: "Alice"), Self.contact("bob", name: "Bob")])],
            searchText: "ali"
        )
        #expect(result.count == 1)
        #expect(result[0].contacts.map(\.jid.localPart) == ["alice"])
    }

    @Test func `search also matches the JID, not just the display name`() {
        let result = Self.run([Self.group([Self.contact("alice", name: "Wonderland")])], searchText: "alice")
        #expect(result[0].contacts.count == 1)
    }

    @Test func `search matching nothing drops the group entirely`() {
        let result = Self.run([Self.group([Self.contact("alice", name: "Alice")])], searchText: "zzz")
        #expect(result.isEmpty)
    }

    // MARK: - Hide offline

    @Test func `hideOffline keeps only online contacts and drops fully-offline groups`() {
        let groups = [
            Self.group([Self.contact("alice"), Self.contact("bob")], id: "g1", name: "G1"),
            Self.group([Self.contact("carol")], id: "g2", name: "G2")
        ]
        let result = Self.run(groups, hideOffline: true, online: ["alice"])
        #expect(result.count == 1)
        #expect(result[0].id == "g1")
        #expect(result[0].contacts.map(\.jid.localPart) == ["alice"])
    }

    @Test func `hideOffline keeps an offline contact with unread messages`() {
        let groups = [
            Self.group([Self.contact("alice"), Self.contact("bob")], id: "g1", name: "G1"),
            Self.group([Self.contact("carol")], id: "g2", name: "G2")
        ]
        let result = Self.run(groups, hideOffline: true, unread: ["bob"])
        #expect(result.count == 1)
        #expect(result[0].id == "g1")
        #expect(result[0].contacts.map(\.jid.localPart) == ["bob"])
    }

    @Test func `hideOffline disabled retains offline contacts`() {
        let result = Self.run([Self.group([Self.contact("alice")])], hideOffline: false, online: [])
        #expect(result[0].contacts.count == 1)
    }

    @Test func `search and hideOffline compose: a matching but offline contact is dropped`() {
        // "alice" matches the search but is offline; only the matching online
        // contact survives both stages.
        let result = Self.run(
            [Self.group([Self.contact("alice", name: "Alice"), Self.contact("alicia", name: "Alicia")])],
            searchText: "ali",
            hideOffline: true,
            online: ["alicia"]
        )
        #expect(result.count == 1)
        #expect(result[0].contacts.map(\.jid.localPart) == ["alicia"])
    }

    // MARK: - Sort

    @Test func `alphabetical sort orders by display name`() {
        let result = Self.run(
            [Self.group([Self.contact("c", name: "Charlie"), Self.contact("a", name: "Alice"), Self.contact("b", name: "Bob")])],
            sortMode: .alphabetical
        )
        #expect(result[0].contacts.map(\.displayName) == ["Alice", "Bob", "Charlie"])
    }

    @Test func `byStatus sort orders by presence priority then name`() {
        let result = Self.run(
            [Self.group([
                Self.contact("z", name: "Zoe"), // priority 4 (offline)
                Self.contact("y", name: "Yan"), // priority 0 (available)
                Self.contact("m", name: "Mara"), // priority 1 (away)
                Self.contact("a", name: "Abe") // priority 1 (away)
            ])],
            sortMode: .byStatus,
            priority: ["y": 0, "m": 1, "a": 1, "z": 4]
        )
        // available first, then the away tier alphabetically, then offline last.
        #expect(result[0].contacts.map(\.displayName) == ["Yan", "Abe", "Mara", "Zoe"])
    }

    @Test func `byStatus sort falls back to alphabetical when all contacts share a priority`() {
        // No priorities supplied → every contact defaults to 4, so the
        // comparator falls fully through to the name tiebreak.
        let result = Self.run(
            [Self.group([Self.contact("c", name: "Charlie"), Self.contact("a", name: "Alice"), Self.contact("b", name: "Bob")])],
            sortMode: .byStatus
        )
        #expect(result[0].contacts.map(\.displayName) == ["Alice", "Bob", "Charlie"])
    }

    @Test func `recentConversation sort puts most recent first then undated alphabetically`() {
        let now = Date()
        let result = Self.run(
            [Self.group([
                Self.contact("a", name: "Alice"), // dated, older
                Self.contact("c", name: "Carol"), // undated
                Self.contact("b", name: "Bob"), // dated, newer
                Self.contact("d", name: "Dave") // undated
            ])],
            sortMode: .recentConversation,
            dates: ["a": now.addingTimeInterval(-3600), "b": now]
        )
        #expect(result[0].contacts.map(\.displayName) == ["Bob", "Alice", "Carol", "Dave"])
    }

    /// `sharesLastMessageDate` gives all three the same last message time, which recent-conversation order ties on.
    @Test(arguments: ContactListSortMode.allCases, [false, true])
    func `same-named contacts keep one order whatever order they arrive in`(sortMode: ContactListSortMode, sharesLastMessageDate: Bool) throws {
        let firstAccount = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        let secondAccount = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
        let contacts = [
            Self.contact("sam", name: "Sam", accountID: secondAccount),
            Self.contact("sam", name: "Sam", accountID: firstAccount, domain: "example.org"),
            Self.contact("sam", name: "Sam", accountID: firstAccount)
        ]

        let orders = [contacts, contacts.reversed()].map { arrival in
            Self.run([Self.group(arrival)], sortMode: sortMode, dates: sharesLastMessageDate ? ["sam": Date(timeIntervalSince1970: 0)] : [:])[0]
                .contacts.map { "\($0.accountID.uuidString) \($0.jid)" }
        }

        #expect(orders[0] == orders[1])
        #expect(orders[0] == [
            "\(firstAccount.uuidString) sam@example.com",
            "\(firstAccount.uuidString) sam@example.org",
            "\(secondAccount.uuidString) sam@example.com"
        ])
    }

    // MARK: - Pinned

    @Test func `a pinned contact leaves its groups and shows once, and a group it empties is dropped`() {
        let alice = Self.contact("alice")
        let groups = [
            Self.group([alice, Self.contact("bob")], id: "g1", name: "G1"),
            Self.group([alice], id: "g2", name: "G2")
        ]

        let result = Self.filter(groups, pins: ["alice": Self.pin(0)])

        #expect(result.pinnedContacts.map(\.contact.id) == [alice.id])
        #expect(result.groups.map(\.id) == ["g1"])
        #expect(result.groups[0].contacts.map(\.jid.localPart) == ["bob"])
    }

    @Test func `an offline pinned contact stays with hideOffline on`() {
        let result = Self.filter([Self.group([Self.contact("alice"), Self.contact("bob")])], hideOffline: true, pins: ["alice": Self.pin(0)])

        #expect(result.pinnedContacts.map(\.contact.jid.localPart) == ["alice"])
        #expect(result.groups.isEmpty)
    }

    @Test func `search removes a pinned contact it does not match`() {
        let result = Self.filter(
            [Self.group([Self.contact("alice", name: "Alice"), Self.contact("bob", name: "Bob")])],
            searchText: "bo",
            pins: ["alice": Self.pin(0), "bob": Self.pin(1)]
        )

        #expect(result.pinnedContacts.map(\.contact.jid.localPart) == ["bob"])
    }

    @Test(arguments: ContactListSortMode.allCases)
    func `pinned contacts keep the pin order whatever the sort mode`(sortMode: ContactListSortMode) {
        let pins = ["zoe": Self.pin(0), "abe": Self.pin(1), "mara": Self.pin(2)]
        let result = Self.filter(
            [Self.group([Self.contact("abe", name: "Abe"), Self.contact("mara", name: "Mara"), Self.contact("zoe", name: "Zoe")])],
            sortMode: sortMode,
            priority: ["abe": 0, "mara": 1, "zoe": 4],
            dates: ["mara": Date()],
            pins: pins
        )

        let ordered = ContactListPinning.ordered(contacts: result.pinnedContacts, rooms: [])
        let names = ordered.map { item -> String in
            if case let .contact(contact, _) = item { return contact.displayName }
            return "room"
        }
        #expect(names == ["Zoe", "Abe", "Mara"])
    }

    @Test func `pinned contacts and rooms merge by position, then by conversation id`() throws {
        let lowID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        let highID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
        let room = try Conversation(
            id: lowID, accountID: UUID(), jid: #require(BareJID.parse("lobby@conference.example.com")), type: .groupchat,
            pinPosition: 1, isMuted: false, unreadCount: 0, createdAt: Date()
        )
        let first = Self.contact("first")
        let tied = Self.contact("tied")

        let ordered = ContactListPinning.ordered(
            contacts: [(tied, PinSlot(position: 1, conversationID: highID)), (first, Self.pin(0))],
            rooms: [room]
        )

        let ids = ordered.map { item -> UUID in
            switch item {
            case let .contact(contact, _): contact.id
            case let .room(room): room.id
            }
        }
        #expect(ids == [first.id, room.id, tied.id])
    }
}
