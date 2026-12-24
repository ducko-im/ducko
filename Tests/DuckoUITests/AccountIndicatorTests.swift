import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoUI

@MainActor
struct AccountIndicatorTests {
    private struct Setup {
        let accountService: AccountService
        let rosterService: RosterService
        let chatService: ChatService
        let store: MockPersistenceStore
        let accountIDs: [UUID]
    }

    /// Builds an environment with the given accounts and rosters `peer` into each account whose index
    /// is listed in `peerInAccounts`. The accounts whose index is in `disabledAccounts` are disabled.
    private static func makeSetup(
        accounts: [(jid: String, displayName: String?)],
        peer: String,
        peerInAccounts: [Int],
        disabledAccounts: [Int] = []
    ) async throws -> Setup {
        let store = MockPersistenceStore()
        var ids: [UUID] = []
        for (index, (jid, displayName)) in accounts.enumerated() {
            let id = UUID()
            ids.append(id)
            try await store.addAccount(Account(
                id: id, jid: #require(BareJID.parse(jid)), displayName: displayName,
                isEnabled: !disabledAccounts.contains(index), connectOnLaunch: false, createdAt: Date()
            ))
        }
        let peerJID = try #require(BareJID.parse(peer))
        for index in peerInAccounts {
            try await store.upsertContact(Contact(
                id: UUID(), accountID: ids[index], jid: peerJID,
                subscription: .both, groups: [], isBlocked: false, createdAt: Date()
            ))
        }
        let environment = AppEnvironment(store: store, transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
        try await environment.accountService.loadAccounts()
        for index in peerInAccounts {
            try await environment.rosterService.loadContacts(for: ids[index])
        }
        return Setup(
            accountService: environment.accountService, rosterService: environment.rosterService,
            chatService: environment.chatService, store: store, accountIDs: ids
        )
    }

    @Test func `no label when the peer is on a single account`() async throws {
        let setup = try await Self.makeSetup(
            accounts: [(jid: "bob@xmpp.example", displayName: nil)],
            peer: "alice@xmpp.example", peerInAccounts: [0]
        )
        #expect(AccountIndicator.label(
            for: setup.accountIDs[0], bareJID: "alice@xmpp.example",
            accountService: setup.accountService, rosterService: setup.rosterService
        ) == nil)
    }

    @Test func `localpart distinguishes accounts on the same domain`() async throws {
        let setup = try await Self.makeSetup(
            accounts: [(jid: "bob@xmpp.example", displayName: nil), (jid: "carol@xmpp.example", displayName: nil)],
            peer: "alice@xmpp.example", peerInAccounts: [0, 1]
        )
        #expect(AccountIndicator.label(
            for: setup.accountIDs[0], bareJID: "alice@xmpp.example",
            accountService: setup.accountService, rosterService: setup.rosterService
        ) == "bob")
        #expect(AccountIndicator.label(
            for: setup.accountIDs[1], bareJID: "alice@xmpp.example",
            accountService: setup.accountService, rosterService: setup.rosterService
        ) == "carol")
    }

    @Test func `full JID disambiguates when localparts collide across servers`() async throws {
        let setup = try await Self.makeSetup(
            accounts: [(jid: "bob@server-a.example", displayName: nil), (jid: "bob@server-b.example", displayName: nil)],
            peer: "alice@xmpp.example", peerInAccounts: [0, 1]
        )
        #expect(AccountIndicator.label(
            for: setup.accountIDs[0], bareJID: "alice@xmpp.example",
            accountService: setup.accountService, rosterService: setup.rosterService
        ) == "bob@server-a.example")
    }

    @Test(arguments: [("Work", "Work"), ("Work\nHome", "Work Home"), (" \n", "bob")])
    func `a display name wins over the JID-derived fallback unless it is blank`(displayName: String, label: String) async throws {
        let setup = try await Self.makeSetup(
            accounts: [(jid: "bob@xmpp.example", displayName: displayName), (jid: "carol@xmpp.example", displayName: nil)],
            peer: "alice@xmpp.example", peerInAccounts: [0, 1]
        )
        #expect(AccountIndicator.label(
            for: setup.accountIDs[0], bareJID: "alice@xmpp.example",
            accountService: setup.accountService, rosterService: setup.rosterService
        ) == label)
    }

    /// The last account is named after the first one's address, which the first one's label falls back to.
    @Test func `accounts whose names would read the same are labelled by address`() async throws {
        let setup = try await Self.makeSetup(
            accounts: [
                (jid: "bob@a.example", displayName: "Work"), (jid: "carol@b.example", displayName: "Work"),
                (jid: "work@c.example", displayName: "Home"), (jid: "dave@d.example", displayName: "bob@a.example")
            ],
            peer: "alice@xmpp.example", peerInAccounts: [0, 1, 2, 3]
        )
        let labels = setup.accountIDs.map {
            AccountIndicator.label(
                for: $0, bareJID: "alice@xmpp.example", accountService: setup.accountService, rosterService: setup.rosterService
            )
        }
        #expect(labels == ["bob@a.example", "carol@b.example", "Home", "dave@d.example"])
    }

    // MARK: - tabLabel

    private func makeConversation(
        accountID: UUID, jid: String, type: Conversation.ConversationType, isListed: Bool = true, occupantNickname: String? = nil
    ) throws -> Conversation {
        try Conversation(
            id: UUID(), accountID: accountID, jid: #require(BareJID.parse(jid)), type: type,
            isMuted: false, unreadCount: 0, isListed: isListed, occupantNickname: occupantNickname, createdAt: Date()
        )
    }

    @Test func `tabLabel returns the disambiguation label for a direct duplicated peer`() async throws {
        let setup = try await Self.makeSetup(
            accounts: [(jid: "bob@xmpp.example", displayName: nil), (jid: "carol@xmpp.example", displayName: nil)],
            peer: "alice@xmpp.example", peerInAccounts: [0, 1]
        )
        let key = ConversationKey(accountID: setup.accountIDs[0], jid: "alice@xmpp.example")
        let conversation = try makeConversation(accountID: setup.accountIDs[0], jid: "alice@xmpp.example", type: .chat)
        #expect(AccountIndicator.tabLabel(
            for: key, among: [key], conversation: conversation,
            accountService: setup.accountService, rosterService: setup.rosterService
        ) == "bob")
    }

    /// A room is in no roster, so only its open tabs say that it is there under two accounts. An address both accounts
    /// roster does not count for it.
    @Test(arguments: [(Conversation.ConversationType.groupchat, String?.none), (.chat, "nick")], [true, false])
    func `a room or private chat is labelled only while its address is open under another account`(
        kind: (type: Conversation.ConversationType, nickname: String?), isOpenTwice: Bool
    ) async throws {
        let setup = try await Self.makeSetup(
            accounts: [(jid: "bob@xmpp.example", displayName: nil), (jid: "carol@xmpp.example", displayName: nil)],
            peer: "alice@xmpp.example", peerInAccounts: [0, 1]
        )
        let tabs = setup.accountIDs.map { ConversationKey(accountID: $0, jid: "alice@xmpp.example") }
        let conversation = try makeConversation(
            accountID: setup.accountIDs[0], jid: "alice@xmpp.example", type: kind.type, occupantNickname: kind.nickname
        )
        #expect(AccountIndicator.tabLabel(
            for: tabs[0], among: isOpenTwice ? tabs : [tabs[0]], conversation: conversation,
            accountService: setup.accountService, rosterService: setup.rosterService
        ) == (isOpenTwice ? "bob" : nil))
    }

    /// One tab and one roster entry leave nothing to tell apart, even under two different accounts.
    @Test func `tabLabel returns nil for a contact's only tab, open under an account that does not roster them`() async throws {
        let setup = try await Self.makeSetup(
            accounts: [(jid: "bob@xmpp.example", displayName: nil), (jid: "carol@xmpp.example", displayName: nil)],
            peer: "alice@xmpp.example", peerInAccounts: [1]
        )
        let key = ConversationKey(accountID: setup.accountIDs[0], jid: "alice@xmpp.example")
        #expect(AccountIndicator.tabLabel(
            for: key, among: [key], conversation: nil,
            accountService: setup.accountService, rosterService: setup.rosterService
        ) == nil)
    }

    @Test func `tabLabel tells apart two tabs of a peer in no roster`() async throws {
        let setup = try await Self.makeSetup(
            accounts: [(jid: "bob@a.example", displayName: nil), (jid: "bob@b.example", displayName: nil), (jid: "bob@c.example", displayName: nil)],
            peer: "alice@xmpp.example", peerInAccounts: []
        )
        let tabs = setup.accountIDs.prefix(2).map { ConversationKey(accountID: $0, jid: "alice@xmpp.example") }
        let labels = tabs.map {
            AccountIndicator.tabLabel(
                for: $0, among: tabs, conversation: nil, accountService: setup.accountService, rosterService: setup.rosterService
            )
        }
        #expect(labels == ["bob@a.example", "bob@b.example"])
    }

    @Test func `tabLabel returns nil when the key has no account`() async throws {
        let setup = try await Self.makeSetup(
            accounts: [(jid: "bob@xmpp.example", displayName: nil), (jid: "carol@xmpp.example", displayName: nil)],
            peer: "alice@xmpp.example", peerInAccounts: [0, 1]
        )
        let key = ConversationKey(accountID: nil, jid: "alice@xmpp.example")
        #expect(AccountIndicator.tabLabel(
            for: key, among: [key], conversation: nil,
            accountService: setup.accountService, rosterService: setup.rosterService
        ) == nil)
    }

    // MARK: - roomLabel

    /// Only rooms listed in Contacts count. A room needs no label when the other account has it open as a chat but does
    /// not list it, or is disabled, which hides its rooms.
    @Test(arguments: [(true, true), (false, true), (true, false)])
    func `a room is labelled only while another account lists it too`(isListed: Bool, isEnabled: Bool) async throws {
        let setup = try await Self.makeSetup(
            accounts: [(jid: "bob@xmpp.example", displayName: nil), (jid: "carol@xmpp.example", displayName: nil)],
            peer: "alice@xmpp.example", peerInAccounts: [], disabledAccounts: isEnabled ? [] : [1]
        )
        let room = try makeConversation(accountID: setup.accountIDs[0], jid: "pond@muc.example", type: .groupchat)
        await setup.store.addConversation(room)
        try await setup.store.addConversation(
            makeConversation(accountID: setup.accountIDs[1], jid: "pond@muc.example", type: .groupchat, isListed: isListed)
        )
        for accountID in setup.accountIDs {
            try await setup.chatService.loadConversations(for: accountID)
        }

        let label = AccountIndicator.roomLabel(for: room, chatService: setup.chatService, accountService: setup.accountService)
        #expect(label == (isListed && isEnabled ? "bob" : nil))
    }

    // MARK: - qualified (the accessibility-identifier qualifier)

    @Test func `qualified returns the base id when not qualifying`() async throws {
        let setup = try await Self.makeSetup(
            accounts: [(jid: "bob@xmpp.example", displayName: nil)], peer: "alice@xmpp.example", peerInAccounts: [0]
        )
        #expect(AccountIndicator.qualified(
            "alice@xmpp.example", accountID: setup.accountIDs[0], qualify: false, accountService: setup.accountService
        ) == "alice@xmpp.example")
    }

    @Test func `qualified appends the account JID when qualifying`() async throws {
        let setup = try await Self.makeSetup(
            accounts: [(jid: "bob@xmpp.example", displayName: nil)], peer: "alice@xmpp.example", peerInAccounts: [0]
        )
        #expect(AccountIndicator.qualified(
            "alice@xmpp.example", accountID: setup.accountIDs[0], qualify: true, accountService: setup.accountService
        ) == "alice@xmpp.example|bob@xmpp.example")
    }

    @Test func `qualified returns the base id when the account cannot be resolved`() async throws {
        let setup = try await Self.makeSetup(
            accounts: [(jid: "bob@xmpp.example", displayName: nil)], peer: "alice@xmpp.example", peerInAccounts: [0]
        )
        #expect(AccountIndicator.qualified(
            "alice@xmpp.example", accountID: UUID(), qualify: true, accountService: setup.accountService
        ) == "alice@xmpp.example")
    }
}
