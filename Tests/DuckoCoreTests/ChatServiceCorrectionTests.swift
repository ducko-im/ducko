import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

// MARK: - Helpers

private let testAccountID = UUID()
private let contactJID = BareJID(localPart: "contact", domainPart: "example.com")!

private func makeStore() -> MockPersistenceStore {
    MockPersistenceStore()
}

private func makeTranscripts() -> MockTranscriptStore {
    MockTranscriptStore()
}

@MainActor
private func makeChatService(store: MockPersistenceStore, transcripts: MockTranscriptStore) -> ChatService {
    let chatService = ChatService(store: store, transcripts: transcripts, filterPipeline: MessageFilterPipeline())
    chatService.featureSource = FixedFeatureSource.archiving()
    return chatService
}

/// Seeds a 1:1 conversation with `contactJID` plus one incoming message
/// stanza-id `msg-original`. Returns the conversation id so the test can
/// assert revision bumps without re-deriving it.
@MainActor
private func seedContactConversation(
    store: MockPersistenceStore, transcripts: MockTranscriptStore
) async -> UUID {
    let conversationID = UUID()
    await store.addConversation(Conversation(
        id: conversationID, accountID: testAccountID, jid: contactJID,
        type: .chat, isMuted: false, unreadCount: 0, createdAt: Date()
    ))
    await transcripts.addMessage(ChatMessage(
        id: UUID(), conversationID: conversationID, stanzaID: "msg-original",
        fromJID: contactJID.description, body: "Original text",
        timestamp: Date(), isOutgoing: false,
        isDelivered: false, isEdited: false, type: "chat"
    ))
    return conversationID
}

// MARK: - Tests

enum ChatServiceCorrectionTests {
    struct IncomingCorrection {
        @Test
        @MainActor
        func `Message correction updates body and marks edited`() async throws {
            let store = makeStore()
            let transcripts = makeTranscripts()
            let service = makeChatService(store: store, transcripts: transcripts)
            let conversationID = await seedContactConversation(store: store, transcripts: transcripts)

            let from = try #require(JID.parse("contact@example.com/res"))
            await service.handleEvent(
                .correction(originalID: "msg-original", newBody: "Corrected text", replyFallbackRange: nil, from: from, messageType: .chat),
                accountID: testAccountID
            )

            let messages = try await transcripts.fetchMessages(for: conversationID, before: nil, limit: 50)
            #expect(messages[0].body == "Corrected text")
            #expect(messages[0].isEdited == true)
            #expect(messages[0].editedAt != nil)
        }

        @Test
        @MainActor
        func `Correction bumps messagesRevisions for the affected conversation`() async throws {
            let store = makeStore()
            let transcripts = makeTranscripts()
            let service = makeChatService(store: store, transcripts: transcripts)
            let conversationID = await seedContactConversation(store: store, transcripts: transcripts)

            // Conversation is NOT the active one — verifies the revision is
            // bumped for the *amended* conversation, not just the active one.
            // This is the load-bearing contract for `ChatWindow`s on
            // background conversations to refresh on incoming amendments.
            #expect(service.activeConversationID != conversationID)
            let beforeRevision = service.messagesRevisions[conversationID] ?? 0

            let from = try #require(JID.parse("contact@example.com/res"))
            await service.handleEvent(
                .correction(originalID: "msg-original", newBody: "Corrected text", replyFallbackRange: nil, from: from, messageType: .chat),
                accountID: testAccountID
            )

            let afterRevision = service.messagesRevisions[conversationID] ?? 0
            #expect(afterRevision > beforeRevision)
        }

        @Test
        @MainActor
        func `Retraction bumps messagesRevisions for the affected conversation`() async throws {
            // Parallel coverage to the correction case: the same `messagesChanged(in:)`
            // bridge is used by `storeRetraction`, so a regression there
            // would silently break background-window refresh for retract events
            // unless this assertion is locked in independently.
            let store = makeStore()
            let transcripts = makeTranscripts()
            let service = makeChatService(store: store, transcripts: transcripts)
            let conversationID = await seedContactConversation(store: store, transcripts: transcripts)

            #expect(service.activeConversationID != conversationID)
            let beforeRevision = service.messagesRevisions[conversationID] ?? 0

            let from = try #require(JID.parse("contact@example.com/res"))
            await service.handleEvent(
                .retraction(originalID: "msg-original", from: from, messageType: .chat),
                accountID: testAccountID
            )

            let afterRevision = service.messagesRevisions[conversationID] ?? 0
            #expect(afterRevision > beforeRevision)
        }
    }

    /// Which corrections are stored, by their time and text beside the stored one, `editedAt`.
    @MainActor
    struct Repeats {
        private static let editedAt = Date(timeIntervalSince1970: 1_772_359_200)
        private let store = makeStore()
        private let transcripts = makeTranscripts()
        private let service: ChatService

        init() {
            self.service = makeChatService(store: store, transcripts: transcripts)
        }

        struct Case: Sendable, CustomTestStringConvertible {
            let testDescription: String
            var secondsLater: TimeInterval? = 0
            var body = "B"
            /// Whether the stored correction was encrypted too.
            var isFirstDecrypted = false
            var isDecrypted = false
            var isUntrusted = false
            /// Whether the second one marks its text as a quote, which the stored one does not.
            var isQuote = false
            let isStored: Bool
        }

        private nonisolated static let cases = [
            Case(testDescription: "older", secondsLater: -1, body: "A", isStored: false),
            Case(testDescription: "same second and text", isStored: false),
            // Transcripts keep whole seconds, and an archive can name fractions.
            Case(testDescription: "same second and text, with a fraction", secondsLater: 0.4, isStored: false),
            Case(testDescription: "same second and text, newly encrypted", isDecrypted: true, isStored: true),
            Case(testDescription: "same second and text, encrypted again", isFirstDecrypted: true, isDecrypted: true, isStored: false),
            Case(
                testDescription: "same second and text, newly from an untrusted device", isFirstDecrypted: true, isDecrypted: true,
                isUntrusted: true, isStored: true
            ),
            Case(testDescription: "same second, another text", body: "C", isStored: true),
            Case(testDescription: "same second with a fraction, another text", secondsLater: 0.4, body: "C", isStored: true),
            Case(testDescription: "same second and text, marked as a quote", isQuote: true, isStored: true),
            Case(testDescription: "later, same text", secondsLater: 1, isStored: true),
            Case(testDescription: "just now", secondsLater: nil, body: "C", isStored: true),
            Case(testDescription: "just now, same text", secondsLater: nil, isStored: true)
        ]

        private func untrustedDevice(_ deviceID: UInt32) -> OMEMOSenderDevice {
            OMEMOSenderDevice(jid: contactJID, deviceID: deviceID, fingerprint: "")
        }

        private func amendment(
            _ body: String, at time: Date?, isDecrypted: Bool = false, isUntrusted: Bool = false, isQuote: Bool = false, in chat: Conversation
        ) throws -> MessageAmendment {
            var message = XMPPMessage(type: .chat, id: UUID().uuidString)
            message.from = JID.parse("contact@example.com/res")
            message.body = body
            message.element.addChild(DuckoXMPP.XMLElement(name: "replace", namespace: XMPPNamespaces.messageCorrect, attributes: ["id": "msg-original"]))
            if isQuote {
                message.element.addChild(FallbackIndication(for: XMPPNamespaces.messageReply, bodyRange: 0 ..< 1).element)
            }
            // A clock behind the stored time, for one that arrives just now.
            return try #require(MessageAmendment(
                message, timestamp: time ?? Self.editedAt.addingTimeInterval(-60), delayedTime: time, roomAuthor: nil, in: chat,
                isDecrypted: isDecrypted, untrustedDevice: isUntrusted ? untrustedDevice(1) : nil
            ))
        }

        private func apply(_ amendments: [MessageAmendment], in chat: Conversation) async -> [AmendmentOutcome] {
            var outcomes: [AmendmentOutcome] = []
            for amendment in amendments {
                await outcomes.append(service.apply(
                    amendment, in: chat, facts: service.sessionFacts(for: contactJID, accountID: testAccountID)
                ))
            }
            return outcomes
        }

        private func seed() async throws -> Conversation {
            let id = await seedContactConversation(store: store, transcripts: transcripts)
            return try #require(try await store.fetchConversations(for: testAccountID).first { $0.id == id })
        }

        private func message(in chat: Conversation) async throws -> ChatMessage {
            try #require(try await transcripts.fetchMessages(for: chat.id, before: nil, limit: 1).first)
        }

        @Test(arguments: cases)
        func `a correction beside a stored one is stored unless it adds nothing`(testCase: Case) async throws {
            let chat = try await seed()
            let time = testCase.secondsLater.map { Self.editedAt.addingTimeInterval($0) }

            let outcomes = try await apply([
                amendment("B", at: Self.editedAt, isDecrypted: testCase.isFirstDecrypted, in: chat),
                amendment(testCase.body, at: time, isDecrypted: testCase.isDecrypted, isUntrusted: testCase.isUntrusted, isQuote: testCase.isQuote, in: chat)
            ], in: chat)

            #expect(await transcripts.amendments.count == (testCase.isStored ? 2 : 1))
            let isApplied = if case .applied? = outcomes.last { true } else { false }
            #expect(isApplied == testCase.isStored)
            let stored = try await message(in: chat)
            #expect(stored.body == (testCase.isStored ? testCase.body : "B"))
            let editedAt = try #require(stored.editedAt)
            #expect(editedAt >= Self.editedAt)
            #expect(stored.isEncrypted == testCase.isDecrypted)
            #expect(stored.isFromUntrustedDevice == testCase.isUntrusted)
        }

        /// A server could have put its own file into the message it delivered in the clear.
        @Test(arguments: [false, true], [false, true])
        func `an encrypted correction brings the files and the reply of a message sent in the clear, and leaves those of an encrypted one`(
            isEncrypted: Bool, bringsAny: Bool
        ) async throws {
            let chat = try await seed()
            let clear = "https://evil.example/clear.png"
            let link = "https://upload.example.com/photo.png"
            await transcripts.addMessage(ChatMessage(
                id: UUID(), conversationID: chat.id, stanzaID: "m1", fromJID: contactJID.description, body: "Look", timestamp: Date(), isOutgoing: false,
                isDelivered: false, isEdited: false, type: "chat", replyToID: "clear", replyToJID: "x@evil.example", isEncrypted: isEncrypted,
                attachments: [Attachment(id: UUID(), url: clear)]
            ))
            var message = XMPPMessage(type: .chat, id: "c1")
            message.from = JID.parse("contact@example.com/res")
            message.body = "Look here"
            message.element.addChild(DuckoXMPP.XMLElement(name: "replace", namespace: XMPPNamespaces.messageCorrect, attributes: ["id": "m1"]))
            if bringsAny {
                message.element.addChild(DuckoXMPP.XMLElement(
                    name: "reply", namespace: XMPPNamespaces.messageReply, attributes: ["id": "q1", "to": testJIDString]
                ))
                message.element.addChild(ChatService.oobElement(for: Attachment(id: UUID(), url: link)))
            }
            let correction = try #require(MessageAmendment(message, timestamp: Date(), roomAuthor: nil, in: chat, isDecrypted: true))

            _ = await apply([correction], in: chat)

            let stored = try #require(try await transcripts.findMessages(stanzaID: "m1", conversationID: chat.id).first)
            #expect(stored.body == "Look here")
            #expect(stored.isEncrypted)
            #expect(stored.attachments.map(\.url) == (isEncrypted ? [clear] : bringsAny ? [link] : []))
            #expect(stored.replyToID == (isEncrypted ? "clear" : bringsAny ? "q1" : nil))
            #expect(stored.replyToJID == (isEncrypted ? "x@evil.example" : bringsAny ? testJIDString : nil))
        }

        @Test func `a repeated retraction is stored again only when it newly marks the message`() async throws {
            let chat = try await seed()
            var stanza = XMPPMessage(type: .chat, id: "r1")
            stanza.from = JID.parse("contact@example.com/res")
            stanza.element.addChild(DuckoXMPP.XMLElement(name: "retract", namespace: XMPPNamespaces.messageRetract, attributes: ["id": "msg-original"]))
            let devices = [nil, nil, untrustedDevice(1), untrustedDevice(1), untrustedDevice(2), untrustedDevice(1)]
            let retractions = try devices.map { device in
                try #require(MessageAmendment(
                    stanza, timestamp: Self.editedAt, delayedTime: Self.editedAt, roomAuthor: nil, in: chat, isDecrypted: true,
                    untrustedDevice: device
                ))
            }

            let outcomes = await apply(retractions, in: chat)

            #expect(outcomes.map { if case .applied = $0 { true } else { false } } == [true, false, true, false, true, false])
            #expect(await transcripts.amendments.count == 3)
            #expect(try await message(in: chat).untrustedDevices == [untrustedDevice(1), untrustedDevice(2)])
        }

        @Test func `a retracted message takes no correction`() async throws {
            let chat = try await seed()
            try await transcripts.appendAmendment(TranscriptAmendment(action: .retract, targetMessageID: message(in: chat).id), conversationID: chat.id)
            _ = try await apply([amendment("B", at: nil, in: chat)], in: chat)
            #expect(await transcripts.amendments.count == 1)
            #expect(try await message(in: chat).body.isEmpty)
        }

        /// The archive is read from its end, so the last text is met first.
        @Test func `A, B and A again read from the end leave A, and a second read adds nothing`() async throws {
            let chat = try await seed()
            let texts = [("A", 20.0), ("B", 10), ("A", 0)]
            for _ in 0 ..< 2 {
                _ = try await apply(texts.map { try amendment($0.0, at: Self.editedAt.addingTimeInterval($0.1), in: chat) }, in: chat)
            }
            #expect(try await message(in: chat).body == "A")
            #expect(await transcripts.amendments.count == 1)
        }

        @Test func `an equal text that arrives live after a missed one keeps the missed one from replacing it`() async throws {
            let chat = try await seed()
            let now = Date()
            _ = try await apply([amendment("A", at: Self.editedAt, in: chat)], in: chat)
            try await service.handleEvent(
                .correction(originalID: "msg-original", newBody: "A", from: #require(JID.parse("contact@example.com/res")), messageType: .chat),
                accountID: testAccountID
            )
            _ = try await apply([amendment("missed", at: now.addingTimeInterval(-60), in: chat)], in: chat)
            #expect(try await message(in: chat).body == "A")
        }

        @Test func `once an encrypted correction applied, one in the clear is refused`() async throws {
            let chat = try await seed()
            _ = try await apply([amendment("secret", at: nil, isDecrypted: true, in: chat), amendment("clear", at: nil, in: chat)], in: chat)
            let stored = try await message(in: chat)
            #expect(stored.body == "secret")
            #expect(stored.isEncrypted)
        }
    }

    struct SenderVerification {
        @Test
        @MainActor
        func `Correction rejected when sender does not match`() async throws {
            let store = makeStore()
            let transcripts = makeTranscripts()
            let service = makeChatService(store: store, transcripts: transcripts)

            let conversationID = UUID()
            await store.addConversation(Conversation(
                id: conversationID, accountID: testAccountID, jid: contactJID,
                type: .chat, isMuted: false, unreadCount: 0, createdAt: Date()
            ))
            let message = ChatMessage(
                id: UUID(), conversationID: conversationID, stanzaID: "msg-original",
                fromJID: contactJID.description, body: "Original text",
                timestamp: Date(), isOutgoing: false,
                isDelivered: false, isEdited: false, type: "chat"
            )
            await transcripts.addMessage(message)

            let attacker = try #require(JID.parse("attacker@evil.com/res"))
            await service.handleEvent(
                .correction(originalID: "msg-original", newBody: "Hacked text", replyFallbackRange: nil, from: attacker, messageType: .chat),
                accountID: testAccountID
            )

            let messages = try await transcripts.fetchMessages(for: conversationID, before: nil, limit: 50)
            #expect(messages[0].body == "Original text")
            #expect(messages[0].isEdited == false)
            #expect(messages[0].editedAt == nil)
        }

        /// Stanza IDs are unique only per sender, so the contact's ID can match one the user gave their own message.
        @Test
        @MainActor
        func `Correction edits the contact's message when the user's own message shares its ID`() async throws {
            let store = makeStore()
            let transcripts = makeTranscripts()
            let service = makeChatService(store: store, transcripts: transcripts)

            let conversationID = UUID()
            await store.addConversation(Conversation(
                id: conversationID, accountID: testAccountID, jid: contactJID,
                type: .chat, isMuted: false, unreadCount: 0, createdAt: Date()
            ))
            let own = ChatMessage(
                id: UUID(), conversationID: conversationID, stanzaID: "shared-id",
                fromJID: contactJID.description, body: "Own text",
                timestamp: Date(), isOutgoing: true,
                isDelivered: false, isEdited: false, type: "chat"
            )
            let contacts = ChatMessage(
                id: UUID(), conversationID: conversationID, stanzaID: "shared-id",
                fromJID: contactJID.description, body: "Contact text",
                timestamp: Date(), isOutgoing: false,
                isDelivered: false, isEdited: false, type: "chat"
            )
            await transcripts.addMessage(own)
            await transcripts.addMessage(contacts)

            let from = try #require(JID.parse("contact@example.com/res"))
            await service.handleEvent(
                .correction(originalID: "shared-id", newBody: "Corrected text", replyFallbackRange: nil, from: from, messageType: .chat),
                accountID: testAccountID
            )

            let messages = try await transcripts.fetchMessages(for: conversationID, before: nil, limit: 50)
            let ownAfter = try #require(messages.first { $0.id == own.id })
            let contactsAfter = try #require(messages.first { $0.id == contacts.id })
            #expect(ownAfter.body == "Own text")
            #expect(contactsAfter.body == "Corrected text")
        }
    }

    struct OutgoingCorrection {
        /// A reply without its author can't be sent again, so the encrypted message must not show one.
        @Test
        @MainActor
        func `an encrypted correction is stored with the reply it carries`() async {
            let service = makeChatService(store: makeStore(), transcripts: makeTranscripts())
            let chat = ConversationKind.contact.conversation(accountID: testAccountID)
            var original = ConversationKind.contact.message(in: chat, stanzaID: "own-1", body: "Look", isOutgoing: true)
            original.replyToID = "q1"
            for author in [nil, testJIDString] {
                original.replyToJID = author
                let edit = await service.ownCorrection(of: original, newBody: "Edited", in: chat, accountID: testAccountID).edit(isEncrypted: true)
                #expect(edit.replyToID == author.map { _ in "q1" })
                #expect(edit.replyToJID == author)
            }
        }

        /// A correction re-sends everything the message carried (XEP-0308 §4).
        @Test(arguments: ConversationKind.allCases)
        @MainActor
        func `Correcting a message re-sends its reply and its attachment`(kind: ConversationKind) async throws {
            let (harness, conversation) = try await kind.connected()
            let link = "https://upload.example.com/photo.png"
            var original = kind.message(in: conversation, stanzaID: "own-1", body: "> Hi\nLook", isOutgoing: true)
            original.replyToID = "q1"
            original.replyToJID = kind.recipient
            original.replyFallbackRange = 0 ..< 5
            original.attachments = [Attachment(id: UUID(), url: link, fileName: "photo.png")]
            await harness.transcripts.addMessage(original)

            try await harness.chatService.sendCorrection(of: original, newBody: "Look at this", in: conversation, accountID: harness.accountID)

            let sent = try #require(await harness.transport.waitForSent { $0.contains("<replace") })
            #expect(sent.contains("to=\"\(kind.recipient)\"") && sent.contains("type=\"\(kind.messageType)\""))
            #expect(sent.contains("<replace xmlns=\"urn:xmpp:message-correct:0\" id=\"own-1\"/>"))
            #expect(sent.contains("<body>&gt; Hi\nLook at this</body>"))
            #expect(sent.contains("<reply xmlns=\"urn:xmpp:reply:0\" id=\"q1\" to=\"\(kind.recipient)\"/>"))
            #expect(sent.contains("<fallback xmlns=\"urn:xmpp:fallback:0\" for=\"urn:xmpp:reply:0\"><body end=\"5\" start=\"0\"/></fallback>"))
            #expect(sent.contains("<x xmlns=\"jabber:x:oob\"><url>\(link)</url></x>"))

            await harness.accountService.disconnect(accountID: harness.accountID)
        }

        /// Otherwise the second could land first, and the first would then stand as the message's text.
        @Test(arguments: ConversationKind.allCases)
        @MainActor
        func `A second correction of a message is refused while the first is still being sent`(kind: ConversationKind) async throws {
            let (harness, conversation) = try await kind.connected()
            let original = kind.message(in: conversation, stanzaID: "own-1", body: "Typo", isOutgoing: true)
            let other = kind.message(in: conversation, stanzaID: "own-2", body: "Other", isOutgoing: true)
            await harness.transcripts.addMessage(original)
            await harness.transcripts.addMessage(other)
            // Only the first is held, so a second that got through would be sent rather than wait behind it.
            await harness.transport.blockSends { $0.contains("<body>First</body>") }
            let service = harness.chatService
            let first = Task { try await service.sendCorrection(of: original, newBody: "First", in: conversation, accountID: harness.accountID) }
            await harness.transport.waitForBlockedSend()
            #expect(service.isCorrecting(original))

            let error = await #expect(throws: ChatService.ChatServiceError.self) {
                try await service.sendCorrection(of: original, newBody: "Second", in: conversation, accountID: harness.accountID)
            }
            let isInFlight = if case .correctionInFlight? = error { true } else { false }
            #expect(isInFlight)
            try await service.sendCorrection(of: other, newBody: "Other fixed", in: conversation, accountID: harness.accountID)
            await harness.transport.releaseBlockedSends()
            try await first.value

            #expect(!service.isCorrecting(original))
            try await service.sendCorrection(of: original, newBody: "Third", in: conversation, accountID: harness.accountID)
            let sent = await harness.transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }.filter { $0.contains("<replace") }
            #expect(sent.count == 3)
            #expect(!sent.contains { $0.contains("<body>Second</body>") })

            await harness.accountService.disconnect(accountID: harness.accountID)
        }
    }

    struct EncryptedElsewhere {
        /// An editor opened before holds a copy from when the message was not encrypted. The encrypted correction still waits.
        @Test(arguments: ConversationKind.allCases, [false, true])
        @MainActor
        func `the user's change of a message encrypted since never goes out in the clear`(kind: ConversationKind, isRetraction: Bool) async throws {
            let (harness, conversation) = try await kind.connected()
            let original = kind.message(in: conversation, stanzaID: "own-1", serverID: "s1", body: "Look", isOutgoing: true)
            await harness.transcripts.addMessage(original)
            let release = AsyncSemaphore()
            harness.chatService.holdArrivals(from: conversation.jid, accountID: harness.accountID, until: release) {
                let edit = TranscriptAmendment(action: .edit, targetMessageID: original.id, body: "secret", isEncrypted: true)
                try await harness.transcripts.appendAmendment(edit, conversationID: conversation.id)
            }

            let sending = Task {
                if isRetraction {
                    try await harness.chatService.retractMessage(original, in: conversation, accountID: harness.accountID)
                } else {
                    try await harness.chatService.sendCorrection(of: original, newBody: "Edited", in: conversation, accountID: harness.accountID)
                }
            }
            await Task { @MainActor in }.value
            await release.signal()

            // Without an encryption service, an encrypted send is refused.
            await #expect(throws: ChatService.ChatServiceError.self) { try await sending.value }
            let sent = await harness.transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            #expect(!sent.contains { $0.hasPrefix("<message") })
            await harness.accountService.disconnect(accountID: harness.accountID)
        }
    }

    /// Another device's encrypted correction arrives once this one has read the message as one in the clear.
    struct EncryptedMeanwhile {
        private static func encryptedEdit(of message: ChatMessage) -> TranscriptAmendment {
            TranscriptAmendment(action: .edit, targetMessageID: message.id, body: "secret", isEncrypted: true)
        }

        /// Trying again encrypts it, which a room's private chat can't.
        private static func isRefusal(_ error: ChatService.ChatServiceError?, in kind: ConversationKind) -> Bool {
            switch error {
            case .messageEncryptedMeanwhile?: kind != .privateChat
            case .encryptionFailed?: kind == .privateChat
            default: false
            }
        }

        @Test(arguments: ConversationKind.allCases)
        @MainActor
        func `a correction about to go out in the clear is refused once the message is encrypted`(kind: ConversationKind) async throws {
            let (harness, conversation) = try await kind.connected()
            let original = kind.message(in: conversation, stanzaID: "own-1", body: "Look", isOutgoing: true)
            await harness.transcripts.addMessage(original)
            let service = harness.chatService
            let (first, second) = (AsyncSemaphore(), AsyncSemaphore())
            service.holdArrivals(from: conversation.jid, accountID: harness.accountID, until: first)
            let sending = Task { try await service.sendCorrection(of: original, newBody: "Edited", in: conversation, accountID: harness.accountID) }
            await Task { @MainActor in }.value
            service.holdArrivals(from: conversation.jid, accountID: harness.accountID, until: second) {
                try await harness.transcripts.appendAmendment(Self.encryptedEdit(of: original), conversationID: conversation.id)
            }

            await first.signal()
            await leaveTimeForUnwantedWork()
            await second.signal()

            let error = await #expect(throws: ChatService.ChatServiceError.self) { try await sending.value }
            #expect(Self.isRefusal(error, in: kind))
            let sent = await harness.transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            #expect(!sent.contains { $0.hasPrefix("<message") })
            await harness.accountService.disconnect(accountID: harness.accountID)
        }

        /// It would show with a lock, though the server could read it. It went out, so the user is told.
        @Test(arguments: ConversationKind.allCases)
        @MainActor
        func `a correction sent in the clear is not stored on a message encrypted during the send`(kind: ConversationKind) async throws {
            let (harness, conversation) = try await kind.connected()
            let original = kind.message(in: conversation, stanzaID: "own-1", body: "Look", isOutgoing: true)
            await harness.transcripts.addMessage(original)
            await harness.transport.blockSends { $0.contains("<replace") }
            let sending = Task {
                try await harness.chatService.sendCorrection(of: original, newBody: "Edited", in: conversation, accountID: harness.accountID)
            }
            await harness.transport.waitForBlockedSend()
            try await harness.transcripts.appendAmendment(Self.encryptedEdit(of: original), conversationID: conversation.id)

            await harness.transport.releaseBlockedSends()

            let error = await #expect(throws: ChatService.ChatServiceError.self) { try await sending.value }
            #expect(Self.isRefusal(error, in: kind))
            #expect(try await harness.transcripts.findMessage(id: original.id, conversationID: conversation.id)?.body == "secret")
            #expect(await harness.transcripts.amendments.count == 1)
            await harness.accountService.disconnect(accountID: harness.accountID)
        }

        @Test(arguments: ConversationKind.allCases)
        @MainActor
        func `a correction of a message retracted during its send fails and is not stored`(kind: ConversationKind) async throws {
            let (harness, conversation) = try await kind.connected()
            let original = kind.message(in: conversation, stanzaID: "own-1", body: "Look", isOutgoing: true)
            await harness.transcripts.addMessage(original)
            await harness.transport.blockSends { $0.contains("<replace") }
            let sending = Task {
                try await harness.chatService.sendCorrection(of: original, newBody: "Edited", in: conversation, accountID: harness.accountID)
            }
            await harness.transport.waitForBlockedSend()
            try await harness.transcripts.appendAmendment(
                TranscriptAmendment(action: .retract, targetMessageID: original.id), conversationID: conversation.id
            )

            await harness.transport.releaseBlockedSends()

            let error = await #expect(throws: ChatService.ChatServiceError.self) { try await sending.value }
            let isRetracted = if case .messageRetracted? = error { true } else { false }
            #expect(isRetracted)
            #expect(await harness.transcripts.amendments.count == 1)
            await harness.accountService.disconnect(accountID: harness.accountID)
        }

        /// One the user accepts unencrypted goes out, and says so.
        @Test(arguments: [false, true])
        @MainActor
        func `a reaction about to go out in the clear once the message is encrypted needs the user's consent`(isAccepted: Bool) async throws {
            let (harness, conversation) = try await ConversationKind.contact.connected()
            let message = ConversationKind.contact.message(in: conversation, stanzaID: "q1", body: "Look", isOutgoing: false)
            await harness.transcripts.addMessage(message)
            let service = harness.chatService
            let (first, second) = (AsyncSemaphore(), AsyncSemaphore())
            service.holdArrivals(from: conversation.jid, accountID: harness.accountID, until: first)
            let sending = Task {
                try await service.toggleReaction("👍", on: message, in: conversation, acceptsUnencrypted: isAccepted, accountID: harness.accountID)
            }
            await leaveTimeForUnwantedWork()
            service.holdArrivals(from: conversation.jid, accountID: harness.accountID, until: second) {
                try await harness.transcripts.appendAmendment(Self.encryptedEdit(of: message), conversationID: conversation.id)
            }

            await first.signal()
            await leaveTimeForUnwantedWork()
            await second.signal()

            if isAccepted {
                let isMissing = if case .missing = try await sending.value.encryption { true } else { false }
                #expect(isMissing)
            } else {
                let error = await #expect(throws: ChatService.ChatServiceError.self) { _ = try await sending.value }
                let isRefused = if case .reactionNotEncrypted? = error { true } else { false }
                #expect(isRefused)
            }
            let sent = await harness.transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            #expect(sent.contains { $0.hasPrefix("<message") } == isAccepted)
            await harness.accountService.disconnect(accountID: harness.accountID)
        }
    }

    struct ReactionElsewhere {
        /// The encrypted correction still waits as the user reacts.
        @Test
        @MainActor
        func `a reaction to a message encrypted since does not go out in the clear unasked`() async throws {
            let harness = try await makeFilterHarness(modules: [ChatModule()], filters: [])
            let conversation = ConversationKind.contact.conversation(accountID: harness.accountID)
            try await harness.store.upsertConversation(conversation)
            let message = ConversationKind.contact.message(in: conversation, stanzaID: "q1", body: "Look", isOutgoing: false)
            await harness.transcripts.addMessage(message)
            let release = AsyncSemaphore()
            harness.chatService.holdArrivals(from: conversation.jid, accountID: harness.accountID, until: release) {
                let edit = TranscriptAmendment(action: .edit, targetMessageID: message.id, body: "secret", isEncrypted: true)
                try await harness.transcripts.appendAmendment(edit, conversationID: conversation.id)
            }

            let sending = Task {
                try await harness.chatService.toggleReaction("👍", on: message, in: conversation, acceptsUnencrypted: false, accountID: harness.accountID)
            }
            await leaveTimeForUnwantedWork()
            await release.signal()

            // Without an encryption service, an encrypted send is refused.
            await #expect(throws: ChatService.ChatServiceError.self) { _ = try await sending.value }
            let sent = await harness.transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            #expect(!sent.contains { $0.hasPrefix("<message") })
            await harness.accountService.disconnect(accountID: harness.accountID)
        }
    }

    struct OutgoingGuard {
        @Test(arguments: ConversationKind.allCases)
        @MainActor
        func `sendCorrection rejects message that is not outgoing`(kind: ConversationKind) async {
            let store = makeStore()
            let service = makeChatService(store: store, transcripts: makeTranscripts())
            let conversation = kind.conversation(accountID: testAccountID)
            await store.addConversation(conversation)
            let incoming = kind.message(in: conversation, stanzaID: "msg-original", body: "Original text", isOutgoing: false)

            await expectNotOutgoingMessage {
                try await service.sendCorrection(of: incoming, newBody: "edited", in: conversation, accountID: testAccountID)
            }
        }

        @Test(arguments: ConversationKind.allCases)
        @MainActor
        func `sendCorrection rejects outgoing message without stanzaID`(kind: ConversationKind) async {
            let store = makeStore()
            let service = makeChatService(store: store, transcripts: makeTranscripts())
            let conversation = kind.conversation(accountID: testAccountID)
            await store.addConversation(conversation)
            let outgoingNoStanza = kind.message(in: conversation, stanzaID: nil, body: "Never sent", isOutgoing: true)

            await expectNotOutgoingMessage {
                try await service.sendCorrection(of: outgoingNoStanza, newBody: "edited", in: conversation, accountID: testAccountID)
            }
        }

        /// Otherwise the correction would go to this conversation's peer while its amendment is written in another one.
        @Test(arguments: ConversationKind.allCases)
        @MainActor
        func `sendCorrection rejects message from a different conversation`(kind: ConversationKind) async {
            let store = makeStore()
            let service = makeChatService(store: store, transcripts: makeTranscripts())
            let conversation = kind.conversation(accountID: testAccountID)
            await store.addConversation(conversation)
            let foreignOutgoing = kind.message(in: kind.conversation(accountID: testAccountID), stanzaID: "ducko-99", body: "Elsewhere", isOutgoing: true)

            let error = await #expect(throws: ChatService.ChatServiceError.self) {
                try await service.sendCorrection(of: foreignOutgoing, newBody: "edited", in: conversation, accountID: testAccountID)
            }
            let isNotInConversation = if case .messageNotInConversation? = error { true } else { false }
            #expect(isNotInConversation)
        }

        /// The chat can draw a message from before its retraction, and the retraction can arrive while it is edited.
        @Test(arguments: ConversationKind.allCases)
        @MainActor
        func `sendCorrection refuses a message the store holds as retracted and sends nothing`(kind: ConversationKind) async throws {
            let harness = try await makeFilterHarness(modules: [ChatModule(), MUCModule()], filters: [])
            let conversation = kind.conversation(accountID: harness.accountID)
            try await harness.store.upsertConversation(conversation)
            let original = kind.message(in: conversation, stanzaID: "own-1", body: "Look", isOutgoing: true)
            await harness.transcripts.addMessage(original)
            try await harness.transcripts.appendAmendment(
                TranscriptAmendment(action: .retract, targetMessageID: original.id), conversationID: conversation.id
            )

            let error = await #expect(throws: ChatService.ChatServiceError.self) {
                try await harness.chatService.sendCorrection(of: original, newBody: "Edited", in: conversation, accountID: harness.accountID)
            }

            let isRetracted = if case .messageRetracted? = error { true } else { false }
            #expect(isRetracted)
            let sent = await harness.transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            #expect(!sent.contains { $0.hasPrefix("<message") })
            let edits = await harness.transcripts.amendments.filter { $0.amendment.action == .edit }
            #expect(edits.isEmpty)
            await harness.accountService.disconnect(accountID: harness.accountID)
        }

        /// Falling back to the chat's copy would re-send a reply quote the chat hides, or correct a retracted message.
        @Test(arguments: ConversationKind.allCases)
        @MainActor
        func `sendCorrection fails and sends nothing when the stored message cannot be read`(kind: ConversationKind) async throws {
            let harness = try await makeFilterHarness(modules: [ChatModule(), MUCModule()], filters: [])
            let conversation = kind.conversation(accountID: harness.accountID)
            try await harness.store.upsertConversation(conversation)
            let original = kind.message(in: conversation, stanzaID: "own-1", body: "Look", isOutgoing: true)
            await harness.transcripts.addMessage(original)
            await harness.transcripts.setFindMessageByIDError(CocoaError(.fileReadCorruptFile))

            await #expect(throws: CocoaError.self) {
                try await harness.chatService.sendCorrection(of: original, newBody: "Edited", in: conversation, accountID: harness.accountID)
            }

            let sent = await harness.transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            #expect(!sent.contains { $0.hasPrefix("<message") })
            let edits = await harness.transcripts.amendments.filter { $0.amendment.action == .edit }
            #expect(edits.isEmpty)
            await harness.accountService.disconnect(accountID: harness.accountID)
        }
    }
}
