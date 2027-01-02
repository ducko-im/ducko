import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// An encrypted stanza of `type` from `from` with message id `id`, as `OMEMOModule` hands it on. `serverID` adds the
/// account archive's stamp, and `senderDeviceID` a header that names the sending device and holds no keys.
func makeEncryptedStanza(
    from: JID, id: String?, serverID: String? = nil, type: XMPPMessage.MessageType = .chat, senderDeviceID: UInt32? = nil
) -> XMPPMessage {
    var message = XMPPMessage(type: type, id: id)
    message.from = from
    var encrypted = DuckoXMPP.XMLElement(name: "encrypted", namespace: XMPPNamespaces.omemo)
    if let senderDeviceID {
        encrypted.addChild(DuckoXMPP.XMLElement(name: "header", attributes: ["sid": "\(senderDeviceID)"]))
    }
    encrypted.addChild(DuckoXMPP.XMLElement(name: "payload"))
    message.element.addChild(encrypted)
    if let serverID {
        message.element.addChild(DuckoXMPP.XMLElement(
            name: "stanza-id", namespace: XMPPNamespaces.stanzaID, attributes: ["id": serverID, "by": testJIDString]
        ))
    }
    return message
}

/// The event `OMEMOModule` reports for `stanza`: decrypted to a message with `body` and `elements` from the sender's
/// device `senderDeviceID`, else undecryptable for `reason`, sent by `roomAuthor` in a room or a room's private chat.
func encryptedMessageEvent(
    _ stanza: XMPPMessage, body: String?, elements: [DuckoXMPP.XMLElement] = [], senderDeviceID: UInt32 = 1,
    reason: OMEMOUndecryptableReason = .decryptionFailed, roomAuthor: RoomAuthorIdentity? = nil
) -> XMPPEvent {
    .omemoEncryptedMessageReceived(
        message: stanza, outcome: encryptedOutcome(of: stanza, body: body, elements: elements, senderDeviceID: senderDeviceID, reason: reason),
        roomAuthor: roomAuthor
    )
}

/// What `OMEMOModule` reads `stanza` as. A decrypted message names the stanza's sender, or the account when it names
/// none, as whose session read it.
func encryptedOutcome(
    of stanza: XMPPMessage, body: String?, elements: [DuckoXMPP.XMLElement] = [], sentTime: String? = nil, senderDeviceID: UInt32 = 1,
    reason: OMEMOUndecryptableReason = .decryptionFailed
) -> OMEMOReceiveOutcome {
    guard let body else { return .undecryptable(reason) }
    var element = DuckoXMPP.XMLElement(name: "message", attributes: stanza.element.attributes)
    element.setChildText(named: "body", to: body)
    for child in elements {
        element.addChild(child)
    }
    let sender = stanza.from?.bareJID ?? BareJID.parse(testJIDString)!
    return .decrypted(OMEMODecryptedMessage(message: XMPPMessage(element: element), sentTime: sentTime, senderJID: sender, senderDeviceID: senderDeviceID))
}

private let peer = BareJID(localPart: "peer", domainPart: "example.com")!

/// A live encrypted message is stored once, whatever copies of it arrive, and a stored undecryptable copy takes its
/// text.
@MainActor
struct ChatServiceEncryptedIngestTests {
    private let store = MockPersistenceStore()
    private let transcripts = MockTranscriptStore()
    /// Held here, since the services hold it weakly.
    private let accountService: AccountService
    private let chatService: ChatService
    private let service: OMEMOService
    private let accountID: UUID
    private let conversation: Conversation
    private let notified = Counter()

    final class Counter {
        var calls = 0
        var lastMessage: ChatMessage?
    }

    init() async throws {
        let account = try Account(id: UUID(), jid: #require(BareJID.parse(testJIDString)), isEnabled: true, connectOnLaunch: false, createdAt: Date())
        await store.addAccount(account)
        let conversation = Conversation(
            id: UUID(), accountID: account.id, jid: peer, type: .chat,
            isMuted: false, unreadCount: 0, encryptionEnabled: false, createdAt: Date()
        )
        await store.addConversation(conversation)
        self.accountService = makeAccountService(store: store)
        try await accountService.loadAccounts()
        self.chatService = ChatService(store: store, transcripts: transcripts, filterPipeline: MessageFilterPipeline())
        chatService.featureSource = FixedFeatureSource.archiving()
        chatService.setAccountService(accountService)
        self.service = OMEMOService(omemoStore: MockOMEMOStore(), trustOnFirstUse: { true })
        service.setAccountService(accountService)
        service.setChatService(chatService)
        chatService.setOMEMOService(service)
        let notified = notified
        chatService.onIncomingMessage = { message, _ in
            notified.calls += 1
            notified.lastMessage = message
        }
        self.accountID = account.id
        self.conversation = conversation
    }

    private func receive(
        _ stanza: XMPPMessage, body: String?, elements: [DuckoXMPP.XMLElement] = [], roomAuthor: RoomAuthorIdentity? = nil
    ) async {
        await chatService.handleEvent(encryptedMessageEvent(stanza, body: body, elements: elements, roomAuthor: roomAuthor), accountID: accountID)
    }

    private func storedConversation() async throws -> Conversation {
        try #require(try await store.fetchConversations(for: accountID).first { $0.id == conversation.id })
    }

    private func undecryptablePlaceholder(stanzaID: String, serverID: String?) -> ChatMessage {
        ChatMessage(
            id: UUID(), conversationID: conversation.id, stanzaID: stanzaID, serverID: serverID, fromJID: peer.description,
            body: "", timestamp: Date(timeIntervalSince1970: 1_772_272_800), isOutgoing: false, isDelivered: false,
            isEdited: false, type: "chat", isEncrypted: true, isUndecryptable: true
        )
    }

    @Test func `A stanza delivered again is stored and announced once`() async throws {
        let stanza = try makeEncryptedStanza(from: .full(#require(FullJID.parse("peer@example.com/phone"))), id: "ducko-1")

        await receive(stanza, body: "hello")
        await receive(stanza, body: "hello")

        #expect(await transcripts.messages.map(\.body) == ["hello"])
        #expect(notified.calls == 1)
        #expect(try await storedConversation().unreadCount == 1)
    }

    @Test func `A copy that fails to decrypt after the message decrypted adds nothing`() async {
        let stanza = makeEncryptedStanza(from: .bare(peer), id: "ducko-1")

        await receive(stanza, body: "hello")
        await receive(stanza, body: nil)

        let messages = await transcripts.messages
        #expect(messages.count == 1)
        #expect(messages.first?.isUndecryptable == false)
        #expect(notified.calls == 1)
    }

    @Test func `The archive's undecryptable copy reads as the message once it decrypts live`() async throws {
        let placeholder = undecryptablePlaceholder(stanzaID: "ducko-2", serverID: "S1")
        await transcripts.addMessage(placeholder)

        await receive(makeEncryptedStanza(from: .bare(peer), id: "ducko-2", serverID: "S1"), body: "hello")

        let messages = try await transcripts.fetchMessages(for: conversation.id, before: nil, limit: 10)
        let message = try #require(messages.first)
        #expect(messages.count == 1)
        #expect(message.id == placeholder.id)
        #expect(message.body == "hello")
        #expect(!message.isUndecryptable)
        #expect(!message.isEdited)
        #expect(notified.calls == 1)
        let stored = try await storedConversation()
        #expect(stored.unreadCount == 1)
        #expect(stored.lastMessagePreview == "hello")
    }

    @Test func `The archive's undecryptable copy that decrypts live stays uncounted before the read position`() async throws {
        await transcripts.addMessage(undecryptablePlaceholder(stanzaID: "ducko-2", serverID: "S1"))
        try await store.updateConversation(conversation.id) { $0.readPosition = ReadPosition(messageID: UUID(), timestamp: Date()) }

        await receive(makeEncryptedStanza(from: .bare(peer), id: "ducko-2", serverID: "S1"), body: "hello")

        #expect(notified.calls == 1)
        #expect(try await storedConversation().unreadCount == 0)
    }

    @Test func `A correction that reached the undecryptable copy first is what the decrypted message announces`() async throws {
        let placeholder = undecryptablePlaceholder(stanzaID: "ducko-2", serverID: "S1")
        await transcripts.addMessage(placeholder)
        try await transcripts.appendAmendment(
            TranscriptAmendment(action: .edit, targetMessageID: placeholder.id, body: "corrected"), conversationID: conversation.id
        )

        await receive(makeEncryptedStanza(from: .bare(peer), id: "ducko-2", serverID: "S1"), body: "hello")

        #expect(notified.lastMessage?.body == "corrected")
        #expect(notified.lastMessage?.isEdited == true)
        #expect(try await storedConversation().lastMessagePreview == "corrected")
    }

    /// What stands next to the payload is outside the encryption, so only the envelope's reply and file count.
    @Test func `A live encrypted reply keeps the message it answers and the file sent with it, from inside the encryption`() async throws {
        func reply(to id: String) -> DuckoXMPP.XMLElement {
            DuckoXMPP.XMLElement(name: "reply", namespace: XMPPNamespaces.messageReply, attributes: ["to": peer.description, "id": id])
        }
        var stanza = makeEncryptedStanza(from: .bare(peer), id: "ducko-6")
        stanza.element.addChild(reply(to: "ducko-4"))
        stanza.element.addChild(ChatService.oobElement(for: Attachment(id: UUID(), url: "https://example.com/injected.jpg")))

        await receive(stanza, body: "yes", elements: [
            reply(to: "ducko-5"), ChatService.oobElement(for: Attachment(id: UUID(), url: "https://example.com/photo.jpg"))
        ])

        let message = try #require(await transcripts.messages.first)
        #expect(message.replyToID == "ducko-5")
        #expect(message.attachments.map(\.url) == ["https://example.com/photo.jpg"])
    }

    @Test func `A room message sent from the user's other device is stored as sent`() async throws {
        let room = try #require(BareJID.parse("room@conference.example.com"))
        await store.addConversation(Conversation(
            id: UUID(), accountID: accountID, jid: room, type: .groupchat, isMuted: false,
            unreadCount: 0, roomNickname: "me", encryptionEnabled: true, createdAt: Date()
        ))

        for nickname in ["me", "other"] {
            // A room without occupant ids tells the user's own messages by the nickname it stored for them.
            try await receive(
                makeEncryptedStanza(from: .full(#require(FullJID.parse("\(room)/\(nickname)"))), id: nickname, type: .groupchat), body: "hi",
                roomAuthor: RoomAuthorIdentity(roomSupportsOccupantIDs: false)
            )
        }

        #expect(await transcripts.messages.map(\.isOutgoing) == [true, false])
        // Read where the user wrote it, so only the other occupant's message is unread.
        let stored = try #require(try await store.fetchConversations(for: accountID).first { $0.jid == room })
        #expect(stored.unreadCount == 1)
    }

    @Test func `A new message reusing an older undecryptable one's id is not written onto it`() async throws {
        let older = undecryptablePlaceholder(stanzaID: "ducko-3", serverID: nil)
        await transcripts.addMessage(older)

        await receive(makeEncryptedStanza(from: .bare(peer), id: "ducko-3"), body: "new")

        let messages = try await transcripts.fetchMessages(for: conversation.id, before: nil, limit: 10)
        #expect(messages.map(\.id) == [older.id])
        #expect(messages.first?.isUndecryptable == true)
        #expect(notified.calls == 0)
    }

    @Test func `A message older than the conversation's last one leaves its preview and still counts as unread`() async throws {
        let later = Date().addingTimeInterval(3600)
        try await store.updateConversation(conversation.id) {
            $0.lastMessageDate = later
            $0.lastMessagePreview = "newer"
        }

        await receive(makeEncryptedStanza(from: .bare(peer), id: "ducko-4"), body: "older")

        let stored = try await storedConversation()
        #expect(stored.lastMessageDate == later)
        #expect(stored.lastMessagePreview == "newer")
        #expect(stored.unreadCount == 1)
    }
}
