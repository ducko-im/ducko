import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoUI

@MainActor
struct ContactListWindowStateTests {
    @Test func `toggleSearch reveals the search field`() {
        let state = ContactListWindowState()
        #expect(state.isSearching == false)

        state.toggleSearch()

        #expect(state.isSearching == true)
    }

    @Test func `toggleSearch off clears the query`() {
        let state = ContactListWindowState()
        state.toggleSearch()
        state.searchText = "alice"

        state.toggleSearch()

        #expect(state.isSearching == false)
        #expect(state.searchText == "")
    }

    @Test func `endSearch resets both the flag and the query`() {
        let state = ContactListWindowState()
        state.isSearching = true
        state.searchText = "bob"

        state.endSearch()

        #expect(state.isSearching == false)
        #expect(state.searchText == "")
    }

    // MARK: - Contact Commands

    private struct Fixture {
        let environment: AppEnvironment
        let contact: Contact
        let room: Conversation
    }

    private static func makeFixture() async throws -> Fixture {
        let store = MockPersistenceStore()
        let account = try Account(id: UUID(), jid: #require(BareJID.parse("alice@example.com")), isEnabled: true, connectOnLaunch: false, createdAt: Date())
        await store.addAccount(account)
        let contact = try Contact(
            id: UUID(), accountID: account.id, jid: #require(BareJID.parse("bob@example.com")),
            name: "Bob", subscription: .both, groups: [], isBlocked: false, createdAt: Date()
        )
        try await store.upsertContact(contact)
        let room = try Conversation(
            id: UUID(), accountID: account.id, jid: #require(BareJID.parse("room@conference.example.com")),
            type: .groupchat, isMuted: false, unreadCount: 0, createdAt: Date()
        )
        let environment = AppEnvironment(store: store, transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
        try await environment.accountService.loadAccounts()
        try await environment.rosterService.loadContacts(for: account.id)
        return Fixture(environment: environment, contact: contact, room: room)
    }

    private static let header = ContactListRow.header(ContactListSectionHeader(
        section: .group("Friends"), title: "Friends", online: 0, total: 0, showCount: true, isExpanded: true
    ))

    @Test func `a contact row targets the contact`() async throws {
        let fixture = try await Self.makeFixture()
        let state = ContactListWindowState()
        state.selectedRow = .contact(section: .group("Friends"), contact: fixture.contact, conversationID: nil)

        let target = try #require(state.commandTarget(in: fixture.environment))

        #expect(target.contactInfoRef == ContactInfoRef(accountID: fixture.contact.accountID, jid: "bob@example.com"))
        #expect(target.transcriptRef == ConversationRef(accountID: fixture.contact.accountID, jid: "bob@example.com", type: .chat))
        #expect(target.chatKey == ConversationKey(accountID: fixture.contact.accountID, jid: "bob@example.com"))
        #expect(target.contact?.id == fixture.contact.id)
    }

    @Test func `a contact row targets the live roster contact over the row snapshot`() async throws {
        let fixture = try await Self.makeFixture()
        let state = ContactListWindowState()
        let staleSnapshot = Contact(
            id: fixture.contact.id, accountID: fixture.contact.accountID, jid: fixture.contact.jid,
            name: "Old Bob", subscription: .both, groups: [], isBlocked: false, createdAt: fixture.contact.createdAt
        )
        state.selectedRow = .contact(section: .group("Friends"), contact: staleSnapshot, conversationID: nil)

        state.removeSelectedContact(in: fixture.environment)

        #expect(state.commandTarget(in: fixture.environment)?.contact?.name == "Bob")
        #expect(state.pendingRemoval?.name == "Bob")
    }

    @Test func `a contact row missing from the roster has no target`() async throws {
        let fixture = try await Self.makeFixture()
        let state = ContactListWindowState()
        let removed = try Contact(
            id: UUID(), accountID: fixture.contact.accountID, jid: #require(BareJID.parse("carol@example.com")),
            name: "Carol", subscription: .both, groups: [], isBlocked: false, createdAt: Date()
        )
        state.selectedRow = .contact(section: .group("Friends"), contact: removed, conversationID: nil)

        state.removeSelectedContact(in: fixture.environment)

        #expect(state.commandTarget(in: fixture.environment) == nil)
        #expect(state.pendingRemoval == nil)
    }

    @Test func `a contact row scopes history to its own account's open conversation`() async throws {
        let store = MockPersistenceStore()
        let account = try Account(id: UUID(), jid: #require(BareJID.parse("alice@example.com")), isEnabled: true, connectOnLaunch: false, createdAt: Date())
        let other = try Account(id: UUID(), jid: #require(BareJID.parse("alice@other.example")), isEnabled: true, connectOnLaunch: false, createdAt: Date())
        await store.addAccount(account)
        await store.addAccount(other)
        let bobJID = try #require(BareJID.parse("bob@example.com"))
        let contact = Contact(id: UUID(), accountID: account.id, jid: bobJID, name: "Bob", subscription: .both, groups: [], isBlocked: false, createdAt: Date())
        try await store.upsertContact(contact)
        // The same peer is open on both accounts; the other account's newer conversation sorts first.
        let otherConversation = Conversation(
            id: UUID(), accountID: other.id, jid: bobJID, type: .chat, isMuted: false,
            lastMessageDate: Date(), unreadCount: 0, createdAt: Date()
        )
        let ownConversation = Conversation(
            id: UUID(), accountID: account.id, jid: bobJID, type: .chat, isMuted: false,
            lastMessageDate: Date(timeIntervalSinceNow: -3600), unreadCount: 0, createdAt: Date()
        )
        await store.addConversation(otherConversation)
        await store.addConversation(ownConversation)
        let environment = AppEnvironment(store: store, transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
        try await environment.accountService.loadAccounts()
        try await environment.rosterService.loadContacts(for: account.id)
        try await environment.chatService.loadConversations(for: other.id)
        try await environment.chatService.loadConversations(for: account.id)
        let state = ContactListWindowState()
        state.selectedRow = .contact(section: .group("Friends"), contact: contact, conversationID: nil)

        let target = try #require(state.commandTarget(in: environment))

        #expect(target.transcriptRef.conversationID == ownConversation.id)
    }

    @Test func `a room row targets the room without contact info`() async throws {
        let fixture = try await Self.makeFixture()
        let state = ContactListWindowState()
        state.selectedRow = .room(section: .rooms, room: fixture.room)

        let target = try #require(state.commandTarget(in: fixture.environment))

        #expect(target.contactInfoRef == nil)
        #expect(target.transcriptRef == ConversationRef(conversation: fixture.room))
        #expect(target.contact == nil)
    }

    @Test func `a header row or no selection has no target`() async throws {
        let fixture = try await Self.makeFixture()
        let state = ContactListWindowState()
        #expect(state.commandTarget(in: fixture.environment) == nil)

        state.selectedRow = Self.header

        #expect(state.commandTarget(in: fixture.environment) == nil)
    }

    @Test func `removeSelectedContact asks to confirm the selected contact`() async throws {
        let fixture = try await Self.makeFixture()
        let state = ContactListWindowState()
        state.selectedRow = .contact(section: .group("Friends"), contact: fixture.contact, conversationID: nil)
        #expect(state.canRemoveSelectedContact)

        state.removeSelectedContact(in: fixture.environment)

        #expect(state.pendingRemoval?.id == fixture.contact.id)
    }

    @Test func `removal is unavailable without a selected contact`() async throws {
        let fixture = try await Self.makeFixture()
        let state = ContactListWindowState()
        #expect(!state.canRemoveSelectedContact)

        state.selectedRow = .room(section: .rooms, room: fixture.room)
        #expect(!state.canRemoveSelectedContact)

        state.selectedRow = Self.header
        #expect(!state.canRemoveSelectedContact)
    }

    enum RemovalBlocker: CaseIterable {
        case search, inviteNickname, profile, rowSheet, pendingRemoval, pendingBlock
    }

    @Test(arguments: RemovalBlocker.allCases)
    func `removal is unavailable while search or a sheet is up`(blocker: RemovalBlocker) async throws {
        let fixture = try await Self.makeFixture()
        let state = ContactListWindowState()
        state.selectedRow = .contact(section: .group("Friends"), contact: fixture.contact, conversationID: nil)

        switch blocker {
        case .search: state.isSearching = true
        case .profile: try state.editProfile(of: #require(fixture.environment.accountService.accounts.first))
        case .inviteNickname: state.isEditingInviteNickname = true
        case .rowSheet: state.activeRowSheet = .roomSettings(fixture.room)
        case .pendingRemoval: state.pendingRemoval = fixture.contact
        case .pendingBlock: state.requestBlock(of: fixture.contact)
        }

        #expect(!state.canRemoveSelectedContact)
    }

    @Test(arguments: [true, false])
    func `a block or unblock that fails says so in the notice`(isBlocked: Bool) async throws {
        // No account is connected, so the change fails before it reaches a server.
        let fixture = try await Self.makeFixture()
        let state = ContactListWindowState()

        await state.setBlocked(isBlocked, contact: fixture.contact, environment: fixture.environment)

        let error = RosterService.RosterServiceError.notConnected(fixture.contact.accountID)
        #expect(state.rosterNotice == "alice@example.com: bob@example.com: \(error.localizedDescription)")
    }

    /// A block confirmed after another device blocked the contact must never unblock them.
    @Test(arguments: [true, false], [true, false])
    func `a block or unblock sends what the user chose, whatever the contact shows`(isBlocked: Bool, contactShowsBlocked: Bool) async throws {
        let transport = MockTransport()
        let environment = AppEnvironment(
            store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore(),
            clientFactory: MockXMPPClientFactory(transport: transport, modules: [BlockingModule()])
        )
        let accountID = try await environment.accountService.createAccount(jidString: "alice@example.com")
        let server = MockServerSession(transport: transport)
        try await server.connect(environment, accountID: accountID) { server in
            let disco = try await server.next(XMPPNamespaces.discoInfo)
            try await transport.simulateReceive("""
            <iq type='result' id='\(#require(extractIQID(from: disco)))' from='example.com'>\
            <query xmlns='http://jabber.org/protocol/disco#info'><feature var='urn:xmpp:blocking'/></query></iq>
            """)
            let blockList = try await server.next("<blocklist")
            await server.reply(to: blockList, contents: "<blocklist xmlns='urn:xmpp:blocking'/>")
        }
        let contact = try Contact(
            id: UUID(), accountID: accountID, jid: #require(BareJID.parse("bob@example.com")),
            name: "Bob", subscription: .both, groups: [], isBlocked: contactShowsBlocked, createdAt: Date()
        )
        let state = ContactListWindowState()

        let change = Task { await state.setBlocked(isBlocked, contact: contact, environment: environment) }
        let request = try await server.next(isBlocked ? "<block " : "<unblock ")
        await server.reply(to: request)
        await change.value

        #expect(request.contains("jid=\"bob@example.com\""))
        let sent = await transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
        #expect(!sent.contains { $0.contains(isBlocked ? "<unblock " : "<block ") })
        #expect(state.rosterNotice == nil)
        await environment.accountService.disconnect(accountID: accountID)
        await environment.shutdown(within: .seconds(2))
    }
}
