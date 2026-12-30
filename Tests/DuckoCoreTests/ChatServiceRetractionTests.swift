import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let testAccountID = UUID()
private let contactJID = BareJID(localPart: "contact", domainPart: "example.com")!
private let roomJID = BareJID(localPart: "room", domainPart: "conference.example.com")!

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

// MARK: - Tests

enum ChatServiceRetractionTests {
    struct IncomingRetraction {
        @Test
        @MainActor
        func `message retraction marks retracted and clears body`() async throws {
            let store = makeStore()
            let transcripts = makeTranscripts()
            let service = makeChatService(store: store, transcripts: transcripts)

            let conversationID = UUID()
            await store.addConversation(Conversation(
                id: conversationID, accountID: testAccountID, jid: contactJID,
                type: .chat, isMuted: false, unreadCount: 0, createdAt: Date()
            ))
            let message = ChatMessage(
                id: UUID(), conversationID: conversationID, stanzaID: "msg-to-retract",
                fromJID: contactJID.description, body: "Secret message",
                timestamp: Date(), isOutgoing: false,
                isDelivered: false, isEdited: false, type: "chat"
            )
            await transcripts.addMessage(message)

            let from = try #require(JID.parse("contact@example.com/res"))
            await service.handleEvent(
                .retraction(originalID: "msg-to-retract", from: from, messageType: .chat),
                accountID: testAccountID
            )

            let messages = try await transcripts.fetchMessages(for: conversationID, before: nil, limit: 50)
            #expect(messages[0].isRetracted == true)
            #expect(messages[0].retractedAt != nil)
            let bodyIsEmpty = messages[0].body.isEmpty
            #expect(bodyIsEmpty)
        }
    }

    struct OutgoingModeration {
        @MainActor
        private struct Connected {
            let store = MockPersistenceStore()
            let transcripts = MockTranscriptStore()
            let transport = MockTransport()
            let accountService: AccountService
            let chatService: ChatService
            let accountID: UUID

            init() async throws {
                self.accountService = makeAccountService(store: store, clientFactory: MockXMPPClientFactory(transport: transport, modules: [MUCModule()]))
                self.chatService = makeChatService(store: store, transcripts: transcripts)
                chatService.setAccountService(accountService)
                let connectTask = Task { @MainActor [accountService] in
                    try await accountService.createAndConnect(jidString: testJIDString, password: "secret", host: "example.com", port: 5222)
                }
                await simulateNoTLSConnect(transport)
                self.accountID = try await connectedAccountID(from: connectTask, on: accountService)
            }
        }

        @Test
        @MainActor
        func `moderateMessage removes the message in the room and stores it as retracted`() async throws {
            let connected = try await Connected()
            let room = ConversationKind.room.conversation(accountID: connected.accountID)
            await connected.store.addConversation(room)
            await connected.transcripts.addMessage(ConversationKind.room.message(in: room, stanzaID: "m1", serverID: "srv-1", body: "Spam", isOutgoing: false))

            let moderateTask = Task { @MainActor in
                try await connected.chatService.moderateMessage(serverID: "srv-1", in: room, reason: nil, accountID: connected.accountID)
            }
            let raw = try #require(await connected.transport.waitForSent { $0.contains(XMPPNamespaces.messageModerate) })
            #expect(raw.contains("to=\"\(roomJID)\""))
            let iqID = try #require(extractIQID(from: raw))
            await connected.transport.simulateReceive("<iq type=\"result\" id=\"\(iqID)\" from=\"\(roomJID)\"/>")
            try await moderateTask.value

            let messages = try await connected.transcripts.fetchMessages(for: room.id, before: nil, limit: 50)
            #expect(messages.map(\.isRetracted) == [true])
            await connected.accountService.disconnect(accountID: connected.accountID)
        }

        @Test(arguments: [ConversationKind.contact, .privateChat])
        @MainActor
        func `moderateMessage removes nothing outside a room`(kind: ConversationKind) async throws {
            let connected = try await Connected()
            let conversation = kind.conversation(accountID: connected.accountID)
            await connected.store.addConversation(conversation)
            let sentBefore = await connected.transport.sentBytes.count

            let error = await #expect(throws: ChatService.ChatServiceError.self) {
                try await connected.chatService.moderateMessage(serverID: "srv-1", in: conversation, reason: nil, accountID: connected.accountID)
            }
            let isNotRoom = if case .notRoom? = error { true } else { false }
            #expect(isNotRoom)

            #expect(await connected.transport.sentBytes.count == sentBefore)
            #expect(await connected.transcripts.amendments.isEmpty)
            await connected.accountService.disconnect(accountID: connected.accountID)
        }
    }

    struct IncomingModeration {
        @Test
        @MainActor
        func `message moderation marks retracted by server ID`() async throws {
            let store = makeStore()
            let transcripts = makeTranscripts()
            let service = makeChatService(store: store, transcripts: transcripts)

            let conversationID = UUID()
            await store.addConversation(Conversation(
                id: conversationID, accountID: testAccountID, jid: roomJID,
                type: .groupchat, isMuted: false, unreadCount: 0, createdAt: Date()
            ))
            let message = ChatMessage(
                id: UUID(), conversationID: conversationID, stanzaID: "local-id",
                serverID: "server-stanza-id",
                fromJID: "alice", body: "Bad message",
                timestamp: Date(), isOutgoing: false,
                isDelivered: false, isEdited: false, type: "groupchat"
            )
            await transcripts.addMessage(message)

            await service.handleEvent(
                .moderation(
                    originalID: "server-stanza-id",
                    moderator: "admin",
                    room: roomJID,
                    reason: "Spam"
                ),
                accountID: testAccountID
            )

            let messages = try await transcripts.fetchMessages(for: conversationID, before: nil, limit: 50)
            #expect(messages[0].isRetracted == true)
            #expect(messages[0].retractedAt != nil)
            let bodyIsEmpty = messages[0].body.isEmpty
            #expect(bodyIsEmpty)
        }

        /// A private chat with an occupant shares the room's address, and is looked up before the room by address.
        @Test
        @MainActor
        func `a moderation is applied in the room, not in a private chat with one of its occupants`() async throws {
            let store = makeStore()
            let transcripts = makeTranscripts()
            let service = makeChatService(store: store, transcripts: transcripts)
            let room = ConversationKind.room.conversation(accountID: testAccountID)
            let privateChat = ConversationKind.privateChat.conversation(accountID: testAccountID)
            await store.addConversation(room)
            await store.addConversation(privateChat)
            await transcripts.addMessage(ConversationKind.room.message(in: room, stanzaID: "m1", serverID: "srv-1", body: "Spam", isOutgoing: false))

            await service.handleEvent(.moderation(originalID: "srv-1", moderator: "admin", room: roomJID, reason: nil), accountID: testAccountID)

            let messages = try await transcripts.fetchMessages(for: room.id, before: nil, limit: 50)
            #expect(messages.map(\.isRetracted) == [true])
            #expect(await transcripts.amendments.allSatisfy { $0.conversationID == room.id })
        }
    }

    /// The time a trusted delay names is when it was retracted.
    @Test(arguments: ConversationKind.allCases, [false, true])
    @MainActor
    static func `a replayed or held retraction or moderation shows the stamped time`(kind: ConversationKind, isModeration: Bool) async throws {
        guard kind == .room || !isModeration else { return }
        let account = try Account(id: testAccountID, jid: #require(BareJID.parse(testJIDString)), isEnabled: true, connectOnLaunch: false, createdAt: Date())
        let store = makeStore()
        await store.addAccount(account)
        let transcripts = makeTranscripts()
        let accountService = makeAccountService(store: store)
        try await accountService.loadAccounts()
        let service = makeChatService(store: store, transcripts: transcripts)
        service.setAccountService(accountService)
        let conversation = kind.conversation(accountID: testAccountID)
        await store.addConversation(conversation)
        await store.addConversation(ConversationKind.room.conversation(accountID: testAccountID))
        let author = RoomAuthorIdentity(roomSupportsOccupantIDs: true, occupantID: "occupant-bob")
        var message = kind.message(in: conversation, stanzaID: "m1", serverID: "m1", body: "Spam", isOutgoing: false)
        message.roomSender = kind == .contact ? nil : RoomSenderIdentity(author)
        await transcripts.addMessage(message)
        if kind == .room { await service.confirmJoin(of: roomJID, accountID: testAccountID) }
        let stamper = kind == .room ? roomJID.description : "example.com"
        let delay = DuckoXMPP.XMLElement(name: "delay", namespace: XMPPNamespaces.delay, attributes: ["from": stamper, "stamp": "2026-03-01T10:00:00Z"])

        let event: XMPPEvent = if isModeration {
            .moderation(originalID: "m1", moderator: "admin", room: roomJID, besides: [delay])
        } else {
            try .retraction(
                originalID: "m1", from: #require(JID.parse(kind == .contact ? "\(contactJID)/phone" : "\(roomJID)/bob")),
                messageType: kind == .room ? .groupchat : .chat, roomAuthor: kind == .contact ? nil : author, besides: [delay]
            )
        }
        await service.handleEvent(event, accountID: testAccountID)

        let stored = try await transcripts.findMessage(id: message.id, conversationID: conversation.id)
        #expect(stored?.retractedAt == Date(timeIntervalSince1970: 1_772_359_200))
    }

    /// A chat of three messages from someone else.
    @MainActor
    struct UnreadCount {
        private let store = makeStore()
        private let transcripts = makeTranscripts()
        private let service: ChatService

        init() {
            self.service = makeChatService(store: store, transcripts: transcripts)
        }

        /// The last `unread` messages count, and the ones before them are read when there is a read position, else history
        /// that never counted.
        private func seed(_ kind: ConversationKind, unread: Int, hasReadPosition: Bool = true) async throws -> [ChatMessage] {
            var conversation = kind.conversation(accountID: testAccountID)
            conversation.unreadCount = unread
            let messages = (1 ... 3).map { index in
                var message = kind.message(in: conversation, stanzaID: "m\(index)", serverID: "srv-\(index)", body: "Spam", isOutgoing: false)
                message.timestamp = Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 60)
                return message
            }
            if hasReadPosition, let read = messages.dropLast(unread).last {
                conversation.readPosition = ReadPosition(messageID: read.id, timestamp: read.timestamp)
            }
            for message in messages {
                await transcripts.addMessage(message)
            }
            await store.addConversation(conversation)
            try await service.loadConversations(for: testAccountID)
            return messages
        }

        /// Has the message `index`, counted from 1, taken back by the contact, or in a room by a moderator.
        private func retract(_ index: Int, in kind: ConversationKind) async throws {
            let event: XMPPEvent = if kind == .room {
                .moderation(originalID: "srv-\(index)", moderator: "admin", room: roomJID, reason: nil)
            } else {
                try .retraction(originalID: "m\(index)", from: #require(JID.parse("\(contactJID)/phone")), messageType: .chat)
            }
            await service.handleEvent(event, accountID: testAccountID)
        }

        private var count: Int? {
            service.openConversations.first?.unreadCount
        }

        @Test(arguments: [ConversationKind.contact, .room])
        func `an unread message that is retracted no longer counts, however often the retraction comes`(kind: ConversationKind) async throws {
            let messages = try await seed(kind, unread: 2)
            var settled: [SettledMessages] = []
            service.onMessagesSettled = { settled.append($0) }

            try await retract(2, in: kind)
            try await retract(2, in: kind)

            #expect(count == 1)
            #expect(await service.unreadStart(in: messages[0].conversationID)?.messageID == messages[2].id)
            #expect(settled == [.retracted(messageID: messages[1].id)])
            #expect(await transcripts.amendments.count == 1)
        }

        @Test(arguments: [true, false])
        func `a retracted message that never counted, or was read, leaves the count`(hasReadPosition: Bool) async throws {
            let messages = try await seed(.contact, unread: 1, hasReadPosition: hasReadPosition)

            try await retract(1, in: .contact)
            #expect(count == 1)
            #expect(await service.unreadStart(in: messages[0].conversationID)?.messageID == messages[2].id)

            try await retract(3, in: .contact)
            #expect(count == 0)
        }
    }

    struct OutgoingGuard {
        @Test(arguments: ConversationKind.allCases)
        @MainActor
        func `retractMessage rejects message that is not outgoing`(kind: ConversationKind) async {
            let store = makeStore()
            let service = makeChatService(store: store, transcripts: makeTranscripts())
            let conversation = kind.conversation(accountID: testAccountID)
            await store.addConversation(conversation)
            let incoming = kind.message(in: conversation, stanzaID: "msg-from-peer", serverID: "srv-1", body: "from peer", isOutgoing: false)

            await expectNotOutgoingMessage {
                try await service.retractMessage(incoming, in: conversation, accountID: testAccountID)
            }
        }

        @Test(arguments: ConversationKind.allCases)
        @MainActor
        func `retractMessage rejects outgoing message without stanzaID`(kind: ConversationKind) async {
            let store = makeStore()
            let service = makeChatService(store: store, transcripts: makeTranscripts())
            let conversation = kind.conversation(accountID: testAccountID)
            await store.addConversation(conversation)
            let outgoingNoStanza = kind.message(in: conversation, stanzaID: nil, serverID: "srv-1", body: "never sent", isOutgoing: true)

            await expectNotOutgoingMessage {
                try await service.retractMessage(outgoingNoStanza, in: conversation, accountID: testAccountID)
            }
        }

        /// Otherwise the retraction would go to this conversation's peer while its amendment is written in another one.
        @Test(arguments: ConversationKind.allCases)
        @MainActor
        func `retractMessage rejects message from a different conversation`(kind: ConversationKind) async {
            let store = makeStore()
            let service = makeChatService(store: store, transcripts: makeTranscripts())
            let conversation = kind.conversation(accountID: testAccountID)
            await store.addConversation(conversation)
            let foreignOutgoing = kind.message(
                in: kind.conversation(accountID: testAccountID), stanzaID: "ducko-99", serverID: "srv-1", body: "wrong conversation", isOutgoing: true
            )

            let error = await #expect(throws: ChatService.ChatServiceError.self) {
                try await service.retractMessage(foreignOutgoing, in: conversation, accountID: testAccountID)
            }
            let isNotInConversation = if case .messageNotInConversation? = error { true } else { false }
            #expect(isNotInConversation)
        }
    }
}
