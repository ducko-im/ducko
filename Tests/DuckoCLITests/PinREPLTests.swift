import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCLI

/// `/pin`, `/mute` and `/pins` against the stored chats and contacts, as a session's first command sees them.
@MainActor
struct PinREPLTests {
    private let store = MockPersistenceStore()
    private let context: REPLContext

    init() async throws {
        let environment = AppEnvironment(store: store, transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
        let accountID = try await environment.accountService.createAccount(jidString: "me@example.com", host: "example.com", port: 5222)
        self.context = try REPLContext(formatter: PlainFormatter(), environment: environment, accountID: accountID, accountJID: #require(BareJID.parse("me@example.com")))
    }

    private func addContact(_ jid: String) async throws {
        try await store.upsertContact(Contact(
            id: UUID(), accountID: context.accountID, jid: #require(BareJID.parse(jid)), subscription: .both, groups: [], isBlocked: false, createdAt: Date()
        ))
    }

    @discardableResult
    private func addChat(_ jid: String, type: Conversation.ConversationType = .chat, pinPosition: Int?, isListed: Bool = true) async throws -> Conversation {
        let conversation = try Conversation(
            id: UUID(), accountID: context.accountID, jid: #require(BareJID.parse(jid)), type: type,
            pinPosition: pinPosition, isMuted: false, unreadCount: 0, isListed: isListed, createdAt: Date()
        )
        await store.addConversation(conversation)
        return conversation
    }

    private func pinnedJIDs() async throws -> [String] {
        try await context.environment.chatService.pinnedConversations().map(\.jid.description)
    }

    @Test func `muting a contact never chatted with creates the chat muted`() async {
        let lines = await muteREPLLines("bob@example.com on", context: context)

        #expect(lines == ["Muted bob@example.com."])
        let chat = await store.conversations.first { $0.jid.description == "bob@example.com" }
        #expect(chat?.isMuted == true)
        #expect(chat?.isDirectChat == true)
    }

    /// The roster session starts with the attempt, so its contacts settle only once the attempt succeeds.
    @Test func `the stored contacts are used at once while an attempt to connect is under way`() async throws {
        let transport = MockTransport()
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await transport.installConnectGate(entered: entered, release: release)
        let environment = AppEnvironment(
            store: store, transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore(),
            clientFactory: MockXMPPClientFactory(transport: transport, modules: [RosterModule()])
        )
        let accountService = environment.accountService
        try await accountService.loadAccounts()
        let accountID = context.accountID
        let context = REPLContext(formatter: PlainFormatter(), environment: environment, accountID: accountID, accountJID: context.accountJID)
        try await addContact("bob@example.com")
        try await addChat("bob@example.com", pinPosition: 0)
        let connection = Task { try await accountService.connect(accountID: accountID, password: "secret") }
        await entered.wait()

        let listed = Task { await pinsREPLLines(context: context) }
        #expect(try await boundedResult(of: listed) == .success(["[ ] bob@example.com (bob@example.com) [both] [pinned]"]))

        await accountService.disconnect(accountID: accountID)
        await release.signal()
        _ = await connection.result
    }

    @Test func `pin off unpins the chat`() async throws {
        try await addContact("bob@example.com")
        try await addChat("bob@example.com", pinPosition: 0)

        let lines = await pinREPLLines("bob@example.com off", context: context)

        #expect(lines == ["Unpinned bob@example.com."])
        #expect(try await pinnedJIDs().isEmpty)
    }

    /// Bob and Carol are contacts with pinned chats, around a stranger's pinned chat and a pinned room removed from the
    /// list, which `/pins` leaves out, then a pinned listed room.
    private func pinFive() async throws {
        try await addContact("bob@example.com")
        try await addContact("carol@example.com")
        try await addChat("bob@example.com", pinPosition: 0)
        try await addChat("stranger@example.com", pinPosition: 1)
        try await addChat("room@conference.example.com", type: .groupchat, pinPosition: 2, isListed: false)
        try await addChat("carol@example.com", pinPosition: 3)
        try await addChat("lobby@conference.example.com", type: .groupchat, pinPosition: 4)
    }

    @Test func `pins lists only what the contact list can show, in pin order`() async throws {
        try await pinFive()

        let lines = await pinsREPLLines(context: context)

        #expect(lines == [
            "[ ] bob@example.com (bob@example.com) [both] [pinned]",
            "[ ] carol@example.com (carol@example.com) [both] [pinned]",
            "lobby (lobby@conference.example.com) [pinned]"
        ])
    }

    @Test func `moving a pin steps over the ones pins leaves out, which keep their place`() async throws {
        try await pinFive()

        let lines = await pinREPLLines("bob@example.com down", context: context)

        #expect(lines == ["Moved bob@example.com down."])
        #expect(try await pinnedJIDs() == [
            "carol@example.com", "stranger@example.com", "room@conference.example.com", "bob@example.com", "lobby@conference.example.com"
        ])
    }

    @Test func `a listed room moves among the pins like a contact`() async throws {
        try await pinFive()

        let lines = await pinREPLLines("lobby@conference.example.com up", context: context)

        #expect(lines == ["Moved lobby@conference.example.com up."])
        #expect(try await pinnedJIDs() == [
            "bob@example.com", "stranger@example.com", "room@conference.example.com", "lobby@conference.example.com", "carol@example.com"
        ])
    }

    @Test(arguments: [
        ("bob@example.com up", "bob@example.com is already first."),
        ("lobby@conference.example.com down", "lobby@conference.example.com is already last."),
        ("stranger@example.com up", "stranger@example.com is not pinned."),
        ("dave@example.com down", "dave@example.com is not pinned.")
    ])
    func `a move that cannot happen is refused and changes nothing`(arguments: String, refusal: String) async throws {
        try await pinFive()
        let before = try await pinnedJIDs()

        let lines = await pinREPLLines(arguments, context: context)

        #expect(lines == [refusal])
        #expect(try await pinnedJIDs() == before)
    }

    @Test func `pin on pins a contact's own chat, not a room at the same address`() async throws {
        try await addContact("bob@example.com")
        let room = try await addChat("bob@example.com", type: .groupchat, pinPosition: nil)

        let lines = await pinREPLLines("bob@example.com on", context: context)

        #expect(lines == ["Pinned bob@example.com."])
        let pinned = try await context.environment.chatService.pinnedConversations()
        #expect(pinned.count == 1)
        #expect(pinned.first?.isDirectChat == true)
        #expect(pinned.first?.id != room.id)
    }

    @Test func `mute on mutes a contact's own chat, not a room at the same address`() async throws {
        try await addContact("bob@example.com")
        let room = try await addChat("bob@example.com", type: .groupchat, pinPosition: nil)

        let lines = await muteREPLLines("bob@example.com on", context: context)

        #expect(lines == ["Muted bob@example.com."])
        let chats = await store.conversations.filter { $0.jid.description == "bob@example.com" }
        #expect(chats.first { $0.id == room.id }?.isMuted == false)
        #expect(chats.first(where: \.isDirectChat)?.isMuted == true)
    }

    @Test func `moving a contact's pin moves their own chat, not a pinned room at the same address`() async throws {
        try await addContact("bob@example.com")
        try await addContact("carol@example.com")
        let room = try await addChat("bob@example.com", type: .groupchat, pinPosition: 0)
        let carol = try await addChat("carol@example.com", pinPosition: 1)
        let bob = try await addChat("bob@example.com", pinPosition: 2)

        let lines = await pinREPLLines("bob@example.com up", context: context)

        #expect(lines == ["Moved bob@example.com up."])
        #expect(try await context.environment.chatService.pinnedConversations().map(\.id) == [room.id, bob.id, carol.id])
    }

    @Test func `a failed contact read prints an error and mutes nothing`() async throws {
        try await addContact("bob@example.com")
        let room = try await addChat("bob@example.com", type: .groupchat, pinPosition: nil)
        await store.setFetchContactsError(CLIError.invalidJID("store"))

        let lines = await muteREPLLines("bob@example.com on", context: context)

        #expect(lines.count == 1)
        #expect(lines.first != "Muted bob@example.com.")
        #expect(await store.conversations.allSatisfy { !$0.isMuted })
        #expect(await store.conversations.map(\.id) == [room.id])
    }

    @Test func `pin on pins a room that is no contact`() async throws {
        let room = try await addChat("lobby@conference.example.com", type: .groupchat, pinPosition: nil)

        let lines = await pinREPLLines("lobby@conference.example.com on", context: context)

        #expect(lines == ["Pinned lobby@conference.example.com."])
        #expect(try await context.environment.chatService.pinnedConversations().map(\.id) == [room.id])
    }

    @Test(arguments: [
        ("bob@example.com", "/pin"), ("bob@example.com sideways", "/pin"), ("", "/pin"),
        ("bob@example.com", "/mute"), ("bob@example.com up", "/mute"), ("", "/mute")
    ])
    func `a malformed pin or mute prints its usage and changes nothing`(arguments: String, command: String) async {
        let lines = command == "/pin" ? await pinREPLLines(arguments, context: context) : await muteREPLLines(arguments, context: context)

        #expect(lines == [command == "/pin" ? "Usage: /pin <jid> on|off|up|down" : "Usage: /mute <jid> on|off"])
        #expect(await store.conversations.isEmpty)
    }

    @Test func `pins with nothing pinned prints the empty result`() async {
        let lines = await pinsREPLLines(context: context)

        #expect(lines == ["No pinned contacts or rooms."])
    }
}
