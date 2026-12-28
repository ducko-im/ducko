import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let contactJID = BareJID(localPart: "contact", domainPart: "example.com")!
private let roomJID = BareJID(localPart: "room", domainPart: "conference.example.com")!
private let smiley = "\u{1F60A}"

/// A connected `ChatService` whose filter pipeline holds `filters`, so what its sends put on `transport` and in the
/// transcript can be read back.
@MainActor
struct FilterHarness {
    let store: MockPersistenceStore
    let transcripts: MockTranscriptStore
    let transport: MockTransport
    let accountService: AccountService
    let chatService: ChatService
    let accountID: UUID
}

@MainActor
func makeFilterHarness(
    modules: [any XMPPModule], filters: [any MessageFilter], transport: MockTransport = MockTransport()
) async throws -> FilterHarness {
    let store = MockPersistenceStore()
    let transcripts = MockTranscriptStore()
    let factory = MockXMPPClientFactory(transport: transport, modules: modules)
    let accountService = makeAccountService(store: store, clientFactory: factory)
    let pipeline = MessageFilterPipeline()
    for filter in filters {
        await pipeline.register(filter)
    }
    let chatService = ChatService(store: store, transcripts: transcripts, filterPipeline: pipeline)
    chatService.setAccountService(accountService)

    let connectTask = Task { @MainActor in
        try await accountService.createAndConnect(
            jidString: testJIDString, password: "secret", host: "example.com", port: 5222
        )
    }
    await simulateNoTLSConnect(transport)
    let accountID = try await connectedAccountID(from: connectTask, on: accountService)

    return FilterHarness(
        store: store, transcripts: transcripts, transport: transport,
        accountService: accountService, chatService: chatService, accountID: accountID
    )
}

@MainActor
func seedPlaintextRoom(_ harness: FilterHarness) async throws -> Conversation {
    let conversation = Conversation(
        id: UUID(), accountID: harness.accountID, jid: roomJID, type: .groupchat,
        isMuted: false, unreadCount: 0,
        roomNickname: "alice", encryptionEnabled: false, createdAt: Date()
    )
    try await harness.store.upsertConversation(conversation)
    return conversation
}

@MainActor
func seedPlaintextChat(_ harness: FilterHarness) async throws -> Conversation {
    let conversation = Conversation(
        id: UUID(), accountID: harness.accountID, jid: contactJID, type: .chat,
        isMuted: false, unreadCount: 0,
        encryptionEnabled: false, createdAt: Date()
    )
    try await harness.store.upsertConversation(conversation)
    return conversation
}

/// Records for each text it filters whether its links may be fetched for a preview.
private actor PreviewPermissions: MessageFilter {
    nonisolated let priority = 1000
    private(set) var recorded: [Bool] = []

    func filter(_ content: MessageContent, direction _: FilterDirection, context: FilterContext) async -> MessageContent {
        recorded.append(context.allowLinkPreviewFetches)
        return content
    }
}

// MARK: - Tests

enum ChatServiceFilterTests {
    struct GroupSend {
        @Test
        @MainActor
        func `sendGroupMessage runs the body through the pipeline: persists and sends the transformed body`() async throws {
            let harness = try await makeFilterHarness(modules: [MUCModule()], filters: [EmojiFilter()])
            let conversation = try await seedPlaintextRoom(harness)
            await harness.chatService.selectConversation(conversation.id, accountID: harness.accountID)

            await harness.chatService.confirmJoin(of: roomJID, accountID: harness.accountID)
            try await harness.chatService.sendGroupMessage(to: roomJID, body: "hi :)", accountID: harness.accountID)

            let persisted = try #require(await harness.transcripts.messages.first)
            #expect(persisted.body == "hi \(smiley)")

            let sentStrings = await harness.transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            #expect(sentStrings.contains { $0.contains("<body>hi \(smiley)</body>") })
            #expect(!sentStrings.contains { $0.contains(":)") })

            await harness.accountService.disconnect(accountID: harness.accountID)
        }
    }

    struct PrivateSend {
        @Test
        @MainActor
        func `a private message in a room is stored and sent with its emoticons turned into emoji`() async throws {
            let harness = try await makeFilterHarness(modules: [MUCModule()], filters: [EmojiFilter()])
            let conversation = ConversationKind.privateChat.conversation(accountID: harness.accountID)
            try await harness.store.upsertConversation(conversation)

            try await harness.chatService.sendMessage("hi :)", in: conversation, accountID: harness.accountID)

            #expect(await harness.transcripts.messages.map(\.body) == ["hi \(smiley)"])
            let sentStrings = await harness.transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            #expect(sentStrings.contains { $0.contains("<body>hi \(smiley)</body>") })

            await harness.accountService.disconnect(accountID: harness.accountID)
        }
    }

    struct GroupCorrection {
        @Test
        @MainActor
        func `sendGroupCorrection runs the edited body through the pipeline, writing transformed body and htmlBody`() async throws {
            let harness = try await makeFilterHarness(modules: [MUCModule()], filters: [StylingFilter(), EmojiFilter()])
            let conversation = try await seedPlaintextRoom(harness)
            await harness.chatService.confirmJoin(of: roomJID, accountID: harness.accountID, as: "alice")
            let original = ChatMessage(
                id: UUID(), conversationID: conversation.id, stanzaID: "orig-1",
                fromJID: roomJID.description, body: "old", timestamp: Date(),
                isOutgoing: true, isDelivered: false, isEdited: false, type: "groupchat"
            )
            await harness.transcripts.addMessage(original)

            try await harness.chatService.sendCorrection(of: original, newBody: "*hi* :)", in: conversation, accountID: harness.accountID)

            let amendment = try #require(await harness.transcripts.amendments.last)
            #expect(amendment.amendment.action == .edit)
            #expect(amendment.amendment.body == "*hi* \(smiley)")
            let html = try #require(amendment.amendment.htmlBody)
            #expect(html.contains("<strong>hi</strong>"))

            await harness.accountService.disconnect(accountID: harness.accountID)
        }
    }

    struct OneToOneCorrection {
        @Test
        @MainActor
        func `sendCorrection runs the edited body through the pipeline, writing transformed body and htmlBody`() async throws {
            let harness = try await makeFilterHarness(modules: [ChatModule()], filters: [StylingFilter(), EmojiFilter()])
            let conversation = try await seedPlaintextChat(harness)
            let original = ChatMessage(
                id: UUID(), conversationID: conversation.id, stanzaID: "orig-1",
                fromJID: contactJID.description, body: "old", timestamp: Date(),
                isOutgoing: true, isDelivered: false, isEdited: false, type: "chat"
            )
            await harness.transcripts.addMessage(original)

            try await harness.chatService.sendCorrection(of: original, newBody: "*hi* :)", in: conversation, accountID: harness.accountID)

            let amendment = try #require(await harness.transcripts.amendments.last)
            #expect(amendment.amendment.action == .edit)
            #expect(amendment.amendment.body == "*hi* \(smiley)")
            let html = try #require(amendment.amendment.htmlBody)
            #expect(html.contains("<strong>hi</strong>"))

            await harness.accountService.disconnect(accountID: harness.accountID)
        }
    }

    struct OwnMUCEcho {
        @Test
        @MainActor
        func `the room's echo of our own correction is filtered, so its amendment keeps htmlBody`() async throws {
            let harness = try await makeFilterHarness(modules: [MUCModule()], filters: [StylingFilter(), EmojiFilter()])
            let conversation = try await seedPlaintextRoom(harness)
            await harness.chatService.confirmJoin(of: roomJID, accountID: harness.accountID, as: "alice")

            let original = ChatMessage(
                id: UUID(), conversationID: conversation.id, stanzaID: "orig-1",
                fromJID: roomJID.description, body: "old", timestamp: Date(),
                isOutgoing: true, isDelivered: false, isEdited: false, type: "groupchat"
            )
            await harness.transcripts.addMessage(original)

            try await harness.chatService.sendCorrection(of: original, newBody: "*hi* :)", in: conversation, accountID: harness.accountID)
            // The room echoes back the body we sent (already emoji-transformed on the wire), from the account's real JID
            // in a room without occupant ids.
            let echoFrom = try #require(JID.parse("\(roomJID.description)/alice"))
            let echoAuthor = RoomAuthorIdentity(roomSupportsOccupantIDs: false, realJID: BareJID.parse(testJIDString))
            await harness.chatService.handleEvent(
                .messageCorrected(
                    originalID: "orig-1", newBody: "*hi* \(smiley)", replyFallbackRange: nil, from: echoFrom, messageType: .groupchat, roomAuthor: echoAuthor
                ),
                accountID: harness.accountID
            )

            let amendments = await harness.transcripts.amendments.filter { $0.amendment.targetStanzaID == "orig-1" }
            #expect(amendments.count == 2)
            let echoAmendment = try #require(amendments.last)
            #expect(echoAmendment.amendment.body == "*hi* \(smiley)")
            let html = try #require(echoAmendment.amendment.htmlBody)
            #expect(html.contains("<strong>hi</strong>"))

            await harness.accountService.disconnect(accountID: harness.accountID)
        }
    }

    struct IncomingPeerCorrection {
        @Test
        @MainActor
        func `a peer's correction is filtered, so its amendment carries htmlBody`() async throws {
            let harness = try await makeFilterHarness(modules: [], filters: [StylingFilter()])
            let conversation = try await seedPlaintextRoom(harness)
            let original = ChatMessage(
                id: UUID(), conversationID: conversation.id, stanzaID: "peer-1",
                fromJID: "bob", roomSender: RoomSenderIdentity(realJID: "bob@example.com"), body: "old", timestamp: Date(),
                isOutgoing: false, isDelivered: false, isEdited: false, type: "groupchat"
            )
            await harness.transcripts.addMessage(original)

            let peerFrom = try #require(JID.parse("\(roomJID.description)/bob"))
            let peerAuthor = RoomAuthorIdentity(roomSupportsOccupantIDs: false, realJID: BareJID(localPart: "bob", domainPart: "example.com"))
            await harness.chatService.handleEvent(
                .messageCorrected(
                    originalID: "peer-1", newBody: "*hi*", replyFallbackRange: nil, from: peerFrom, messageType: .groupchat, roomAuthor: peerAuthor
                ),
                accountID: harness.accountID
            )

            let amendment = try #require(await harness.transcripts.amendments.last)
            #expect(amendment.amendment.action == .edit)
            #expect(amendment.amendment.body == "*hi*")
            let html = try #require(amendment.amendment.htmlBody)
            #expect(html.contains("<strong>hi</strong>"))

            await harness.accountService.disconnect(accountID: harness.accountID)
        }
    }

    struct SentReplyCarbon {
        @Test
        @MainActor
        func `a sent carbon of a reply keeps the emoticon in its quote, so the quote's range still fits its body`() async throws {
            let harness = try await makeFilterHarness(modules: [], filters: [StylingFilter(), EmojiFilter()])
            _ = try await seedPlaintextChat(harness)
            let reply = MessageReply(to: "c1", by: .bare(contactJID), quoting: ":) earlier")
            var stanza = XMPPMessage(type: .chat, to: .bare(contactJID), id: "sent-1")
            stanza.from = JID.parse("\(testJIDString)/phone")
            stanza.body = reply.body(replying: "ok :)")
            for element in reply.elements {
                stanza.element.addChild(element)
            }

            await harness.chatService.handleEvent(
                .messageCarbonSent(ForwardedMessage(message: stanza, timestamp: nil)), accountID: harness.accountID
            )

            let stored = try #require(await harness.transcripts.messages.first)
            #expect(stored.body == "> :) earlier\nok :)")
            #expect(stored.replyFallbackRange == 0 ..< 13)
            // The display-only HTML covers only the reply's own text, which has no styling.
            #expect(stored.htmlBody == nil)
            #expect(stored.hidingReplyFallback().body == "ok :)")

            await harness.accountService.disconnect(accountID: harness.accountID)
        }
    }

    struct SentElsewhere {
        /// The recipient and the archive have the text as the sending device wrote it.
        @Test
        @MainActor
        func `what another device sent and corrected keeps its emoticons`() async throws {
            let harness = try await makeFilterHarness(modules: [], filters: [StylingFilter(), EmojiFilter()])
            let conversation = try await seedPlaintextChat(harness)
            var stanza = XMPPMessage(type: .chat, to: .bare(contactJID), id: "sent-1")
            stanza.from = JID.parse("\(testJIDString)/phone")
            stanza.body = ":)"
            var correction = XMPPMessage(type: .chat, to: .bare(contactJID), id: "sent-2")
            correction.from = stanza.from
            correction.body = ":("
            correction.element.addChild(DuckoXMPP.XMLElement(name: "replace", namespace: XMPPNamespaces.messageCorrect, attributes: ["id": "sent-1"]))
            var encrypted = XMPPMessage(type: .chat, to: .bare(contactJID), id: "sent-3")
            encrypted.from = stanza.from

            await harness.chatService.handleEvent(.messageCarbonSent(ForwardedMessage(message: stanza, timestamp: nil)), accountID: harness.accountID)
            #expect(await harness.transcripts.messages.map(\.body) == [":)"])
            await harness.chatService.handleEvent(.messageCarbonSent(ForwardedMessage(message: correction, timestamp: nil)), accountID: harness.accountID)
            await harness.chatService.ingestEncryptedMessage(
                EncryptedArrival(
                    stanza: encrypted, content: EncryptedContent(encryptedOutcome(of: encrypted, body: ";)")), sender: contactJID.description,
                    isOutgoing: true, sentTime: Date()
                ),
                in: conversation, accountID: harness.accountID
            )

            let stored = try await harness.transcripts.fetchMessages(for: conversation.id, before: nil, limit: 10)
            #expect(Set(stored.map(\.body)) == [":(", ";)"])

            await harness.accountService.disconnect(accountID: harness.accountID)
        }
    }

    /// A photo decides for itself when its link is fetched, so a message whose own text is only that link must not fetch
    /// it for a preview.
    struct PhotoLinkPreview {
        private static let photo = "https://example.com/photo.png"
        private static let page = "https://example.com/page"
        private static let reply = MessageReply(to: "m1", by: .bare(contactJID), quoting: "Which one?")
        private let fetcher = CountingLinkPreviewFetcher()
        private let permissions = PreviewPermissions()

        @MainActor
        private func makeHarness() async throws -> FilterHarness {
            let previewService = LinkPreviewService(fetcher: fetcher, store: MockPersistenceStore())
            return try await makeFilterHarness(
                modules: [], filters: [LinkDetectionFilter(), LinkPreviewFilter(previewService: previewService), permissions]
            )
        }

        /// Checks that the photo's link was not cleared for a fetch, while that of an ordinary message, sent now, is and
        /// gets fetched. A fetch runs in a task of its own, so its absence alone would prove nothing.
        @MainActor
        private func expectOnlyPageFetched(_ harness: FilterHarness) async {
            #expect(await permissions.recorded == [false])
            var message = XMPPMessage(type: .chat, id: "page")
            message.from = .bare(contactJID)
            message.body = Self.page
            await harness.chatService.handleEvent(.messageReceived(message), accountID: harness.accountID)

            #expect(await permissions.recorded == [false, true])
            #expect(await pollUntil({ await !fetcher.requestedURLs.isEmpty }, timeout: arrivalTimeout))
            #expect(await fetcher.requestedURLs == [Self.page])
            await harness.accountService.disconnect(accountID: harness.accountID)
        }

        @Test(arguments: [photo, " \(photo) ", "\n\(photo)\n"])
        @MainActor
        func `a reply that is only its photo's link fetches no preview of it`(ownText: String) async throws {
            let harness = try await makeHarness()
            var message = XMPPMessage(type: .chat, id: "reply")
            message.from = .bare(contactJID)
            message.body = Self.reply.body(replying: ownText)
            for element in Self.reply.elements {
                message.element.addChild(element)
            }
            var oob = DuckoXMPP.XMLElement(name: "x", namespace: "jabber:x:oob")
            oob.setChildText(named: "url", to: Self.photo)
            message.element.addChild(oob)

            await harness.chatService.handleEvent(.messageReceived(message), accountID: harness.accountID)

            let stored = try #require(await harness.transcripts.messages.first)
            #expect(stored.hidingReplyFallback().bodyIsAttachmentLink)
            await expectOnlyPageFetched(harness)
        }

        @Test(arguments: [photo, " \(photo) ", "\n\(photo)\n"], [false, true])
        @MainActor
        func `a message corrected into its photo's link fetches no preview of it`(ownText: String, isReply: Bool) async throws {
            let harness = try await makeHarness()
            let conversation = try await seedPlaintextChat(harness)
            await harness.transcripts.addMessage(ChatMessage(
                id: UUID(), conversationID: conversation.id, stanzaID: "m2", fromJID: contactJID.description, body: "old",
                timestamp: Date(), isOutgoing: false, isDelivered: false, isEdited: false, type: "chat",
                attachments: [Attachment(id: UUID(), url: Self.photo, mimeType: "image/png", fileName: "photo.png")]
            ))
            let newBody = isReply ? Self.reply.body(replying: ownText) : ownText
            let quoteLength = newBody.unicodeScalars.count - ownText.unicodeScalars.count

            await harness.chatService.handleEvent(
                .messageCorrected(
                    originalID: "m2", newBody: newBody, replyFallbackRange: isReply ? 0 ..< quoteLength : nil,
                    from: .bare(contactJID), messageType: .chat, roomAuthor: nil
                ),
                accountID: harness.accountID
            )

            #expect(await harness.transcripts.amendments.count == 1)
            await expectOnlyPageFetched(harness)
        }
    }
}
