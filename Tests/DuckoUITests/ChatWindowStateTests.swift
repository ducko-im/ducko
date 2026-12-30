import DuckoTestSupport
import DuckoXMPP
import Foundation
import Observation
import Synchronization
import Testing
@testable import DuckoCore
@testable import DuckoUI

@MainActor
struct ChatWindowStateTests {
    private let preferences = PreferencesFixture()
    private static let jidString = ChatWindowFixture.jidString

    @Test func `windowState carries the opened accountID`() async throws {
        let fixture = try await ChatWindowFixture.make()
        #expect(fixture.windowState.accountID == fixture.accountID)
    }

    @Test func `commandTarget offers contact info for a 1:1 chat`() async throws {
        let fixture = try await ChatWindowFixture.make()
        let target = try #require(fixture.windowState.commandTarget)
        #expect(target.contactInfoRef == ContactInfoRef(accountID: fixture.accountID, jid: Self.jidString))
    }

    @Test(arguments: [(type: Conversation.ConversationType.groupchat, occupant: String?.none), (type: .chat, occupant: "nick")])
    func `commandTarget offers no contact info for a room or a MUC private message`(
        conversation: (type: Conversation.ConversationType, occupant: String?)
    ) throws {
        let environment = AppEnvironment(store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
        let accountID = UUID()
        let jidString = conversation.occupant.map { "room@conference.example.com/\($0)" } ?? "room@conference.example.com"
        let windowState = ChatWindowState(jidString: jidString, accountID: accountID, environment: environment, reactionSuggestions: ReactionSuggestions(defaults: preferences.defaults))
        windowState.conversation = try Conversation(
            id: UUID(), accountID: accountID, jid: #require(BareJID.parse("room@conference.example.com")), type: conversation.type,
            isMuted: false, unreadCount: 0, occupantNickname: conversation.occupant, createdAt: Date()
        )

        let target = try #require(windowState.commandTarget)

        #expect(target.contactInfoRef == nil)
        #expect(target.chatKey == ConversationKey(accountID: accountID, jid: jidString))
    }

    @Test func `windowState resolves the contact under its own account when the JID is on two`() async throws {
        let store = MockPersistenceStore()
        let transcripts = MockTranscriptStore()
        let peerJID = try #require(BareJID.parse(Self.jidString))
        let accountA = try Account(id: UUID(), jid: #require(BareJID.parse("a@example.com")), isEnabled: true, connectOnLaunch: false, createdAt: Date())
        let accountB = try Account(id: UUID(), jid: #require(BareJID.parse("b@example.com")), isEnabled: true, connectOnLaunch: false, createdAt: Date())
        await store.addAccount(accountA)
        await store.addAccount(accountB)

        // Same peer JID rostered on both accounts with distinct names.
        try await store.upsertContact(Contact(id: UUID(), accountID: accountA.id, jid: peerJID, name: "Bob-A", subscription: .both, groups: [], isBlocked: false, createdAt: Date()))
        try await store.upsertContact(Contact(id: UUID(), accountID: accountB.id, jid: peerJID, name: "Bob-B", subscription: .both, groups: [], isBlocked: false, createdAt: Date()))

        let environment = AppEnvironment(store: store, transcripts: transcripts, credentialStore: NullCredentialStore())
        try await environment.accountService.loadAccounts()
        try await environment.rosterService.loadContacts(for: accountA.id)
        try await environment.rosterService.loadContacts(for: accountB.id)

        let windowState = ChatWindowState(jidString: Self.jidString, accountID: accountB.id, environment: environment, reactionSuggestions: ReactionSuggestions(defaults: preferences.defaults))
        await windowState.load()

        #expect(windowState.accountID == accountB.id)
        #expect(windowState.contact?.name == "Bob-B")
    }

    @Test func `a chat goes by its contact's roster name ahead of its own stored one`() async throws {
        let fixture = try await ChatWindowFixture.make(loads: false)
        let bob = try #require(BareJID.parse(Self.jidString))
        try await fixture.store.upsertConversation(Conversation(
            id: fixture.conversationID, accountID: fixture.accountID, jid: bob, type: .chat, displayName: "Stored",
            isMuted: false, unreadCount: 0, createdAt: Date()
        ))
        await fixture.windowState.load()
        #expect(fixture.windowState.displayName == "Stored")

        try await fixture.store.upsertContact(Contact(
            id: UUID(), accountID: fixture.accountID, jid: bob, name: "Bob", subscription: .both, groups: [], isBlocked: false, createdAt: Date()
        ))
        try await fixture.environment.rosterService.loadContacts(for: fixture.accountID)

        #expect(fixture.windowState.displayName == "Bob")
    }

    @Test func `a room without a stored name goes by its address's local part`() async throws {
        let fixture = try await ChatWindowFixture.make(jidString: "lobby@conference.example.com", type: .groupchat)
        #expect(fixture.windowState.displayName == "lobby")
    }

    @Test func `loadOlderMessages in a private chat within a room asks no archive`() async throws {
        let environment = AppEnvironment(store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
        let accountID = UUID()
        let windowState = ChatWindowState(jidString: "room@conference.example.com/nick", accountID: accountID, environment: environment, reactionSuggestions: ReactionSuggestions(defaults: preferences.defaults))
        windowState.conversation = try Conversation(
            id: UUID(), accountID: accountID, jid: #require(BareJID.parse("room@conference.example.com")), type: .chat,
            isMuted: false, unreadCount: 0, occupantNickname: "nick", createdAt: Date()
        )

        // Asking would fail: the address is no bare JID, and no client is connected.
        await windowState.loadOlderMessages()

        #expect(windowState.lastLoadHistoryError == nil)
    }

    @Test func `clearLoadHistoryError resets the error state`() async throws {
        let fixture = try await ChatWindowFixture.make()
        fixture.windowState.lastLoadHistoryError = "stale error"

        fixture.windowState.clearLoadHistoryError()

        #expect(fixture.windowState.lastLoadHistoryError == nil)
    }

    @Test func `loadOlderMessages clears prior lastLoadHistoryError on success`() async throws {
        let fixture = try await ChatWindowFixture.make()
        fixture.windowState.lastLoadHistoryError = "stale error"

        let conversationID = try #require(fixture.windowState.conversation?.id)
        let message = ChatMessage(
            id: UUID(),
            conversationID: conversationID,
            fromJID: Self.jidString,
            body: "older",
            timestamp: Date(timeIntervalSinceNow: -3600),
            isOutgoing: false,
            isDelivered: true,
            isEdited: false,
            type: "chat"
        )
        try await fixture.transcripts.appendMessage(message)

        await fixture.windowState.loadOlderMessages()

        #expect(fixture.windowState.lastLoadHistoryError == nil)
        #expect(fixture.windowState.messages.contains { $0.body == "older" })
    }

    @Test func `sendMessage surfaces a not-connected failure and preserves body`() async throws {
        let fixture = try await ChatWindowFixture.make()
        let typed = "Reach for the sky"

        await fixture.windowState.sendMessage(typed, replyingTo: fixture.windowState.replyingTo)

        #expect(fixture.windowState.lastSendError != nil)
        #expect(fixture.windowState.draftText == typed)
    }

    /// A chat tab whose account is connected over a transport that fails the next stanza carrying a body.
    private static func failingNextSend() async throws -> (ChatWindowFixture, XMPPClientError) {
        let transport = MockTransport()
        let fixture = try await ChatWindowFixture.make(
            clientFactory: MockXMPPClientFactory(transport: transport, modules: [ChatModule()])
        )
        try await MockServerSession(transport: transport).connect(fixture.environment, accountID: fixture.accountID)
        let failure = XMPPClientError.sendFailed("The connection was closed")
        await transport.failNextSend(matching: "<body>", error: failure)
        return (fixture, failure)
    }

    @Test func `sendMessage captures a failure on the wire and preserves body`() async throws {
        let (fixture, failure) = try await Self.failingNextSend()
        let typed = "Reach for the sky"

        await fixture.windowState.sendMessage(typed, replyingTo: fixture.windowState.replyingTo)

        #expect(fixture.windowState.lastSendError == failure.localizedDescription)
        #expect(fixture.windowState.draftText == typed)
    }

    @Test func `a reply whose send fails stays a reply for the next try`() async throws {
        let (fixture, _) = try await Self.failingNextSend()
        let question = ChatMessage(
            id: UUID(), conversationID: fixture.conversationID, stanzaID: "question", fromJID: Self.jidString, body: "Lunch?",
            timestamp: Date(), isOutgoing: false, isDelivered: true, isEdited: false, type: "chat"
        )
        fixture.windowState.replyingTo = question

        await fixture.windowState.sendMessage("Sure", replyingTo: fixture.windowState.replyingTo)

        #expect(fixture.windowState.replyingTo?.id == question.id)
    }

    @Test func `typing in a private chat within a room tells the occupant`() async throws {
        let transport = MockTransport()
        let fixture = try await ChatWindowFixture.make(clientFactory: MockXMPPClientFactory(transport: transport, modules: [ChatStatesModule()]))
        let session = MockServerSession(transport: transport)
        try await session.connect(fixture.environment, accountID: fixture.accountID)
        let windowState = ChatWindowState(jidString: "room@conference.example.com/nick", accountID: fixture.accountID, environment: fixture.environment, reactionSuggestions: ReactionSuggestions(defaults: preferences.defaults))
        windowState.conversation = try Conversation(
            id: UUID(), accountID: fixture.accountID, jid: #require(BareJID.parse("room@conference.example.com")), type: .chat,
            isMuted: false, unreadCount: 0, occupantNickname: "nick", createdAt: Date()
        )

        await windowState.userIsTyping()

        let composing = try await session.next("<composing")
        #expect(composing.contains("to=\"room@conference.example.com/nick\""))
    }

    /// A tab on `jidString` whose account is connected with a room and a chat module, and the server's side of the connection.
    static func connectedRoomTab(
        _ jidString: String, type: Conversation.ConversationType
    ) async throws -> (ChatWindowFixture, MockServerSession) {
        let transport = MockTransport()
        let mucModule = MUCModule()
        let fixture = try await ChatWindowFixture.make(
            jidString: jidString, type: type,
            clientFactory: MockXMPPClientFactory(transport: transport, modules: [mucModule, ChatModule(mucModule: mucModule)])
        )
        let session = MockServerSession(transport: transport)
        try await session.connect(fixture.environment, accountID: fixture.accountID)
        return (fixture, session)
    }

    /// The user's own message in the tab's conversation.
    static func ownMessage(_ body: String = "Mine", stanzaID: String = "m1", in fixture: ChatWindowFixture) async -> ChatMessage {
        let own = ChatMessage(
            id: UUID(), conversationID: fixture.conversationID, stanzaID: stanzaID, fromJID: "bob", body: body,
            timestamp: Date(), isOutgoing: true, isDelivered: false, isEdited: false, type: "chat"
        )
        await fixture.transcripts.addMessage(own)
        return own
    }

    /// A room tab whose account is connected and in the room as "nick".
    static func joinedRoomTab() async throws -> (ChatWindowFixture, MockServerSession) {
        let room = "room@conference.example.com"
        let (fixture, session) = try await connectedRoomTab(room, type: .groupchat)
        await session.transport.answerDiscoInfo(of: room)
        try await fixture.environment.chatService.joinRoom(jidString: room, nickname: "nick", accountID: fixture.accountID)
        _ = try await session.next("to=\"\(room)/nick\"")
        await session.transport.simulateReceive(
            "<presence from='\(room)/nick'><x xmlns='http://jabber.org/protocol/muc#user'>"
                + "<item affiliation='member' role='participant'/><status code='110'/></x></presence>"
        )
        try await eventually { !fixture.windowState.blocksRoomSend }
        return (fixture, session)
    }

    @Test func `a reply in a room goes to the room and names the message by the room's stanza-id`() async throws {
        let (fixture, session) = try await Self.joinedRoomTab()
        fixture.windowState.startReply(to: ChatMessage(
            id: UUID(), conversationID: fixture.conversationID, stanzaID: "bob-1", serverID: "t1", fromJID: "bob", body: "Lunch?",
            timestamp: Date(), isOutgoing: false, isDelivered: true, isEdited: false, type: "groupchat"
        ))

        await fixture.windowState.sendMessage("Sure", replyingTo: fixture.windowState.replyingTo)

        let reply = try await session.next("<reply")
        #expect(reply.contains("to=\"room@conference.example.com\"") && reply.contains("type=\"groupchat\""))
        #expect(reply.contains("<reply xmlns=\"urn:xmpp:reply:0\" id=\"t1\" to=\"room@conference.example.com/bob\"/>"))
        #expect(fixture.windowState.lastSendError == nil)
    }

    @Test func `an edit in a private chat within a room goes to the occupant`() async throws {
        let (fixture, session) = try await Self.connectedRoomTab("room@conference.example.com/bob", type: .chat)
        await fixture.windowState.startEdit(of: Self.ownMessage(in: fixture))
        fixture.windowState.editText = "Fixed"

        await fixture.windowState.saveEdit()

        let correction = try await session.next("<replace")
        #expect(correction.contains("to=\"room@conference.example.com/bob\"") && correction.contains("type=\"chat\""))
        #expect(correction.contains("<replace xmlns=\"urn:xmpp:message-correct:0\" id=\"m1\"/>"))
        #expect(fixture.windowState.editError == nil)
    }

    @Test func `a retraction in a private chat within a room goes to the occupant`() async throws {
        let (fixture, session) = try await Self.connectedRoomTab("room@conference.example.com/bob", type: .chat)

        await fixture.windowState.retractMessage(Self.ownMessage(in: fixture))

        let retraction = try await session.next("<retract")
        #expect(retraction.contains("to=\"room@conference.example.com/bob\"") && retraction.contains("type=\"chat\""))
        #expect(retraction.contains("<retract xmlns=\"urn:xmpp:message-retract:1\" id=\"m1\"/>"))
    }

    /// The room's account is connected and the user has not joined it.
    @Test func `a room the user is not in sends nothing and leaves the composer's state as it was`() async throws {
        let (fixture, session) = try await Self.connectedRoomTab("room@conference.example.com", type: .groupchat)
        let windowState = fixture.windowState
        try #require(windowState.blocksRoomSend)
        try await fixture.store.updateConversation(fixture.conversationID) { $0.encryptionEnabled = true }
        try await fixture.environment.chatService.loadConversations(for: fixture.accountID)
        windowState.lastSendError = "Earlier failure"
        windowState.blockedSendBody = "Blocked earlier"

        await windowState.sendMessage("Hello", replyingTo: windowState.replyingTo)
        await windowState.confirmPlaintextAndSend()

        #expect(windowState.lastSendError == "Earlier failure")
        #expect(windowState.blockedSendBody == "Blocked earlier")
        let stored = try await fixture.store.fetchConversations(for: fixture.accountID).first { $0.id == fixture.conversationID }
        #expect(stored?.encryptionEnabled == true)
        let sent = await session.transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
        #expect(!sent.contains { $0.contains("<body") })
    }

    /// The room puts the user out while the message is on its way, and its send then fails.
    @Test func `a send the room interrupts puts the body back ahead of what was typed meanwhile and drops the earlier send error`() async throws {
        let (fixture, session) = try await Self.joinedRoomTab()
        let windowState = fixture.windowState
        windowState.lastSendError = "Earlier failure"
        windowState.blockedSendBody = "Blocked earlier"
        await session.transport.blockSends { $0.hasPrefix("<message") && $0.contains("Hello") }

        let send = Task { await windowState.sendMessage("Hello", replyingTo: windowState.replyingTo) }
        await session.transport.waitForBlockedSend()
        windowState.draftText = "More"
        await session.transport.simulateReceive(
            "<presence from='room@conference.example.com/nick' type='unavailable'><x xmlns='http://jabber.org/protocol/muc#user'>"
                + "<item affiliation='none' role='none'/><status code='110'/><status code='307'/></x></presence>"
        )
        try await eventually { windowState.blocksRoomSend }
        await session.transport.failBlockedSends(with: XMPPClientError.notConnected)
        await send.value

        #expect(windowState.draftText == "Hello\nMore")
        #expect(windowState.lastSendError == nil)
        #expect(windowState.blockedSendBody == nil)
    }

    @Test func `files queued in a room the user is not in stay queued`() async throws {
        let (fixture, _) = try await Self.connectedRoomTab("room@conference.example.com", type: .groupchat)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try Data("queued".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        fixture.windowState.addAttachment(url: file)

        await fixture.windowState.sendAttachments()

        #expect(fixture.windowState.pendingAttachments.map(\.url) == [file])
    }

    @Test func `clearSendError resets lastSendError`() async throws {
        let fixture = try await ChatWindowFixture.make()
        fixture.windowState.lastSendError = "Send failed: invalid JID"
        try #require(fixture.windowState.lastSendError != nil)

        fixture.windowState.clearSendError()

        #expect(fixture.windowState.lastSendError == nil)
    }

    /// Only a chat with encryption on tells that this Mac's setup is incomplete or refused, and not where it was dismissed.
    @Test func `the encryption setup notice shows in an encrypted chat while setup is incomplete`() async throws {
        let fixture = try await ChatWindowFixture.make()
        fixture.environment.omemoService.receiveSetupEvent(.omemoSetupChanged(.incomplete), accountID: fixture.accountID)
        #expect(fixture.windowState.omemoSetupProblem == nil)

        try await fixture.store.updateConversation(fixture.conversationID) { $0.encryptionEnabled = true }
        try await fixture.environment.chatService.loadConversations(for: fixture.accountID)
        #expect(fixture.windowState.omemoSetupProblem == .incomplete)

        fixture.windowState.dismissOMEMOSetupProblem()
        #expect(fixture.windowState.omemoSetupProblem == nil)
        fixture.environment.omemoService.receiveSetupEvent(.omemoSetupChanged(.refused(.forbidden)), accountID: fixture.accountID)
        #expect(fixture.windowState.omemoSetupProblem == .refused)
        // Not connected, so Try Again is off.
        #expect(!fixture.windowState.canRetryOMEMOSetup)
    }

    /// Try Again is on while the chat's account is connected, and off while a retry runs.
    @Test func `Try Again for the encryption setup is available while connected and no retry runs`() async throws {
        let transport = MockTransport()
        let fixture = try await ChatWindowFixture.make(clientFactory: MockXMPPClientFactory(transport: transport, modules: [ChatModule()]))
        let session = MockServerSession(transport: transport)
        try await session.connect(fixture.environment, accountID: fixture.accountID)
        #expect(fixture.windowState.canRetryOMEMOSetup)
        #expect(!fixture.windowState.isRetryingOMEMOSetup)

        fixture.environment.omemoService.retryingSetupAccounts.insert(fixture.accountID)

        #expect(fixture.windowState.isRetryingOMEMOSetup)
        #expect(!fixture.windowState.canRetryOMEMOSetup)
    }

    /// A connected chat tab whose contact asked for unencrypted messages while the chat's encryption is on.
    static func tabBlockedByPlaintextRequest() async throws -> (ChatWindowFixture, MockServerSession) {
        let transport = MockTransport()
        let fixture = try await ChatWindowFixture.make(clientFactory: MockXMPPClientFactory(transport: transport, modules: [ChatModule()]))
        let session = MockServerSession(transport: transport)
        try await session.connect(fixture.environment, accountID: fixture.accountID)
        let requester = Self.jidString
        try await fixture.store.updateConversation(fixture.conversationID) {
            $0.encryptionEnabled = true
            $0.plaintextRequest = PlaintextRequest(requester: requester, reason: nil, isConfirmed: false)
        }
        // The service holds the request as it does once one is recorded, so the tab reads it too.
        try await fixture.environment.chatService.loadConversations(for: fixture.accountID)
        return (fixture, session)
    }

    @Test func `a send blocked by a request for unencrypted messages keeps its text, and Send Unencrypted sends it once`() async throws {
        let (fixture, session) = try await Self.tabBlockedByPlaintextRequest()
        // The composer empties itself before it sends.
        fixture.windowState.draftText = ""

        await fixture.windowState.sendMessage("Hello", replyingTo: fixture.windowState.replyingTo)

        #expect(fixture.windowState.plaintextRequest?.requester == Self.jidString)
        #expect(fixture.windowState.offersSendUnencrypted)
        #expect(fixture.windowState.lastSendError == nil)
        #expect(fixture.windowState.blockedSendBody == "Hello")

        await fixture.windowState.confirmPlaintextAndSend()

        let sent = try await session.next("<body>")
        #expect(sent.contains("<body>Hello</body>") && !sent.contains("<encrypted"))
        let bodies = await session.transport.sentBytes.filter { String(decoding: $0, as: UTF8.self).contains("<body>Hello</body>") }
        #expect(bodies.count == 1)
        #expect(fixture.windowState.plaintextRequest == nil)
        #expect(fixture.windowState.blockedSendBody == nil)
        #expect(try await fixture.store.fetchConversations(for: fixture.accountID).first?.encryptionEnabled == false)
    }

    @Test func `a send that fails for another reason hides an earlier blocked send's banner`() async throws {
        let (fixture, _) = try await Self.tabBlockedByPlaintextRequest()
        let windowState = fixture.windowState
        await windowState.sendMessage("Blocked", replyingTo: windowState.replyingTo)
        try #require(windowState.offersSendUnencrypted)
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)

        await windowState.sendMessage("Second", replyingTo: windowState.replyingTo)

        #expect(windowState.lastSendError != nil)
        #expect(windowState.plaintextRequest == nil)
        #expect(!windowState.offersSendUnencrypted)
        #expect(windowState.draftText == "Second\nBlocked")
    }

    /// The correction of an encrypted message stays encrypted with encryption off, so it cannot be sent unencrypted.
    @Test func `a blocked edit says why under its bubble, offers no Send Unencrypted and stays open`() async throws {
        let (fixture, _) = try await Self.tabBlockedByPlaintextRequest()
        let own = await Self.ownMessage(in: fixture)
        fixture.windowState.startEdit(of: own)
        fixture.windowState.editText = "Fixed"

        await fixture.windowState.saveEdit()

        #expect(fixture.windowState.editError != nil)
        #expect(fixture.windowState.plaintextRequest == nil)
        #expect(!fixture.windowState.offersSendUnencrypted)
        #expect(fixture.windowState.editingMessage?.id == own.id)
        #expect(fixture.windowState.editText == "Fixed")
    }

    @Test func `pressing Send Unencrypted again before encryption is off sends the text once`() async throws {
        let (fixture, session) = try await Self.tabBlockedByPlaintextRequest()
        let windowState = fixture.windowState
        await windowState.sendMessage("Hello", replyingTo: windowState.replyingTo)
        try #require(windowState.offersSendUnencrypted)
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await fixture.store.installConversationWriteGate(entered: entered, release: release)

        // The second press runs while the first is held at storing the switch-off.
        let first = Task { await windowState.confirmPlaintextAndSend() }
        await entered.wait()
        await windowState.confirmPlaintextAndSend()
        await release.signal()
        await first.value

        _ = try await session.next("<body>")
        let bodies = await session.transport.sentBytes.filter { String(decoding: $0, as: UTF8.self).contains("<body>Hello</body>") }
        #expect(bodies.count == 1)
    }

    @Test func `Send Unencrypted sends the blocked text as a new message, not as the edit started since`() async throws {
        let (fixture, session) = try await Self.tabBlockedByPlaintextRequest()
        let windowState = fixture.windowState
        let own = await Self.ownMessage(in: fixture)
        await windowState.sendMessage("Hello", replyingTo: windowState.replyingTo)
        try #require(windowState.offersSendUnencrypted)

        windowState.startEdit(of: own)
        await windowState.confirmPlaintextAndSend()

        let sent = try await session.next("<body>Hello</body>")
        #expect(!sent.contains("<replace") && !sent.contains("<encrypted"))
        #expect(windowState.editingMessage?.id == own.id)
    }

    @Test func `Send Unencrypted sends the blocked text without the reply started since`() async throws {
        let (fixture, session) = try await Self.tabBlockedByPlaintextRequest()
        let windowState = fixture.windowState
        await windowState.sendMessage("Hello", replyingTo: windowState.replyingTo)
        try #require(windowState.offersSendUnencrypted)
        let question = ChatMessage(
            id: UUID(), conversationID: fixture.conversationID, stanzaID: "question", fromJID: Self.jidString, body: "Lunch?",
            timestamp: Date(), isOutgoing: false, isDelivered: true, isEdited: false, type: "chat"
        )

        windowState.startReply(to: question)
        await windowState.confirmPlaintextAndSend()

        let sent = try await session.next("<body>Hello</body>")
        #expect(!sent.contains("<reply"))
        #expect(windowState.replyingTo?.id == question.id)
    }

    /// A message from the contact, sent with `stanzaID`, to reply to.
    static func contactMessage(_ stanzaID: String, in fixture: ChatWindowFixture) -> ChatMessage {
        ChatMessage(
            id: UUID(), conversationID: fixture.conversationID, stanzaID: stanzaID, fromJID: jidString, body: "Lunch?",
            timestamp: Date(), isOutgoing: false, isDelivered: true, isEdited: false, type: "chat"
        )
    }

    @Test func `Send Unencrypted sends a blocked reply as that reply and empties the composer`() async throws {
        let (fixture, session) = try await Self.tabBlockedByPlaintextRequest()
        let windowState = fixture.windowState
        windowState.startReply(to: Self.contactMessage("a", in: fixture))
        await windowState.sendMessage("Hello", replyingTo: windowState.replyingTo)
        try #require(windowState.offersSendUnencrypted)
        #expect(windowState.draftText == "Hello")

        await windowState.confirmPlaintextAndSend()

        let sent = try await session.next("<reply")
        #expect(sent.contains("<reply xmlns=\"urn:xmpp:reply:0\" id=\"a\"") && !sent.contains("<encrypted"))
        #expect(windowState.draftText.isEmpty)
        #expect(windowState.replyingTo == nil)
    }

    /// Sends `body` while the send is held at reading the conversation, and does `meanwhile` during it.
    private static func send(_ body: String, in fixture: ChatWindowFixture, meanwhile: () -> Void) async {
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await fixture.store.installFetchConversationsGate(entered: entered, release: release)
        let send = Task { await fixture.windowState.sendMessage(body, replyingTo: fixture.windowState.replyingTo) }
        await entered.wait()
        meanwhile()
        await release.signal()
        await send.value
    }

    @Test func `a blocked text goes back ahead of what was typed during the send, and Send Unencrypted leaves only that`() async throws {
        let (fixture, session) = try await Self.tabBlockedByPlaintextRequest()
        let windowState = fixture.windowState
        await Self.send("Hello", in: fixture) { fixture.windowState.draftText = "More" }
        try #require(windowState.offersSendUnencrypted)
        #expect(windowState.draftText == "Hello\nMore")

        await windowState.confirmPlaintextAndSend()

        let sent = try await session.next("<body>Hello</body>")
        #expect(!sent.contains("<encrypted"))
        #expect(windowState.draftText == "More")
    }

    @Test func `Send Unencrypted leaves a draft the user changed since the blocked text came back`() async throws {
        let (fixture, session) = try await Self.tabBlockedByPlaintextRequest()
        let windowState = fixture.windowState
        await windowState.sendMessage("Hello", replyingTo: windowState.replyingTo)
        try #require(windowState.offersSendUnencrypted)
        windowState.draftText = "Hello there"

        await windowState.confirmPlaintextAndSend()

        _ = try await session.next("<body>Hello</body>")
        #expect(windowState.draftText == "Hello there")
    }

    @Test func `a text that fails to send goes back ahead of what was typed during the send`() async throws {
        let fixture = try await ChatWindowFixture.make()
        await Self.send("Hello", in: fixture) { fixture.windowState.draftText = "More" }

        try #require(fixture.windowState.lastSendError != nil)
        #expect(fixture.windowState.draftText == "Hello\nMore")
    }

    @Test func `a body the room refused goes back into an empty composer as it was, and an empty one changes nothing`() async throws {
        let fixture = try await ChatWindowFixture.make()
        let windowState = fixture.windowState

        windowState.keepUnsentRoomMessage("Hello")
        #expect(windowState.draftText == "Hello")
        // A send of files only has no text to keep.
        windowState.keepUnsentRoomMessage("")
        #expect(windowState.draftText == "Hello")
    }

    @Test func `Send Unencrypted replies to what the blocked send replied to, not to a reply chosen while it was sent`() async throws {
        let (fixture, session) = try await Self.tabBlockedByPlaintextRequest()
        let windowState = fixture.windowState
        windowState.startReply(to: Self.contactMessage("a", in: fixture))

        // The send is held at reading the conversation, before the contact's request refuses it.
        await Self.send("Hello", in: fixture) { windowState.startReply(to: Self.contactMessage("b", in: fixture)) }
        try #require(windowState.offersSendUnencrypted)
        await windowState.confirmPlaintextAndSend()

        let sent = try await session.next("<reply")
        #expect(sent.contains("<reply xmlns=\"urn:xmpp:reply:0\" id=\"a\""))
    }

    @Test func `Send Unencrypted clears a draft that matches the sent text, and leaves an edit started since open`() async throws {
        let (fixture, session) = try await Self.tabBlockedByPlaintextRequest()
        let windowState = fixture.windowState
        let own = await Self.ownMessage(in: fixture)
        await windowState.sendMessage("Hello", replyingTo: windowState.replyingTo)
        try #require(windowState.offersSendUnencrypted)
        windowState.startEdit(of: own)

        await windowState.confirmPlaintextAndSend()

        _ = try await session.next("<body>Hello</body>")
        #expect(windowState.draftText.isEmpty)
        #expect(windowState.editingMessage?.id == own.id)
    }

    @Test func `files stay queued while a request for unencrypted messages blocks sends, without Send Unencrypted`() async throws {
        let (fixture, _) = try await Self.tabBlockedByPlaintextRequest()
        let windowState = fixture.windowState
        try #require(windowState.liveConversation?.plaintextRequest != nil)
        // An upload would fail to read the missing file and say so as a send error.
        windowState.addAttachment(url: URL(fileURLWithPath: "/nonexistent/notes.txt"))

        await windowState.sendAttachments()

        #expect(windowState.plaintextRequest?.requester == Self.jidString)
        #expect(!windowState.offersSendUnencrypted)
        #expect(windowState.lastSendError == nil)
        #expect(windowState.pendingAttachments.count == 1)
    }

    @Test func `roomSubject reflects a live service-side change, not the stale load-time copy`() async throws {
        let store = MockPersistenceStore()
        let transcripts = MockTranscriptStore()
        let roomJIDString = "room@conference.example.com"
        let roomJID = try #require(BareJID.parse(roomJIDString))
        let aliceJID = try #require(BareJID.parse("alice@example.com"))
        let account = Account(id: UUID(), jid: aliceJID, isEnabled: true, connectOnLaunch: false, createdAt: Date())
        await store.addAccount(account)
        await store.addConversation(Conversation(
            id: UUID(),
            accountID: account.id,
            jid: roomJID,
            type: .groupchat,
            isMuted: false,
            unreadCount: 0,
            createdAt: Date()
        ))

        let environment = AppEnvironment(store: store, transcripts: transcripts, credentialStore: NullCredentialStore())
        try await environment.accountService.loadAccounts()
        let windowState = ChatWindowState(jidString: roomJIDString, accountID: account.id, environment: environment, reactionSuggestions: ReactionSuggestions(defaults: preferences.defaults))
        await windowState.load()
        #expect(windowState.roomSubject == nil)

        // A server-driven subject change updates the service's published cache.
        await environment.chatService.handleEvent(
            .roomSubjectChanged(room: roomJID, subject: "Daily standup", setter: nil),
            accountID: account.id
        )

        // roomSubject must read the live cache, while the frozen load-time copy stays nil.
        #expect(windowState.roomSubject == "Daily standup")
        #expect(windowState.conversation?.roomSubject == nil)
    }

    @Test func `displayName reflects a live service-side change, not the stale load-time copy`() async throws {
        let store = MockPersistenceStore()
        let transcripts = MockTranscriptStore()
        let roomJIDString = "room@conference.example.com"
        let roomJID = try #require(BareJID.parse(roomJIDString))
        let aliceJID = try #require(BareJID.parse("alice@example.com"))
        let account = Account(id: UUID(), jid: aliceJID, isEnabled: true, connectOnLaunch: false, createdAt: Date())
        await store.addAccount(account)
        let seeded = Conversation(
            id: UUID(),
            accountID: account.id,
            jid: roomJID,
            type: .groupchat,
            displayName: "Old Room Name",
            isMuted: false,
            unreadCount: 0,
            createdAt: Date()
        )
        await store.addConversation(seeded)

        let environment = AppEnvironment(store: store, transcripts: transcripts, credentialStore: NullCredentialStore())
        try await environment.accountService.loadAccounts()
        let windowState = ChatWindowState(jidString: roomJIDString, accountID: account.id, environment: environment, reactionSuggestions: ReactionSuggestions(defaults: preferences.defaults))
        await windowState.load()
        #expect(windowState.displayName == "Old Room Name")

        // A server-driven rename lands in the store; republishing refreshes the live cache.
        var renamed = seeded
        renamed.displayName = "New Room Name"
        try await store.upsertConversation(renamed)
        try await environment.chatService.loadConversations(for: account.id)

        // displayName must read the live cache, while the frozen load-time copy stays stale.
        #expect(windowState.displayName == "New Room Name")
        #expect(windowState.conversation?.displayName == "Old Room Name")
    }

    @Test func `myRoomRole resolves from the live roomNickname, not the stale load-time copy`() async throws {
        let store = MockPersistenceStore()
        let transcripts = MockTranscriptStore()
        let roomJIDString = "room@conference.example.com"
        let roomJID = try #require(BareJID.parse(roomJIDString))
        let aliceJID = try #require(BareJID.parse("alice@example.com"))
        let account = Account(id: UUID(), jid: aliceJID, isEnabled: true, connectOnLaunch: false, createdAt: Date())
        await store.addAccount(account)
        await store.addConversation(Conversation(
            id: UUID(),
            accountID: account.id,
            jid: roomJID,
            type: .groupchat,
            isMuted: false,
            unreadCount: 0,
            roomNickname: "me",
            createdAt: Date()
        ))

        let environment = AppEnvironment(store: store, transcripts: transcripts, credentialStore: NullCredentialStore())
        try await environment.accountService.loadAccounts()

        // Seed occupancy so "me" is a known moderator, then load so liveConversation resolves.
        await environment.chatService.handleEvent(
            .roomJoined(
                room: roomJID,
                occupancy: RoomOccupancy(
                    nickname: "me",
                    occupants: [RoomOccupant(nickname: "me", affiliation: .owner, role: .moderator)],
                    subject: nil
                ),
                isNewlyCreated: false
            ),
            accountID: account.id
        )
        let windowState = ChatWindowState(jidString: roomJIDString, accountID: account.id, environment: environment, reactionSuggestions: ReactionSuggestions(defaults: preferences.defaults))
        await windowState.load()
        #expect(windowState.myRoomRole == .moderator)

        // A self-nick change renames the participant and spawns a deferred update of the
        // live conversation's roomNickname; the frozen load-time copy is untouched.
        await environment.chatService.handleEvent(
            .roomOccupantNickChanged(
                room: roomJID, oldNickname: "me",
                occupant: RoomOccupant(nickname: "me2", affiliation: .owner, role: .moderator), isSelf: true
            ),
            accountID: account.id
        )
        let pending = environment.chatService.takePendingTasks()
        #expect(!pending.isEmpty)
        for task in pending {
            await task.value
        }

        // The live path resolves the renamed "me2" to its participant; a regression reading
        // the frozen "me" would match no participant and yield nil.
        #expect(windowState.myRoomRole == .moderator)
        #expect(windowState.conversation?.roomNickname == "me")
    }

    @Test func `displayName retains the last-known value after the conversation leaves openConversations`() async throws {
        let store = MockPersistenceStore()
        let transcripts = MockTranscriptStore()
        let roomJIDString = "room@conference.example.com"
        let roomJID = try #require(BareJID.parse(roomJIDString))
        let aliceJID = try #require(BareJID.parse("alice@example.com"))
        let account = Account(id: UUID(), jid: aliceJID, isEnabled: true, connectOnLaunch: false, createdAt: Date())
        await store.addAccount(account)
        let seeded = Conversation(
            id: UUID(),
            accountID: account.id,
            jid: roomJID,
            type: .groupchat,
            displayName: "Room Name",
            isMuted: false,
            unreadCount: 0,
            roomSubject: "Daily standup",
            createdAt: Date()
        )
        await store.addConversation(seeded)

        let environment = AppEnvironment(store: store, transcripts: transcripts, credentialStore: NullCredentialStore())
        try await environment.accountService.loadAccounts()
        let windowState = ChatWindowState(jidString: roomJIDString, accountID: account.id, environment: environment, reactionSuggestions: ReactionSuggestions(defaults: preferences.defaults))
        await windowState.load()
        #expect(windowState.displayName == "Room Name")
        #expect(windowState.roomSubject == "Daily standup")

        // Evict the conversation from the live cache; the frozen value-type copy is untouched.
        try await store.deleteConversation(seeded.id)
        try await environment.chatService.loadConversations(for: account.id)

        // displayName falls back to the frozen copy, while roomSubject (no fallback) goes nil.
        #expect(windowState.displayName == "Room Name")
        #expect(windowState.roomSubject == nil)
    }

    // MARK: - Attachments

    private static func incomingTransfer(
        from peer: String, accountID: UUID, state: FileTransferService.TransferState = .transferring(progress: 0.5),
        direction: FileTransferService.TransferDirection = .incoming
    ) -> FileTransferService.ActiveTransfer {
        .init(
            id: UUID(), accountID: accountID, fileName: "photo.png", fileSize: 3,
            state: state, method: .jingle, direction: direction, sid: UUID().uuidString, peerJIDString: peer
        )
    }

    @Test func `queued files go the way that was chosen, and a new batch starts with upload again`() async throws {
        let fixture = try await ChatWindowFixture.make()
        let windowState = fixture.windowState
        try await withTemporaryDirectory { directory in
            let fileURL = directory.appendingPathComponent("notes.txt")
            try "hello".write(to: fileURL, atomically: true, encoding: .utf8)

            // Upload, the choice every batch starts with: this account is not connected, so the file's bubble says so,
            // the composer does not, and nothing is stored.
            windowState.addAttachment(url: fileURL)
            #expect(!windowState.sendsAttachmentsDirectly)
            await windowState.sendAttachments()
            #expect(windowState.lastSendError == nil)
            let upload = try #require(windowState.sendingTransfers.first)
            guard case let .failed(reason) = upload.state else {
                Issue.record("Expected a failed upload, got \(upload.state)")
                return
            }
            #expect(reason == FileTransferService.FileTransferError.noClient.localizedDescription)
            #expect(await fixture.transcripts.messages.isEmpty)
            fixture.environment.fileTransferService.removeUpload(id: upload.id)

            // Directly: the file gets its row, which carries the reason once no device turns out to take it.
            windowState.addAttachment(url: fileURL)
            windowState.sendsAttachmentsDirectly = true
            windowState.addAttachment(url: fileURL)
            #expect(windowState.sendsAttachmentsDirectly)
            await windowState.sendAttachments()
            #expect(windowState.lastSendError == nil)
            let rows = await fixture.transcripts.messages
            #expect(rows.count == 2)
            #expect(rows.allSatisfy { $0.isOutgoing && $0.attachments.first?.localFileURL == fileURL })
            try await eventually { fixture.environment.fileTransferService.activeTransfers.allSatisfy { transfer in
                if case .failed = transfer.state { true } else { false }
            } }

            windowState.addAttachment(url: fileURL)
            #expect(!windowState.sendsAttachmentsDirectly)
        }
    }

    @Test func `a direct send that cannot start says so in the composer`() async throws {
        let fixture = try await ChatWindowFixture.make()
        let windowState = fixture.windowState
        windowState.addAttachment(url: URL(fileURLWithPath: "/nonexistent/notes.txt"))
        windowState.sendsAttachmentsDirectly = true

        await windowState.sendAttachments()

        #expect(windowState.lastSendError?.hasPrefix("Could not read the file") == true)
        #expect(await fixture.transcripts.messages.isEmpty)
    }

    @Test func `only files the chat's own contact is sending right now get a receiving row`() async throws {
        let fixture = try await ChatWindowFixture.make()
        let service = fixture.environment.fileTransferService
        let receiving = Self.incomingTransfer(from: Self.jidString, accountID: fixture.accountID)
        service.registerTransferForTesting(receiving)
        service.registerTransferForTesting(Self.incomingTransfer(from: "carol@example.com", accountID: fixture.accountID))
        service.registerTransferForTesting(Self.incomingTransfer(from: Self.jidString, accountID: UUID()))
        service.registerTransferForTesting(Self.incomingTransfer(from: Self.jidString, accountID: fixture.accountID, state: .awaitingAcceptance))
        service.registerTransferForTesting(Self.incomingTransfer(from: Self.jidString, accountID: fixture.accountID, direction: .outgoing))

        #expect(fixture.windowState.receivingTransfers.map(\.id) == [receiving.id])
    }

    @Test func `a chat's uploads are the ones of its own conversation, not of another at the same address`() async throws {
        let fixture = try await ChatWindowFixture.make(jidString: "room@conference.example.com", type: .groupchat)
        let service = fixture.environment.fileTransferService
        let ownConversation = try #require(fixture.windowState.conversation)
        var privateChat = ownConversation
        privateChat.id = UUID()
        try withTemporaryDirectory { directory in
            let fileURL = directory.appendingPathComponent("notes.txt")
            try "hello".write(to: fileURL, atomically: true, encoding: .utf8)

            let own = try service.queueUpload(url: fileURL, in: ownConversation, accountID: fixture.accountID)
            _ = try service.queueUpload(url: fileURL, in: privateChat, accountID: fixture.accountID)

            #expect(fixture.windowState.sendingTransfers.map(\.id) == [own])
        }
    }

    /// The stored outcome outranks a running transfer in the bubble, so the loaded copy must lose its failure at once:
    /// a refresh reads only the newest messages again, so an older one keeps the copy it was loaded with.
    @Test func `Retry on a failed direct send clears the loaded failure and starts the attempt in its bubble`() async throws {
        let fixture = try await ChatWindowFixture.make(loads: false)
        let start = Date(timeIntervalSinceNow: -3600)
        var failed = ChatMessage(
            id: UUID(), conversationID: fixture.conversationID, fromJID: Self.jidString, body: "", timestamp: start,
            isOutgoing: true, isDelivered: false, isEdited: false, type: "chat",
            attachments: [.locallySaved(id: UUID(), fileURL: URL(fileURLWithPath: "/tmp/notes.txt"))]
        )
        failed.errorText = "The contact declined the transfer"
        try await fixture.transcripts.appendMessage(failed)
        let newer = (1 ... MessageWindow.refreshDepth + 10).map { offset in
            ChatMessage(
                id: UUID(), conversationID: fixture.conversationID, fromJID: Self.jidString, body: "text",
                timestamp: start.addingTimeInterval(TimeInterval(offset)), isOutgoing: false, isDelivered: true, isEdited: false, type: "chat"
            )
        }
        try await fixture.transcripts.appendMessages(newer)
        await fixture.windowState.load()
        // Scrolled up, a refresh keeps the older pages.
        let list = StandInTranscriptList(attachedTo: fixture.windowState.scroller)
        list.arrive(at: .reading(id: UUID(), offset: 40))
        for _ in 0 ..< 10 where !fixture.windowState.messages.contains(where: { $0.id == failed.id }) {
            await fixture.windowState.loadOlderMessages()
        }
        try #require(fixture.windowState.messages.first { $0.id == failed.id }?.errorText != nil)

        await fixture.windowState.retryTransfer(id: failed.id)
        try await eventually {
            await fixture.transcripts.amendments.contains { $0.amendment.targetMessageID == failed.id && $0.amendment.errorText == nil }
        }
        await fixture.windowState.refreshMessages()

        let retried = try #require(fixture.windowState.messages.first { $0.id == failed.id })
        #expect(retried.errorText == nil)
        #expect(fixture.environment.fileTransferService.activeTransfers.contains { $0.id == failed.id })
    }

    @Test func `a room gets no receiving row for a file one of its occupants is sending`() async throws {
        let roomJIDString = "room@conference.example.com"
        let fixture = try await ChatWindowFixture.make(jidString: roomJIDString, type: .groupchat)
        // Armed: the tab is the room's own chat.
        try #require(fixture.windowState.conversation?.type == .groupchat)
        // An occupant's bare JID is the room's.
        fixture.environment.fileTransferService.registerTransferForTesting(
            Self.incomingTransfer(from: roomJIDString, accountID: fixture.accountID)
        )

        #expect(fixture.windowState.receivingTransfers.isEmpty)
    }

    @Test func `the note that files are not encrypted follows a switch made while the chat is open`() async throws {
        let fixture = try await ChatWindowFixture.make()
        let conversationID = try #require(fixture.windowState.conversation?.id)
        #expect(!fixture.windowState.sendsFilesUnencryptedInEncryptedChat)

        // Encryption is switched on after the tab loaded its own copy of the chat.
        try await fixture.environment.chatService.setEncryptionEnabled(true, for: conversationID, accountID: fixture.accountID)

        #expect(fixture.windowState.sendsFilesUnencryptedInEncryptedChat)
    }

    // MARK: - Notes

    @Test func `a chat's timeline notes are loaded with its messages`() async throws {
        let fixture = try await ChatWindowFixture.make()
        let conversationID = try #require(fixture.windowState.conversation?.id)
        let note = TimelineNote(conversationID: conversationID, kind: .encryptionEnabledByContact)
        try await fixture.transcripts.appendNote(note)

        await fixture.windowState.refreshMessages()

        #expect(fixture.windowState.notes == [note])
        #expect(fixture.windowState.timelineItems.map(\.id) == [note.id])
    }

    @Test func `opening a chat loads the notes from its oldest loaded message on`() async throws {
        let fixture = try await ChatWindowFixture.make()
        let conversationID = try #require(fixture.windowState.conversation?.id)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let earlier = TimelineNote(conversationID: conversationID, timestamp: start.addingTimeInterval(-10), kind: .encryptionEnabledByContact)
        let later = TimelineNote(conversationID: conversationID, timestamp: start.addingTimeInterval(10), kind: .encryptionEnabledByContact)
        try await fixture.transcripts.appendNote(earlier)
        try await fixture.transcripts.appendNote(later)
        await fixture.transcripts.addMessage(ChatMessage(
            id: UUID(), conversationID: conversationID, stanzaID: "m1", fromJID: Self.jidString, body: "hi",
            timestamp: start, isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
        ))

        let opened = ChatWindowState(jidString: Self.jidString, accountID: fixture.accountID, environment: fixture.environment, reactionSuggestions: ReactionSuggestions(defaults: preferences.defaults))
        await opened.load()

        // A note older than everything loaded belongs with the older messages, which are not on screen yet.
        #expect(opened.notes == [later])
    }

    // MARK: - Link Previews

    @Test func `a link preview that arrives after the messages loaded redraws its bubble`() async throws {
        let fixture = try await ChatWindowFixture.make(linkPreviewFetcher: CountingLinkPreviewFetcher())
        let message = ChatMessage(
            id: UUID(), conversationID: fixture.conversationID, stanzaID: "m1", fromJID: Self.jidString, body: "https://example.com/page",
            timestamp: Date(), isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
        )
        await fixture.transcripts.addMessage(message)

        let redrawn = Mutex(false)
        withObservationTracking {
            _ = fixture.windowState.linkPreview(for: message)
        } onChange: {
            redrawn.withLock { $0 = true }
        }
        // Nothing is stored for the link, so the message is published without a preview and one is fetched.
        await fixture.windowState.refreshMessages()
        try await eventually { redrawn.withLock { $0 } }

        #expect(fixture.windowState.linkPreview(for: message)?.title == "Counted Title")
    }
}
