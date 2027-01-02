import DuckoTestSupport
import Foundation
import struct os.OSAllocatedUnfairLock
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let contact = BareJID(localPart: "bob", domainPart: "example.com")!
private let room = BareJID(localPart: "room", domainPart: "conference.example.com")!

/// Where encrypted messages land: carbons in the chat with their peer, room messages under the occupant's nickname,
/// and every message that cannot be read as a notice saying why.
@MainActor
struct ChatServiceEncryptedRoutingTests {
    private let store = MockPersistenceStore()
    private let transcripts = MockTranscriptStore()
    /// Held here, since the services hold it weakly.
    private let accountService: AccountService
    private let chatService: ChatService
    private let omemoService: OMEMOService
    private let accountID: UUID
    private let chat: Conversation
    private let roomChat: Conversation

    init() async throws {
        let account = try Account(id: UUID(), jid: #require(BareJID.parse(testJIDString)), isEnabled: true, connectOnLaunch: false, createdAt: Date())
        await store.addAccount(account)
        self.chat = Conversation(
            id: UUID(), accountID: account.id, jid: contact, type: .chat, isMuted: false, unreadCount: 0,
            encryptionEnabled: false, createdAt: Date()
        )
        self.roomChat = Conversation(
            id: UUID(), accountID: account.id, jid: room, type: .groupchat, isMuted: false, unreadCount: 0,
            roomNickname: "me", encryptionEnabled: true, createdAt: Date()
        )
        await store.addConversation(chat)
        await store.addConversation(roomChat)
        self.accountService = makeAccountService(store: store)
        try await accountService.loadAccounts()
        self.chatService = ChatService(store: store, transcripts: transcripts, filterPipeline: MessageFilterPipeline())
        chatService.featureSource = FixedFeatureSource.archiving()
        chatService.setAccountService(accountService)
        self.omemoService = OMEMOService(omemoStore: MockOMEMOStore(), trustOnFirstUse: { true })
        omemoService.setAccountService(accountService)
        omemoService.setChatService(chatService)
        chatService.setOMEMOService(omemoService)
        self.accountID = account.id
    }

    /// Oldest first.
    private func messages(in conversation: Conversation) async throws -> [ChatMessage] {
        try await transcripts.fetchMessages(for: conversation.id, before: nil, limit: 50).reversed()
    }

    /// An encrypted message in the chat with the contact, sent under `stanzaID`.
    private func encryptedMessage(stanzaID: String, isOutgoing: Bool) -> ChatMessage {
        ChatMessage(
            id: UUID(), conversationID: chat.id, stanzaID: stanzaID, fromJID: contact.description, body: "helo", timestamp: Date(),
            isOutgoing: isOutgoing, isDelivered: false, isEdited: false, type: "chat", isEncrypted: true
        )
    }

    // MARK: - Carbons

    @Test(arguments: [true, false])
    func `an encrypted carbon lands in the chat with the recipient of a sent one and the sender of a received one`(isOutgoing: Bool) async throws {
        let stanza = isOutgoing
            ? encryptedStanza(from: "\(testJIDString)/phone", to: "\(contact)/desktop", id: "c1")
            : encryptedStanza(from: "\(contact)/desktop", to: "\(testJIDString)/phone", id: "c1")
        let sentTime = try #require(Date(xmppTimestamp: "2026-03-01T10:00:00Z"))

        await chatService.receiveEncryptedMessage(
            stanza, content: EncryptedContent(encryptedOutcome(of: stanza, body: "hi")),
            origin: .carbon(isOutgoing: isOutgoing, sentTime: sentTime), accountID: accountID
        )

        let message = try #require(try await messages(in: chat).first)
        #expect(message.body == "hi")
        #expect(message.isOutgoing == isOutgoing)
        #expect(message.fromJID == contact.description)
        #expect(message.timestamp == sentTime)
    }

    @Test(arguments: [true, false])
    func `an encrypted sent carbon's correction or retraction applies in the recipient's chat`(isRetraction: Bool) async throws {
        let own = ChatMessage(
            id: UUID(), conversationID: chat.id, stanzaID: "m1", fromJID: contact.description, body: "helo", timestamp: Date(),
            isOutgoing: true, isDelivered: false, isEdited: false, type: "chat", isEncrypted: true
        )
        await transcripts.addMessage(own)
        let stanza = encryptedStanza(from: "\(testJIDString)/phone", to: contact.description, id: "c2")
        let amendment = isRetraction
            ? DuckoXMPP.XMLElement(name: "retract", namespace: XMPPNamespaces.messageRetract, attributes: ["id": "m1"])
            : DuckoXMPP.XMLElement(name: "replace", namespace: XMPPNamespaces.messageCorrect, attributes: ["id": "m1"])

        await chatService.receiveEncryptedMessage(
            stanza, content: EncryptedContent(encryptedOutcome(of: stanza, body: isRetraction ? "retracted" : "hello", elements: [amendment])),
            origin: .carbon(isOutgoing: true, sentTime: Date()), accountID: accountID
        )

        let stored = try #require(try await messages(in: chat).first)
        #expect(try await messages(in: chat).count == 1)
        #expect(isRetraction ? stored.isRetracted : stored.body == "hello")
    }

    @Test func `an encrypted retraction takes its message out of the unread count`() async throws {
        await transcripts.addMessage(encryptedMessage(stanzaID: "m1", isOutgoing: false))
        try await store.updateConversation(chat.id) { $0.unreadCount = 1 }
        try await chatService.loadConversations(for: accountID)
        let stanza = encryptedStanza(from: "\(contact)/desktop", to: "\(testJIDString)/phone", id: "r1")

        await chatService.receiveEncryptedMessage(
            stanza, content: EncryptedContent(encryptedOutcome(of: stanza, body: "retracted", elements: [amendment(of: "m1", isRetraction: true)])),
            origin: .carbon(isOutgoing: false, sentTime: Date()), accountID: accountID
        )

        #expect(chatService.openConversations.first { $0.id == chat.id }?.unreadCount == 0)
    }

    @Test(arguments: [true, false])
    func `an applied encrypted correction or retraction is reported as the event a plaintext one comes in`(isRetraction: Bool) async throws {
        await transcripts.addMessage(encryptedMessage(stanzaID: "m1", isOutgoing: true))
        let reported = EventLog()
        chatService.onDecryptedAmendment = { event, _, _ in reported.events.append(event) }
        let stanza = encryptedStanza(from: "\(testJIDString)/phone", to: contact.description, id: "c5")

        await chatService.receiveEncryptedMessage(
            stanza, content: EncryptedContent(encryptedOutcome(of: stanza, body: "hello", elements: [amendment(of: "m1", isRetraction: isRetraction)])),
            origin: .carbon(isOutgoing: true, sentTime: Date()), accountID: accountID
        )

        let event = try #require(reported.events.first)
        #expect(reported.events.count == 1)
        if case let .messageCorrected(originalID, newBody, _, _, _, _, _) = event {
            #expect(!isRetraction && originalID == "m1" && newBody == "hello")
        } else if case let .messageRetracted(originalID, _, _, _, _) = event {
            #expect(isRetraction && originalID == "m1")
        } else {
            Issue.record("Reported \(event)")
        }
    }

    /// A plaintext correction's own event already shows it, so a report from the encrypted path would show it twice.
    @Test func `a plaintext carbon's correction is not reported as an encrypted one`() async throws {
        await transcripts.addMessage(ChatMessage(
            id: UUID(), conversationID: chat.id, stanzaID: "m1", fromJID: contact.description, body: "helo", timestamp: Date(),
            isOutgoing: true, isDelivered: false, isEdited: false, type: "chat"
        ))
        let reported = EventLog()
        chatService.onDecryptedAmendment = { event, _, _ in reported.events.append(event) }
        let correction = plaintextAmendment(of: "m1", body: "hello", from: "\(testJIDString)/phone", to: contact.description)

        await chatService.handleEvent(.messageCarbonSent(ForwardedMessage(message: correction, timestamp: nil)), accountID: accountID)

        #expect(try await messages(in: chat).first?.body == "hello")
        #expect(reported.events.isEmpty)
    }

    @Test func `an encrypted carbon's correction is dated by the carbon`() async throws {
        await transcripts.addMessage(encryptedMessage(stanzaID: "m1", isOutgoing: true))
        let stanza = encryptedStanza(from: "\(testJIDString)/phone", to: contact.description, id: "c6")
        let sentTime = try #require(Date(xmppTimestamp: "2026-03-01T10:00:00Z"))

        await chatService.receiveEncryptedMessage(
            stanza, content: EncryptedContent(encryptedOutcome(of: stanza, body: "hello", elements: [amendment(of: "m1", isRetraction: false)])),
            origin: .carbon(isOutgoing: true, sentTime: sentTime), accountID: accountID
        )

        #expect(try await messages(in: chat).first?.editedAt == sentTime)
    }

    enum PlaintextOrigin: CaseIterable {
        case live, carbon, archive
    }

    /// Text the server could read must never show as encrypted, and the server must not take an encrypted message
    /// away.
    @Test(arguments: PlaintextOrigin.allCases, [false, true])
    func `a correction or retraction in the clear leaves an encrypted message as it is`(origin: PlaintextOrigin, isRetraction: Bool) async throws {
        await transcripts.addMessage(ChatMessage(
            id: UUID(), conversationID: chat.id, stanzaID: "m1", fromJID: contact.description, body: "secret", timestamp: Date(),
            isOutgoing: false, isDelivered: false, isEdited: false, type: "chat", isEncrypted: true
        ))
        let amendment = plaintextAmendment(of: "m1", isRetraction: isRetraction, from: "\(contact)/desktop", to: testJIDString)

        switch origin {
        case .live:
            let from = try #require(amendment.from)
            let event: XMPPEvent = isRetraction
                ? .retraction(originalID: "m1", from: from, messageType: .chat)
                : .correction(originalID: "m1", newBody: "injected", replyFallbackRange: nil, from: from, messageType: .chat)
            await chatService.handleEvent(event, accountID: accountID)
        case .carbon:
            await chatService.handleEvent(.messageCarbonReceived(ForwardedMessage(message: amendment, timestamp: nil)), accountID: accountID)
        case .archive:
            let archived = ArchivedMessage(messageID: "a9", forwarded: ForwardedMessage(message: amendment, timestamp: "2026-03-01T10:00:00Z"))
            let converted = try await chatService.convertAndDedup(
                archived: [archived], conversation: chat, read: ArchiveRead(roomSupportsOccupantIDs: nil, isCatchUp: true),
                accountJID: #require(BareJID.parse(testJIDString)), accountID: accountID
            )
            await chatService.applyArchivedAmendments(converted.amendments, in: chat, accountID: accountID)
        }

        let stored = try #require(try await messages(in: chat).first)
        #expect(stored.body == "secret")
        #expect(!stored.isEdited)
        #expect(!stored.isRetracted)
    }

    @Test func `a correction and body in the clear next to an unreadable carbon change nothing but its notice`() async throws {
        let original = ChatMessage(
            id: UUID(), conversationID: chat.id, stanzaID: "m1", fromJID: contact.description, body: "keep", timestamp: Date(),
            isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
        )
        await transcripts.addMessage(original)
        var stanza = encryptedStanza(from: "\(contact)/desktop", to: testJIDString, id: "c3")
        stanza.body = "injected"
        stanza.element.addChild(DuckoXMPP.XMLElement(name: "replace", namespace: XMPPNamespaces.messageCorrect, attributes: ["id": "m1"]))

        await chatService.receiveEncryptedMessage(
            stanza, content: .undecryptable(.notForThisDevice), origin: .carbon(isOutgoing: false, sentTime: Date()), accountID: accountID
        )

        let stored = try await messages(in: chat)
        #expect(stored.map(\.body) == ["keep", ""])
        #expect(stored.last?.undecryptableReason == .notForThisDevice)
    }

    @Test func `a carbon encrypted with another method shows a notice naming it in the chat with its peer`() async throws {
        var message = XMPPMessage(type: .chat, to: .bare(contact), id: "c4")
        message.from = try .full(#require(FullJID.parse("\(testJIDString)/phone")))
        message.body = "This message is encrypted with OpenPGP"
        message.element.addChild(openPGPEncryption)

        await chatService.handleEvent(.messageCarbonSent(ForwardedMessage(message: message, timestamp: nil)), accountID: accountID)

        let stored = try #require(try await messages(in: chat).first)
        #expect(stored.isOutgoing)
        #expect(stored.body.isEmpty)
        #expect(stored.undecryptableReason == .otherMethod(name: "OpenPGP for XMPP"))
    }

    // MARK: - Notices

    enum NoticeOrigin: CaseIterable {
        case chat, room, archive
    }

    @Test(arguments: NoticeOrigin.allCases, [true, false])
    func `a message not for this device or encrypted with another method shows a notice`(origin: NoticeOrigin, isOMEMO: Bool) async throws {
        let type: XMPPMessage.MessageType = origin == .room ? .groupchat : .chat
        var stanza = encryptedStanza(type: type, from: origin == .room ? "\(room)/carol" : "\(contact)/desktop", to: testJIDString, id: "n1")
        if !isOMEMO {
            stanza.element.children.removeAll()
            stanza.body = "This message is encrypted with OpenPGP"
            stanza.element.addChild(openPGPEncryption)
        }

        switch origin {
        case .archive:
            let archived = ArchivedMessage(messageID: "a1", forwarded: ForwardedMessage(message: stanza, timestamp: "2026-03-01T10:00:00Z"))
            _ = try await chatService.convertAndDedup(
                archived: [archived], conversation: chat, read: ArchiveRead(roomSupportsOccupantIDs: nil, isCatchUp: true),
                accountJID: #require(BareJID.parse(testJIDString)), accountID: accountID
            )
        case .chat, .room:
            if isOMEMO {
                await chatService.handleEvent(encryptedMessageEvent(stanza, body: nil, reason: .notForThisDevice), accountID: accountID)
            } else {
                await chatService.handleEvent(origin == .room ? .roomMessageReceived(stanza) : .messageReceived(stanza), accountID: accountID)
            }
        }

        let stored = try #require(try await messages(in: origin == .room ? roomChat : chat).first)
        #expect(stored.isUndecryptable)
        #expect(stored.body.isEmpty)
        // `convertAndDedup` is given no decrypted entries, so the archived OMEMO message stays undecryptable, with no
        // reason given.
        let expected: UndecryptableReason? = isOMEMO ? (origin == .archive ? nil : .notForThisDevice) : .otherMethod(name: "OpenPGP for XMPP")
        #expect(stored.undecryptableReason == expected)
    }

    /// The GUI and the CLI both show `undecryptableNotice`.
    @Test(arguments: [
        (OMEMOUndecryptableReason.untrustedDevice, UndecryptableReason.untrustedDevice,
         "This message could not be trusted, because it claims to come from a device marked as untrusted"),
        (.changedIdentityKey, .changedIdentityKey, "This message could not be trusted, because its device key does not match the stored fingerprint")
    ])
    func `a refused key exchange shows a notice saying why`(reason: OMEMOUndecryptableReason, stored: UndecryptableReason, notice: String) async throws {
        let stanza = encryptedStanza(from: "\(contact)/desktop", to: testJIDString, id: "r1")

        await chatService.handleEvent(encryptedMessageEvent(stanza, body: nil, reason: reason), accountID: accountID)

        let message = try #require(try await messages(in: chat).first)
        #expect(message.undecryptableReason == stored)
        #expect(message.undecryptableNotice == notice)
    }

    @Test func `a headline encrypted with another method shows its notice in the chat with its sender`() async throws {
        var stanza = XMPPMessage(type: .headline, to: .bare(contact), id: "h1")
        stanza.from = try .full(#require(FullJID.parse("\(contact)/desktop")))
        stanza.body = "This message is encrypted with OpenPGP"
        stanza.element.addChild(openPGPEncryption)

        await chatService.handleEvent(.messageReceived(stanza), accountID: accountID)

        let stored = try #require(try await messages(in: chat).first)
        #expect(stored.body.isEmpty)
        #expect(stored.undecryptableReason == .otherMethod(name: "OpenPGP for XMPP"))
    }

    enum PayloadlessOrigin: CaseIterable {
        case chat, room, carbon, archive
    }

    @Test(arguments: PayloadlessOrigin.allCases)
    func `a message naming OMEMO without its payload shows a notice`(origin: PayloadlessOrigin) async throws {
        var stanza = XMPPMessage(type: origin == .room ? .groupchat : .chat, to: JID.parse(testJIDString), id: "p1")
        stanza.from = JID.parse(origin == .room ? "\(room)/carol" : "\(contact)/desktop")
        stanza.element.addChild(DuckoXMPP.XMLElement(name: "encryption", namespace: XMPPNamespaces.eme, attributes: ["namespace": XMPPNamespaces.omemo]))

        switch origin {
        case .chat: await chatService.handleEvent(.messageReceived(stanza), accountID: accountID)
        case .room: await chatService.handleEvent(.roomMessageReceived(stanza), accountID: accountID)
        case .carbon: await chatService.handleEvent(.messageCarbonReceived(ForwardedMessage(message: stanza, timestamp: nil)), accountID: accountID)
        case .archive:
            let archived = ArchivedMessage(messageID: "a4", forwarded: ForwardedMessage(message: stanza, timestamp: "2026-03-01T10:00:00Z"))
            _ = try await chatService.convertAndDedup(
                archived: [archived], conversation: chat, read: ArchiveRead(roomSupportsOccupantIDs: nil, isCatchUp: true),
                accountJID: #require(BareJID.parse(testJIDString)), accountID: accountID
            )
        }

        let stored = try #require(try await messages(in: origin == .room ? roomChat : chat).first)
        #expect(stored.body.isEmpty)
        #expect(stored.undecryptableReason == .decryptionFailed)
    }

    /// Only the encrypted payload is the message, and the archive path cannot read it yet.
    @Test func `an archived OMEMO message takes no reply or file from next to its payload`() async throws {
        var stanza = encryptedStanza(from: "\(contact)/desktop", to: testJIDString, id: "x1")
        stanza.element.addChild(DuckoXMPP.XMLElement(name: "reply", namespace: XMPPNamespaces.messageReply, attributes: ["id": "m0", "to": testJIDString]))
        var oob = DuckoXMPP.XMLElement(name: "x", namespace: XMPPNamespaces.oob)
        oob.setChildText(named: "url", to: "https://example.com/injected.png")
        stanza.element.addChild(oob)
        let archived = ArchivedMessage(messageID: "a3", forwarded: ForwardedMessage(message: stanza, timestamp: "2026-03-01T10:00:00Z"))

        _ = try await chatService.convertAndDedup(
            archived: [archived], conversation: chat, read: ArchiveRead(roomSupportsOccupantIDs: nil, isCatchUp: true),
            accountJID: #require(BareJID.parse(testJIDString)), accountID: accountID
        )

        let stored = try #require(try await messages(in: chat).first)
        #expect(stored.isUndecryptable)
        #expect(stored.replyToID == nil)
        #expect(stored.replyToJID == nil)
        #expect(stored.attachments.isEmpty)
    }

    @Test func `an archived OMEMO message carrying only key material stores nothing`() async throws {
        var stanza = try XMPPMessage(type: .chat, to: .bare(#require(BareJID.parse(testJIDString))), id: "k1")
        stanza.from = .bare(contact)
        stanza.element.addChild(DuckoXMPP.XMLElement(name: "encrypted", namespace: XMPPNamespaces.omemo))
        let archived = ArchivedMessage(messageID: "a2", forwarded: ForwardedMessage(message: stanza, timestamp: nil))

        let converted = try await chatService.convertAndDedup(
            archived: [archived], conversation: chat, read: ArchiveRead(roomSupportsOccupantIDs: nil, isCatchUp: true),
            accountJID: #require(BareJID.parse(testJIDString)), accountID: accountID
        )

        #expect(converted.messages.isEmpty)
        #expect(try await messages(in: chat).isEmpty)
    }

    // MARK: - Envelope Time

    enum EnvelopeTime: CaseIterable {
        /// Held offline: the server's delay and the envelope agree on a time hours ago.
        case delayedAndStampedAlike
        /// The envelope names another time than the server's delay.
        case stampedHoursOffItsDelay
        /// An old message replayed without a delay to vouch for it.
        case oldWithoutDelay
    }

    @Test(arguments: EnvelopeTime.allCases)
    func `a message's envelope time has to match when it was sent`(time: EnvelopeTime) async throws {
        let sentAt = Date(timeIntervalSinceNow: -5 * 3600).formatted(.iso8601)
        var stanza = encryptedStanza(from: "\(contact)/desktop", to: testJIDString, id: "t1")
        if time != .oldWithoutDelay {
            stanza.element.addChild(DuckoXMPP.XMLElement(name: "delay", namespace: XMPPNamespaces.delay, attributes: ["from": "example.com", "stamp": sentAt]))
        }
        let envelopeTime = time == .stampedHoursOffItsDelay ? Date().formatted(.iso8601) : sentAt

        await chatService.handleEvent(
            .omemoEncryptedMessageReceived(message: stanza, outcome: encryptedOutcome(of: stanza, body: "late", sentTime: envelopeTime)),
            accountID: accountID
        )

        let stored = try #require(try await messages(in: chat).first)
        if time == .delayedAndStampedAlike {
            #expect(stored.body == "late")
            #expect(stored.timestamp == Date(xmppTimestamp: sentAt))
        } else {
            #expect(stored.undecryptableReason == .mismatchedEnvelope)
        }
    }

    // MARK: - Chat States

    /// The stanza around an encrypted message tells nothing; the chat state inside its envelope does.
    @Test(arguments: [true, false])
    func `an encrypted reply keeps chat states going only when its envelope carries one`(carriesState: Bool) async {
        var stanza = encryptedStanza(from: "\(contact)/desktop", to: testJIDString, id: "s1")
        stanza.element.addChild(DuckoXMPP.XMLElement(name: "active", namespace: XMPPNamespaces.chatStates))
        let reply = DuckoXMPP.XMLElement(name: "reply", namespace: XMPPNamespaces.messageReply, attributes: ["id": "m0", "to": testJIDString])
        let state = DuckoXMPP.XMLElement(name: "active", namespace: XMPPNamespaces.chatStates)

        await chatService.handleEvent(encryptedMessageEvent(stanza, body: "sure", elements: carriesState ? [reply, state] : [reply]), accountID: accountID)

        #expect(chatService.sendsChatStates(to: .contact(contact), accountID: accountID) == carriesState)
    }

    // MARK: - Legacy OMEMO

    /// A legacy message encrypts only its body, so a correction or retraction target beside it could have been added on
    /// the way. The message it names stays as it is, and a correction's text shows as a message of its own.
    @Test(arguments: [false, true])
    func `a live legacy correction or retraction leaves the encrypted message it names as it is`(isRetraction: Bool) async throws {
        var reader = try LegacyReader()
        await transcripts.addMessage(ChatMessage(
            id: UUID(), conversationID: chat.id, stanzaID: "m1", fromJID: contact.description, body: "from omemo 2", timestamp: Date(),
            isOutgoing: false, isDelivered: false, isEdited: false, type: "chat", isEncrypted: true
        ))
        try await receiveLegacy("from legacy", id: "m2", reader: &reader)

        for original in ["m1", "m2"] {
            try await receiveLegacy("fixed", id: "fix-\(original)", besidePayload: [amendment(of: original, isRetraction: isRetraction)], reader: &reader)
        }

        let stored = try await messages(in: chat)
        #expect(stored.map(\.body) == ["from omemo 2", "from legacy", "fixed", "fixed"])
        #expect(!stored.contains { $0.isEdited || $0.isRetracted })
    }

    @Test func `a live legacy reply shows the quote its encrypted body carries and links no earlier message`() async throws {
        var reader = try LegacyReader()
        try await receiveLegacy("the question", id: "m1", reader: &reader)

        try await receiveLegacy("> the question\nthe answer", id: "r1", besidePayload: legacyReplyReference(to: "m1"), reader: &reader)

        let answer = try #require(try await messages(in: chat).last)
        #expect(answer.body == "> the question\nthe answer")
        #expect(answer.replyToID == nil)
    }

    /// How a legacy message reaches the account's device other than live: read from the chat's archive at catch-up, or
    /// forwarded by a carbon of a message the contact sent or another of the account's devices sent.
    enum LegacyOrigin: CaseIterable {
        case archive, receivedCarbon, sentCarbon
    }

    /// Archived and carbon copies carry the same unencrypted targets as live ones, so they change nothing either.
    @Test(arguments: LegacyOrigin.allCases, [false, true])
    func `a legacy correction or retraction from the archive or a carbon leaves the encrypted message it names as it is`(
        origin: LegacyOrigin, isRetraction: Bool
    ) async throws {
        var legacy = try await LegacyChat.connect(origin: origin)
        await legacy.harness.transcripts.addMessage(ChatMessage(
            id: UUID(), conversationID: legacy.chat.id, stanzaID: "m1", fromJID: contact.description, body: "from omemo 2",
            timestamp: legacyStamp(0), isOutgoing: origin == .sentCarbon, isDelivered: false, isEdited: false, type: "chat", isEncrypted: true
        ))
        try await legacy.receive("from legacy", id: "m2")

        for original in ["m1", "m2"] {
            try await legacy.receive("fixed", id: "fix-\(original)", besidePayload: [amendment(of: original, isRetraction: isRetraction)])
        }

        let stored = try await legacy.messages()
        #expect(stored.map(\.body) == ["from omemo 2", "from legacy", "fixed", "fixed"])
        #expect(!stored.contains { $0.isEdited || $0.isRetracted })
        #expect(legacy.amendments.isEmpty)
        await legacy.harness.accountService.disconnect(accountID: legacy.harness.accountID)
    }

    /// Whether or not the message names its method (XEP-0380), its fallback body never shows.
    @Test(arguments: LegacyOrigin.allCases, [false, true])
    func `a legacy reply from the archive or a carbon shows the quote its encrypted body carries and links no earlier message`(
        origin: LegacyOrigin, namesMethod: Bool
    ) async throws {
        var legacy = try await LegacyChat.connect(origin: origin)
        try await legacy.receive("the question", id: "m1", namesMethod: namesMethod)

        try await legacy.receive("> the question\nthe answer", id: "r1", besidePayload: legacyReplyReference(to: "m1"), namesMethod: namesMethod)

        let stored = try await legacy.messages()
        #expect(stored.map(\.body) == ["the question", "> the question\nthe answer"])
        #expect(stored.last?.replyToID == nil)
        await legacy.harness.accountService.disconnect(accountID: legacy.harness.accountID)
    }

    enum LegacyRoomOrigin: CaseIterable {
        case room, privateChat
    }

    /// The room's module leaves the message to the OMEMO module, which reads it with the session of the occupant's real
    /// address.
    @Test(arguments: LegacyRoomOrigin.allCases)
    func `a live legacy room or private message shows decrypted, once, in the chat it was sent in`(origin: LegacyRoomOrigin) async throws {
        var reader = try LegacyReader()
        try await reader.joinRoom()
        let stanza = try legacyStanza(
            "hello", id: "g1", type: origin == .room ? .groupchat : .chat, from: "\(room)/carol", to: testJIDString, sender: &reader.sender
        )

        try await route(stanza, through: reader)

        let conversation = try #require(try await store.fetchConversations(for: accountID).first { conversation in
            conversation.jid == room && (origin == .room ? conversation.type == .groupchat : conversation.occupantNickname == "carol")
        })
        #expect(try await messages(in: conversation).map(\.body) == ["hello"])
    }

    /// Files a live legacy message from the contact's desktop carrying `body`, with `besidePayload` next to its payload,
    /// as the account's device reads it.
    private func receiveLegacy(
        _ body: String, id: String, besidePayload: [DuckoXMPP.XMLElement] = [], reader: inout LegacyReader
    ) async throws {
        let stanza = try legacyStanza(body, id: id, besidePayload: besidePayload, sender: &reader.sender)
        try await route(stanza, through: reader)
    }

    /// Hands `stanza` to the reader's modules and files what the client reports of it, as the app does.
    private func route(_ stanza: XMPPMessage, through reader: LegacyReader) async throws {
        for event in try reader.deliver(stanza) {
            await chatService.handleEvent(event, accountID: accountID)
        }
    }

    // MARK: - Rooms

    @Test func `an encrypted room message is stored under the occupant's nickname, and one the room hides the sender of as its notice`() async throws {
        let readable = encryptedStanza(type: .groupchat, from: "\(room)/carol", to: testJIDString, id: "r1")
        let hidden = encryptedStanza(type: .groupchat, from: "\(room)/dave", to: testJIDString, id: "r2")

        await chatService.handleEvent(encryptedMessageEvent(readable, body: "hello room"), accountID: accountID)
        await chatService.handleEvent(encryptedMessageEvent(hidden, body: nil, reason: .senderHidden), accountID: accountID)

        let stored = try await messages(in: roomChat)
        #expect(stored.map(\.fromJID) == ["carol", "dave"])
        #expect(stored.map(\.type) == ["groupchat", "groupchat"])
        #expect(stored.first?.body == "hello room")
        #expect(stored.last?.undecryptableReason == .senderHidden)
    }

    enum RoomSenderOrigin: CaseIterable {
        case room, privateChat, privateChatCarbon
    }

    /// A live message's sender is the one the room's module saw, and a carbon's is read from the forwarded stanza.
    @Test(arguments: RoomSenderOrigin.allCases)
    func `an encrypted room or private message keeps who sent it`(origin: RoomSenderOrigin) async throws {
        chatService.featureSource = FixedFeatureSource.archiving(roomFeatures: [XMPPNamespaces.occupantID])
        var stanza = encryptedStanza(type: origin == .room ? .groupchat : .chat, from: "\(room)/carol", to: testJIDString, id: "s1")
        stanza.element.addChild(DuckoXMPP.XMLElement(name: "occupant-id", namespace: XMPPNamespaces.occupantID, attributes: ["id": "occupant-carol"]))
        let author = RoomAuthorIdentity(roomSupportsOccupantIDs: true, occupantID: "occupant-carol", realJID: contact, presenceSession: "session-1")

        switch origin {
        case .room, .privateChat:
            await chatService.handleEvent(encryptedMessageEvent(stanza, body: "hello", roomAuthor: author), accountID: accountID)
        case .privateChatCarbon:
            await chatService.receiveEncryptedMessage(
                stanza, content: EncryptedContent(encryptedOutcome(of: stanza, body: "hello")), origin: .carbon(isOutgoing: false, sentTime: Date()),
                accountID: accountID
            )
        }

        let message = try #require(await transcripts.messages.first)
        #expect(message.body == "hello")
        #expect(message.roomSender == (origin == .privateChatCarbon ? RoomSenderIdentity(occupantID: "occupant-carol") : RoomSenderIdentity(author)))
    }

    /// A room's correction names the message by its own id, and a retraction by the stanza-id the room assigned to it.
    @Test(arguments: [true, false])
    func `a decrypted room correction or retraction applies to the occupant's encrypted message and is reported, marked when its device is not trusted`(
        isRetraction: Bool
    ) async throws {
        let carol = RoomAuthorIdentity(roomSupportsOccupantIDs: true, occupantID: "occupant-carol")
        await transcripts.addMessage(ChatMessage(
            id: UUID(), conversationID: roomChat.id, stanzaID: "m1", serverID: "R1", fromJID: "carol", roomSender: RoomSenderIdentity(carol), body: "helo",
            timestamp: Date(), isOutgoing: false, isDelivered: false, isEdited: false, type: "groupchat", isEncrypted: true
        ))
        let reported = EventLog()
        chatService.onDecryptedAmendment = { event, isFromUntrustedDevice, _ in
            reported.events.append(event)
            reported.untrusted.append(isFromUntrustedDevice)
        }
        let stanza = encryptedStanza(type: .groupchat, from: "\(room)/carol", to: testJIDString, id: "r7")

        let content = EncryptedContent(
            encryptedOutcome(of: stanza, body: "hello", elements: [amendment(of: isRetraction ? "R1" : "m1", isRetraction: isRetraction)]),
            untrustedDevice: OMEMOSenderDevice(jid: contact, deviceID: 300, fingerprint: "")
        )

        await chatService.receiveEncryptedMessage(stanza, content: content, origin: .live, roomAuthor: carol, accountID: accountID)

        let stored = try await messages(in: roomChat)
        #expect(stored.count == 1)
        #expect(isRetraction ? stored.first?.isRetracted == true : stored.first?.body == "hello")
        #expect(stored.first?.isFromUntrustedDevice == true)
        #expect(reported.untrusted == [true])
    }

    /// A carbon shows no presence, so a received copy's author is told apart by the occupant id the room stamped on its
    /// outer stanza. The carbon reaches the chat service as `OMEMOService.handleEncryptedCarbon` hands it on once read.
    @Test(arguments: [false, true])
    func `an encrypted carbon's correction of a room's private message applies only with its author's occupant id`(isSameOccupant: Bool) async throws {
        chatService.featureSource = FixedFeatureSource.archiving(roomFeatures: [XMPPNamespaces.occupantID])
        let original = encryptedStanza(from: "\(room)/carol", to: testJIDString, id: "s1")
        let carol = RoomAuthorIdentity(roomSupportsOccupantIDs: true, occupantID: "occupant-carol")
        await chatService.handleEvent(encryptedMessageEvent(original, body: "helo", roomAuthor: carol), accountID: accountID)
        var carbon = encryptedStanza(from: "\(room)/carol", to: testJIDString, id: "s2")
        carbon.element.addChild(DuckoXMPP.XMLElement(
            name: "occupant-id", namespace: XMPPNamespaces.occupantID, attributes: ["id": isSameOccupant ? "occupant-carol" : "occupant-eve"]
        ))

        await chatService.receiveEncryptedMessage(
            carbon, content: EncryptedContent(encryptedOutcome(of: carbon, body: "hello", elements: [amendment(of: "s1", isRetraction: false)])),
            origin: .carbon(isOutgoing: false, sentTime: Date()), accountID: accountID
        )

        let stored = try #require(await transcripts.messages.first)
        #expect(stored.roomSender == RoomSenderIdentity(carol))
        #expect(try await transcripts.findMessage(id: stored.id, conversationID: stored.conversationID)?.body == (isSameOccupant ? "hello" : "helo"))
    }

    @Test func `encrypted join history is stored without counting as unread`() async throws {
        await chatService.handleEvent(.roomJoined(room: room, occupancy: RoomOccupancy(nickname: "me", occupants: [], subject: nil), isNewlyCreated: false), accountID: accountID)
        var stanza = encryptedStanza(type: .groupchat, from: "\(room)/carol", to: testJIDString, id: "h1")
        stanza.element.addChild(DuckoXMPP.XMLElement(name: "delay", namespace: XMPPNamespaces.delay, attributes: ["from": room.description, "stamp": "2026-03-01T10:00:00Z"]))

        await chatService.handleEvent(encryptedMessageEvent(stanza, body: "earlier"), accountID: accountID)

        let stored = try #require(try await messages(in: roomChat).first)
        #expect(stored.timestamp == Date(xmppTimestamp: "2026-03-01T10:00:00Z"))
        #expect(try await store.fetchConversations(for: accountID).first { $0.id == roomChat.id }?.unreadCount == 0)
    }

    @Test func `an encrypted message claiming to come from a room the user is not in creates nothing`() async throws {
        let stanza = encryptedStanza(type: .groupchat, from: "other@conference.example.com/carol", to: testJIDString, id: "u1")

        await chatService.handleEvent(encryptedMessageEvent(stanza, body: "hello"), accountID: accountID)

        #expect(try await Set(store.fetchConversations(for: accountID).map(\.id)) == [chat.id, roomChat.id])
        #expect(await transcripts.messages.isEmpty)
    }

    /// The private chat with one occupant outlives the room, and still marks its address as a room's.
    @Test func `once its room is gone, an encrypted private message still lands in a private chat`() async throws {
        try await store.deleteConversation(roomChat.id)
        await store.addConversation(Conversation(
            id: UUID(), accountID: accountID, jid: room, type: .chat, isMuted: false, unreadCount: 0,
            occupantNickname: "bob", createdAt: Date()
        ))
        let stanza = encryptedStanza(from: "\(room)/carol", to: "\(testJIDString)/laptop", id: "p2")

        await chatService.handleEvent(encryptedMessageEvent(stanza, body: "psst"), accountID: accountID)

        let conversations = try await store.fetchConversations(for: accountID).filter { $0.jid == room }
        let privateChat = try #require(conversations.first { $0.occupantNickname == "carol" })
        #expect(conversations.count == 2)
        #expect(try await messages(in: privateChat).map(\.body) == ["psst"])
    }

    @Test func `an encrypted room private message lands in the private chat with the occupant`() async throws {
        let stanza = encryptedStanza(from: "\(room)/carol", to: "\(testJIDString)/laptop", id: "p1")

        await chatService.handleEvent(encryptedMessageEvent(stanza, body: "psst"), accountID: accountID)

        let conversations = try await store.fetchConversations(for: accountID)
        let privateChat = try #require(conversations.first { $0.jid == room && $0.occupantNickname == "carol" })
        #expect(try await messages(in: privateChat).map(\.body) == ["psst"])
        #expect(try await messages(in: roomChat).isEmpty)
    }

    /// The device that sent a room message never encrypts it for itself, so the room's echo cannot be read here.
    @Test(arguments: [true, false])
    func `the room's echo of the user's own encrypted message records its stanza-id, else that it was sent, and adds no row`(
        isStamped: Bool
    ) async throws {
        let own = ChatMessage(
            id: UUID(), conversationID: roomChat.id, stanzaID: "e1", fromJID: room.description, body: "mine", timestamp: Date(),
            isOutgoing: true, isDelivered: false, isEdited: false, type: "groupchat", isEncrypted: true
        )
        await transcripts.addMessage(own)
        var echo = encryptedStanza(type: .groupchat, from: "\(room)/me", to: testJIDString, id: "e1")
        if isStamped {
            echo.element.addChild(DuckoXMPP.XMLElement(name: "stanza-id", namespace: XMPPNamespaces.stanzaID, attributes: ["id": "R9", "by": room.description]))
        }

        await chatService.handleEvent(encryptedMessageEvent(echo, body: nil, reason: .notForThisDevice), accountID: accountID)

        let stored = try await messages(in: roomChat)
        #expect(stored.map(\.id) == [own.id])
        #expect(stored.first?.serverID == (isStamped ? "R9" : nil))
        #expect(stored.first?.deliveryState == .sent)
    }

    /// Another of the user's devices, writing under the same nickname, did not encrypt for this one.
    @Test func `an unreadable room message under the user's nickname that this device did not send shows its notice`() async throws {
        var echo = encryptedStanza(type: .groupchat, from: "\(room)/me", to: testJIDString, id: "o1")
        echo.element.addChild(DuckoXMPP.XMLElement(name: "stanza-id", namespace: XMPPNamespaces.stanzaID, attributes: ["id": "R10", "by": room.description]))
        let author = RoomAuthorIdentity(roomSupportsOccupantIDs: false)

        await chatService.handleEvent(encryptedMessageEvent(echo, body: nil, reason: .notForThisDevice, roomAuthor: author), accountID: accountID)

        let stored = try #require(try await messages(in: roomChat).first)
        #expect(stored.isOutgoing)
        #expect(stored.serverID == "R10")
        #expect(stored.undecryptableReason == .notForThisDevice)
    }

    // MARK: - Copies of What This Device Sent

    /// How a copy of what the user sent reaches this device: echoed by the room, or as a sent carbon, which this device
    /// gets of its own messages when the app and `ducko` share its id.
    enum OwnCopy: CaseIterable {
        case roomEcho, sentCarbon, legacySentCarbon
    }

    /// The change is applied when it is sent, and nothing else is stored that its copy could match.
    @Test(arguments: OwnCopy.allCases, EncryptedSendHarness.OwnChange.allCases)
    func `the copy of an encrypted correction, retraction or reaction this device sent adds no row`(
        copy: OwnCopy, change: EncryptedSendHarness.OwnChange
    ) async throws {
        let harness = copy == .legacySentCarbon
            ? try await EncryptedSendHarness.connect(contactDevices: [], legacyDeviceLists: [contact: [201]])
            : try await EncryptedSendHarness.connect()
        let amendment = try await harness.returnedAmendment(change, inRoom: copy == .roomEcho)
        // To a device that reads only legacy OMEMO, a reaction goes in the clear.
        try #require(amendment.isLegacyOMEMOEncrypted == (copy == .legacySentCarbon && change != .reaction))

        try await harness.receive(amendment, isSentCarbon: copy != .roomEcho)

        let stored = try #require(await harness.transcripts.messages.first)
        #expect(await harness.transcripts.messages.map(\.stanzaID) == ["m1"])
        let current = try #require(try await harness.transcripts.findMessage(id: stored.id, conversationID: stored.conversationID))
        switch change {
        case .correction: #expect(current.body == "fixed")
        case .retraction: #expect(current.isRetracted)
        case .reaction: #expect(current.reactions.map(\.emojis) == [["👍"]])
        }
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    @Test func `encrypted room messages in line at a disconnect keep their server ids, and an own echo shows no notice`() async throws {
        let harness = try await EncryptedSendHarness.connect(archiving: true)
        let chatService = harness.chatService
        let echo = try await harness.returnedAmendment(.correction, inRoom: true)
        let room = try #require(echo.from?.bareJID)
        var message = try makeEncryptedStanza(from: #require(JID.parse("\(room)/bobby")), id: "b1", type: .groupchat)
        message.element.addChild(DuckoXMPP.XMLElement(
            name: "stanza-id", namespace: XMPPNamespaces.stanzaID, attributes: ["id": "s-b1", "by": room.description]
        ))
        let received = XMPPEvent.omemoEncryptedMessageReceived(message: message, outcome: encryptedOutcome(of: message, body: "hi"), roomAuthor: nil)
        let release = AsyncSemaphore()
        chatService.holdArrivals(from: room, accountID: harness.accountID, until: release)
        let receiving = [
            Task { try await harness.receive(echo) }, Task { await chatService.handleEvent(received, accountID: harness.accountID) }
        ]
        try await eventually { chatService.pendingArrivals(from: room, accountID: harness.accountID) == 3 }

        await harness.accountService.disconnect(accountID: harness.accountID)
        // What was known of the rooms goes with the session.
        chatService.featureSource = FixedFeatureSource()
        await release.signal()
        for task in receiving {
            try await task.value
        }

        let stored = await harness.transcripts.messages
        #expect(stored.map(\.stanzaID) == ["m1", "b1"])
        #expect(stored.last?.serverID == "s-b1")
    }

    @Test func `the room's echo of a message this device sent records its stanza-id`() async throws {
        let harness = try await EncryptedSendHarness.connect(archiving: true)
        try await harness.send("secret", inRoom: true)
        var echo = try await harness.returnedCopy()
        echo.element.addChild(DuckoXMPP.XMLElement(name: "stanza-id", namespace: XMPPNamespaces.stanzaID, attributes: ["id": "R9", "by": room.description]))

        try await harness.receive(echo)

        let sent = try #require(await harness.transcripts.messages.first)
        #expect(await harness.transcripts.messages.count == 1)
        #expect(try await harness.transcripts.findMessage(id: sent.id, conversationID: sent.conversationID)?.serverID == "R9")
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    @Test(arguments: [false, true])
    func `an unreadable message another of the user's devices sent shows its notice`(inRoom: Bool) async throws {
        let harness = try await EncryptedSendHarness.connect()
        let stanza = encryptedStanza(
            type: inRoom ? .groupchat : .chat, from: inRoom ? "\(room)/me" : "\(testJIDString)/phone", to: inRoom ? testJIDString : contact.description,
            id: "o1", senderDeviceID: 101
        )

        try await harness.receive(stanza, isSentCarbon: !inRoom)

        let stored = try #require(await harness.transcripts.messages.first)
        #expect(stored.isOutgoing)
        #expect(stored.isUndecryptable)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    /// A sender writes the device id in the header as they please, so it must not hide what they send.
    @Test(arguments: [false, true])
    func `someone else's unreadable message naming this device as its sender shows its notice`(inRoom: Bool) async throws {
        let harness = try await EncryptedSendHarness.connect()
        let stanza = encryptedStanza(
            type: inRoom ? .groupchat : .chat, from: inRoom ? "\(room)/carol" : "\(contact)/desktop", to: testJIDString, id: "f1", senderDeviceID: 100
        )

        try await harness.receive(stanza)

        let stored = try #require(await harness.transcripts.messages.first)
        #expect(!stored.isOutgoing)
        #expect(stored.isUndecryptable)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }
}

// MARK: - Helpers

private extension EncryptedSendHarness {
    /// Files `stanza` as the account's device 100 reads it: as a carbon of what the user sent when `isSentCarbon`, else
    /// live. A room's message is the user's under the nickname `me`, and the contact's under any other.
    func receive(_ stanza: XMPPMessage, isSentCarbon: Bool = false) async throws {
        let module = try #require(await accountService.client(for: accountID)?.module(ofType: OMEMOModule.self))
        try #require(module.ownDeviceID == 100)
        if isSentCarbon {
            await chatService.handleEvent(.messageCarbonSent(ForwardedMessage(message: stanza, timestamp: nil)), accountID: accountID)
            return
        }
        let outcome = try #require(module.receiveForwardedMessage(stanza))
        let author: RoomAuthorIdentity? = if stanza.messageType == .groupchat, case let .full(occupant) = stanza.from {
            RoomAuthorIdentity(roomSupportsOccupantIDs: false, realJID: occupant.resourcePart == "me" ? BareJID.parse(testJIDString) : contact)
        } else {
            nil
        }
        await chatService.handleEvent(.omemoEncryptedMessageReceived(message: stanza, outcome: outcome, roomAuthor: author), accountID: accountID)
    }
}

/// The account's device 100 with the modules that read a message, and a legacy client on the contact's device 300 with
/// a session to it. In the room, the contact is the occupant carol.
private struct LegacyReader {
    let module: OMEMOModule
    var sender: LegacyOMEMOSender
    private let chatModule = ChatModule()
    private let mucModule = MUCModule()
    private let events = OSAllocatedUnfairLock<[XMPPEvent]>(initialState: [])

    init() throws {
        let keys = makeIdentityData(deviceID: 100, preKeyIDs: [1])
        let events = events
        let context = ModuleContext(
            sendStanza: { _, onAccepted in onAccepted?() }, sendIQ: { _, _ in nil }, emitEvent: { event in events.withLock { $0.append(event) } },
            generateID: { "id" }, connectedJID: { FullJID.parse("\(testJIDString)/ducko") }, domain: "example.com"
        )
        let pepModule = PEPModule()
        pepModule.setUp(context)
        chatModule.setUp(context)
        mucModule.setUp(context)
        self.module = OMEMOModule(pepModule: pepModule, mucModule: mucModule)
        module.setUp(context)
        module.configureIdentity(keys)
        module.handleSessionEstablished(resumed: true)
        self.sender = try LegacyOMEMOSender(identity: OMEMOIdentityKeyPair(), deviceID: 300, to: keys)
    }

    /// Joins the room as `me`, where carol's presence shows the contact as her real address.
    func joinRoom() async throws {
        _ = try await mucModule.joinRoom(room, nickname: "me")
        let item = DuckoXMPP.XMLElement(name: "item", attributes: ["affiliation": "member", "role": "participant", "jid": "\(contact)/desktop"])
        var mucUser = DuckoXMPP.XMLElement(name: "x", namespace: XMPPNamespaces.mucUser)
        mucUser.addChild(item)
        var presence = DuckoXMPP.XMLElement(name: "presence", attributes: ["from": "\(room)/carol"])
        presence.addChild(mucUser)
        try mucModule.handlePresence(XMPPPresence(element: presence))
    }

    /// What the client reports of `stanza`, which it hands to each of its modules: the stanza itself, then what the
    /// modules report.
    func deliver(_ stanza: XMPPMessage) throws -> [XMPPEvent] {
        events.withLock { $0.removeAll() }
        for module in [chatModule, mucModule, module] as [any XMPPModule] {
            try module.handleMessage(stanza)
        }
        return [.messageReceived(stanza)] + events.withLock { $0 }
    }
}

/// The account connected with its device 100, and a legacy client writing in the chat with the contact as `origin`
/// brings its messages: the contact's device 300, or the account's own device 300 for a sent carbon.
@MainActor
private struct LegacyChat {
    let harness: EncryptedSendHarness
    let chat: Conversation
    let origin: ChatServiceEncryptedRoutingTests.LegacyOrigin
    var sender: LegacyOMEMOSender
    /// The amendments the archive reads found.
    private(set) var amendments: [MessageAmendment] = []
    private var filed = 0

    static func connect(origin: ChatServiceEncryptedRoutingTests.LegacyOrigin) async throws -> LegacyChat {
        let harness = try await EncryptedSendHarness.connect(archiving: origin == .archive)
        let chat = try #require(harness.chatService.openConversations.first { $0.jid == contact && $0.isDirectChat })
        let sender = try LegacyOMEMOSender(identity: OMEMOIdentityKeyPair(), deviceID: 300, to: harness.ownKeys)
        return LegacyChat(harness: harness, chat: chat, origin: origin, sender: sender)
    }

    /// Files a legacy message carrying `body`, with `besidePayload` next to its payload, as `origin` brings it.
    mutating func receive(_ body: String, id: String, besidePayload: [DuckoXMPP.XMLElement] = [], namesMethod: Bool = false) async throws {
        filed += 1
        let isSent = origin == .sentCarbon
        let stanza = try legacyStanza(
            body, id: id, from: isSent ? "\(testJIDString)/phone" : "\(contact)/desktop", to: isSent ? contact.description : testJIDString,
            besidePayload: besidePayload, namesMethod: namesMethod, sender: &sender
        )
        let forwarded = ForwardedMessage(message: stanza, timestamp: legacyStamp(filed).formatted(.iso8601))
        switch origin {
        case .archive:
            let archived = ArchivedMessage(messageID: "a-\(id)", forwarded: forwarded)
            var read = ArchiveRead(roomSupportsOccupantIDs: nil, isCatchUp: true)
            read.decrypted[archived.messageID] = await harness.omemoService.decryptArchivedMessage(
                stanza, sender: nil, isRoomPrivateMessage: false, allowsKeyExchange: true, accountID: harness.accountID
            )
            let converted = try await harness.chatService.convertAndDedup(
                archived: [archived], conversation: chat, read: read, accountJID: #require(BareJID.parse(testJIDString)), accountID: harness.accountID
            )
            amendments += converted.amendments
            await harness.chatService.applyArchivedAmendments(converted.amendments, in: chat, accountID: harness.accountID)
        case .receivedCarbon:
            await harness.chatService.handleEvent(.messageCarbonReceived(forwarded), accountID: harness.accountID)
        case .sentCarbon:
            await harness.chatService.handleEvent(.messageCarbonSent(forwarded), accountID: harness.accountID)
        }
    }

    /// Oldest first.
    func messages() async throws -> [ChatMessage] {
        try await harness.transcripts.fetchMessages(for: chat.id, before: nil, limit: 50).reversed()
    }
}

/// A legacy message of `type` from `from` to `to`, `sender`'s encryption of `body`, with the fallback body and storage
/// hint legacy clients send beside the payload, and `besidePayload` there too. It names its method with an
/// `<encryption>` element when `namesMethod`.
private func legacyStanza(
    _ body: String, id: String, type: XMPPMessage.MessageType = .chat, from: String = "\(contact)/desktop", to: String = testJIDString,
    besidePayload: [DuckoXMPP.XMLElement] = [], namesMethod: Bool = false, sender: inout LegacyOMEMOSender
) throws -> XMPPMessage {
    var stanza = XMPPMessage(type: type, to: JID.parse(to), id: id)
    stanza.from = JID.parse(from)
    stanza.body = "I sent you an OMEMO encrypted message but your client doesn't seem to support that."
    try stanza.element.addChild(sender.encrypted(body))
    stanza.element.addChild(DuckoXMPP.XMLElement(name: "store", namespace: XMPPNamespaces.processingHints))
    if namesMethod {
        stanza.element.addChild(DuckoXMPP.XMLElement(
            name: "encryption", namespace: XMPPNamespaces.eme, attributes: ["namespace": XMPPNamespaces.omemoLegacy, "name": "OMEMO"]
        ))
    }
    for element in besidePayload {
        stanza.element.addChild(element)
    }
    return stanza
}

/// The reply reference, with its fallback marker over the quote, that a legacy client sends beside the payload of a
/// reply to `originalID`.
private func legacyReplyReference(to originalID: String) -> [DuckoXMPP.XMLElement] {
    let reply = DuckoXMPP.XMLElement(name: "reply", namespace: XMPPNamespaces.messageReply, attributes: ["to": "\(contact)/desktop", "id": originalID])
    var fallback = DuckoXMPP.XMLElement(name: "fallback", namespace: XMPPNamespaces.fallbackIndication, attributes: ["for": XMPPNamespaces.messageReply])
    fallback.addChild(DuckoXMPP.XMLElement(name: "body", attributes: ["start": "0", "end": "15"]))
    return [reply, fallback]
}

/// `minute` minutes into 2026-03-01 10:00 UTC, which orders the messages a test files.
private func legacyStamp(_ minute: Int) -> Date {
    Date(timeIntervalSince1970: 1_772_359_200 + TimeInterval(minute * 60))
}

/// The events `onDecryptedAmendment` reported, and whether each came from an untrusted device.
private final class EventLog {
    var events: [XMPPEvent] = []
    var untrusted: [Bool] = []
}

private func amendment(of originalID: String, isRetraction: Bool) -> DuckoXMPP.XMLElement {
    isRetraction
        ? DuckoXMPP.XMLElement(name: "retract", namespace: XMPPNamespaces.messageRetract, attributes: ["id": originalID])
        : DuckoXMPP.XMLElement(name: "replace", namespace: XMPPNamespaces.messageCorrect, attributes: ["id": originalID])
}

private func plaintextAmendment(of originalID: String, isRetraction: Bool = false, body: String = "injected", from: String, to recipient: String) -> XMPPMessage {
    var message = XMPPMessage(type: .chat, to: JID.parse(recipient)!, id: "fix-\(originalID)")
    message.from = JID.parse(from)
    message.body = body
    message.element.addChild(amendment(of: originalID, isRetraction: isRetraction))
    return message
}

private let openPGPEncryption = DuckoXMPP.XMLElement(
    name: "encryption", namespace: XMPPNamespaces.eme, attributes: ["namespace": "urn:xmpp:openpgp:0", "name": "Something else"]
)

private func encryptedStanza(
    type: XMPPMessage.MessageType = .chat, from: String, to: String, id: String, senderDeviceID: UInt32? = nil
) -> XMPPMessage {
    var message = makeEncryptedStanza(from: JID.parse(from)!, id: id, type: type, senderDeviceID: senderDeviceID)
    message.to = JID.parse(to)
    return message
}
