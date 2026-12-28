import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let testAccountID = UUID()
private let testAccountJID = BareJID(localPart: "user", domainPart: "example.com")!
private let testRoomJID = BareJID(localPart: "room", domainPart: "conference.example.com")!

private func makeStore() -> MockPersistenceStore {
    MockPersistenceStore()
}

private func makeTranscripts() -> MockTranscriptStore {
    MockTranscriptStore()
}

@MainActor
private func makeChatService(store: MockPersistenceStore, transcripts: MockTranscriptStore) -> ChatService {
    ChatService(store: store, transcripts: transcripts, filterPipeline: MessageFilterPipeline())
}

private func makeGroupMessage(
    from roomJID: BareJID,
    senderNickname: String,
    body: String,
    id: String? = nil
) -> XMPPMessage {
    let fullJID = FullJID(bareJID: roomJID, resourcePart: senderNickname)!
    var message = XMPPMessage(type: .groupchat, to: .bare(testAccountJID), id: id)
    message.from = .full(fullJID)
    message.body = body
    return message
}

// MARK: - Tests

enum ChatServiceMUCTests {
    struct RoomJoined {
        @Test
        @MainActor
        func `roomJoined creates groupchat conversation`() async throws {
            let store = makeStore()
            let transcripts = makeTranscripts()
            let service = makeChatService(store: store, transcripts: transcripts)

            let occupancy = RoomOccupancy(
                nickname: "me",
                occupants: [RoomOccupant(nickname: "me", affiliation: .member, role: .participant)],
                subject: nil,
                ownOccupantID: "occupant-me"
            )
            await service.handleEvent(.roomJoined(room: testRoomJID, occupancy: occupancy, isNewlyCreated: false), accountID: testAccountID)

            let conversations = try await store.fetchConversations(for: testAccountID)
            #expect(conversations.count == 1)
            #expect(conversations[0].jid == testRoomJID)
            #expect(conversations[0].type == .groupchat)
            #expect(conversations[0].roomNickname == "me")
            #expect(conversations[0].roomOccupantID == "occupant-me")
        }

        /// Another join, sent while the answer to this one is handled, can store the room, unlisted, just before the answer does.
        @Test
        @MainActor
        func `A joined room is listed with its nickname when another join stored it first`() async throws {
            let store = makeStore()
            let service = makeChatService(store: store, transcripts: makeTranscripts())
            let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
            await store.installConversationWriteGate(entered: entered, release: release)
            let occupancy = RoomOccupancy(nickname: "me", occupants: [], subject: nil, ownOccupantID: "occupant-me")

            let joining = Task { @MainActor in
                await service.handleEvent(.roomJoined(room: testRoomJID, occupancy: occupancy, isNewlyCreated: false), accountID: testAccountID)
            }
            await entered.wait()
            _ = try await service.findOrCreateGroupConversation(for: testRoomJID, listing: .createUnlisted, accountID: testAccountID)
            await release.signal()
            await joining.value

            let conversations = try await store.fetchConversations(for: testAccountID)
            #expect(conversations.count == 1)
            #expect(conversations.first?.isListed == true)
            #expect(conversations.first?.roomNickname == "me")
            #expect(conversations.first?.roomOccupantID == "occupant-me")
            #expect(service.openConversations.first?.isListed == true)
        }

        @Test
        @MainActor
        func `A join stores the user's new occupant id under an unchanged nickname`() async throws {
            let store = makeStore()
            let service = makeChatService(store: store, transcripts: makeTranscripts())
            await store.addConversation(Conversation(
                id: UUID(), accountID: testAccountID, jid: testRoomJID, type: .groupchat, isMuted: false,
                unreadCount: 0, roomNickname: "me", roomOccupantID: "occupant-old", createdAt: Date()
            ))

            let occupant = RoomOccupant(nickname: "me", affiliation: .member, role: .participant)
            let occupancy = RoomOccupancy(nickname: "me", occupants: [occupant], subject: nil, ownOccupantID: "occupant-new")
            await service.handleEvent(.roomJoined(room: testRoomJID, occupancy: occupancy, isNewlyCreated: false), accountID: testAccountID)

            let stored = try await store.fetchConversations(for: testAccountID).first { $0.jid == testRoomJID }
            #expect(stored?.roomOccupantID == "occupant-new")
        }
    }

    struct GroupMessagePersistence {
        @Test
        @MainActor
        func `roomMessageReceived persists incoming group message`() async throws {
            let store = makeStore()
            let transcripts = makeTranscripts()
            let service = makeChatService(store: store, transcripts: transcripts)

            // Create the group conversation first
            let occupancy = RoomOccupancy(nickname: "me", occupants: [], subject: nil)
            await service.handleEvent(.roomJoined(room: testRoomJID, occupancy: occupancy, isNewlyCreated: false), accountID: testAccountID)

            // Receive a message from another occupant
            let xmppMessage = makeGroupMessage(from: testRoomJID, senderNickname: "other", body: "Hello room!")
            await service.handleEvent(.roomMessageReceived(xmppMessage), accountID: testAccountID)

            let conversations = try await store.fetchConversations(for: testAccountID)
            let messages = try await transcripts.fetchMessages(for: conversations[0].id, before: nil, limit: 50)
            #expect(messages.count == 1)
            #expect(messages[0].body == "Hello room!")
            #expect(messages[0].type == "groupchat")
            #expect(messages[0].fromJID == "other")
            #expect(messages[0].isOutgoing == false)
        }

        @Test
        @MainActor
        func `The user's own groupchat message is told by the stored nickname without a wired-up client`() async throws {
            let store = makeStore()
            let transcripts = makeTranscripts()
            let service = makeChatService(store: store, transcripts: transcripts)

            // Create the group conversation
            let occupancy = RoomOccupancy(nickname: "me", occupants: [], subject: nil)
            await service.handleEvent(.roomJoined(room: testRoomJID, occupancy: occupancy, isNewlyCreated: false), accountID: testAccountID)

            // Without a client there is no room module to ask, so in a room without occupant ids the stored nickname tells
            // the user's own message from another occupant's.
            for nickname in ["me", "other"] {
                let xmppMessage = makeGroupMessage(from: testRoomJID, senderNickname: nickname, body: "From \(nickname)")
                let author = RoomAuthorIdentity(roomSupportsOccupantIDs: false)
                await service.handleEvent(.roomMessageReceived(xmppMessage, author: author), accountID: testAccountID)
            }

            let conversations = try await store.fetchConversations(for: testAccountID)
            let messages = try await transcripts.fetchMessages(for: conversations[0].id, before: nil, limit: 50)
            #expect(messages.filter(\.isOutgoing).map(\.body) == ["From me"])
            #expect(messages.filter { !$0.isOutgoing }.map(\.body) == ["From other"])
        }

        @Test
        @MainActor
        func `While the room's features are unknown, only the nickname the room confirmed tells the user's own echo`() async throws {
            let store = makeStore()
            let transcripts = makeTranscripts()
            let service = makeChatService(store: store, transcripts: transcripts)
            let occupancy = RoomOccupancy(nickname: "me", occupants: [], subject: nil)
            await service.handleEvent(.roomJoined(room: testRoomJID, occupancy: occupancy, isNewlyCreated: false), accountID: testAccountID)

            // No room module confirms the stored nickname, so another occupant may hold it.
            let xmppMessage = makeGroupMessage(from: testRoomJID, senderNickname: "me", body: "From me")
            await service.handleEvent(.roomMessageReceived(xmppMessage, author: RoomAuthorIdentity(roomSupportsOccupantIDs: nil)), accountID: testAccountID)

            let conversations = try await store.fetchConversations(for: testAccountID)
            let messages = try await transcripts.fetchMessages(for: conversations[0].id, before: nil, limit: 50)
            #expect(messages.map(\.isOutgoing) == [false])
        }
    }

    struct SubjectChanged {
        @Test
        @MainActor
        func `roomSubjectChanged updates conversation`() async throws {
            let store = makeStore()
            let transcripts = makeTranscripts()
            let service = makeChatService(store: store, transcripts: transcripts)

            // Create the group conversation
            let occupancy = RoomOccupancy(nickname: "me", occupants: [], subject: nil)
            await service.handleEvent(.roomJoined(room: testRoomJID, occupancy: occupancy, isNewlyCreated: false), accountID: testAccountID)

            await service.handleEvent(
                .roomSubjectChanged(room: testRoomJID, subject: "New topic", setter: nil),
                accountID: testAccountID
            )

            let conversations = try await store.fetchConversations(for: testAccountID)
            #expect(conversations[0].roomSubject == "New topic")
        }
    }

    struct ConversationReuse {
        @Test
        @MainActor
        func `Multiple events for same room reuse existing conversation`() async throws {
            let store = makeStore()
            let transcripts = makeTranscripts()
            let service = makeChatService(store: store, transcripts: transcripts)

            // Join creates conversation
            let occupancy = RoomOccupancy(nickname: "me", occupants: [], subject: nil)
            await service.handleEvent(.roomJoined(room: testRoomJID, occupancy: occupancy, isNewlyCreated: false), accountID: testAccountID)

            // Receiving a message should reuse the same conversation
            let msg = makeGroupMessage(from: testRoomJID, senderNickname: "other", body: "Hi")
            await service.handleEvent(.roomMessageReceived(msg), accountID: testAccountID)

            let conversations = try await store.fetchConversations(for: testAccountID)
            #expect(conversations.count == 1)

            let messages = try await transcripts.fetchMessages(for: conversations[0].id, before: nil, limit: 50)
            #expect(messages.count == 1)
        }
    }

    /// A message can be stored or arrive while its room's history is deleted, and must leave nothing behind.
    @MainActor
    struct HistoryDeletion {
        private struct DeleteFailure: Error {}

        private let store = makeStore()
        private let transcripts = makeTranscripts()
        private let service: ChatService
        private let room = Conversation(
            id: UUID(), accountID: testAccountID, jid: testRoomJID, type: .groupchat, isMuted: false, unreadCount: 0, roomNickname: "me", createdAt: Date()
        )

        init() async {
            self.service = makeChatService(store: store, transcripts: transcripts)
            await store.addConversation(room)
        }

        /// Deletes the room's history, running `action` once its transcript is deleted and its record is not yet.
        private func deleteHistory(whileRecordRemains action: () async throws -> Void) async throws {
            let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
            await store.installConversationDeleteGate(entered: entered, release: release)
            let deletion = Task { try await service.deleteRoomConversation(jid: testRoomJID, accountID: testAccountID) }
            try #require(try await boundedOutcome { await entered.wait() } != nil)
            do {
                try await action()
            } catch {
                await release.signal()
                throw error
            }
            await release.signal()
            try await deletion.value
        }

        @Test
        func `a message received before the record goes leaves nothing`() async throws {
            try await deleteHistory {
                await service.handleEvent(.roomMessageReceived(makeGroupMessage(from: testRoomJID, senderNickname: "other", body: "Hi")), accountID: testAccountID)
                try #require(await transcripts.messages.map(\.body) == ["Hi"])
            }

            #expect(await transcripts.messages.isEmpty)
            #expect(await store.conversations.isEmpty)
        }

        @Test
        func `a message sent before the record goes leaves nothing`() async throws {
            let message = ChatMessage(
                id: UUID(), conversationID: room.id, stanzaID: "m1", fromJID: testRoomJID.description, body: "Hi", timestamp: Date(),
                isOutgoing: true, isDelivered: false, isEdited: false, type: "groupchat"
            )

            try await deleteHistory {
                try await service.persistMessage(message, in: room, accountID: testAccountID)
                try #require(await transcripts.messages.map(\.body) == ["Hi"])
            }

            #expect(await transcripts.messages.isEmpty)
            #expect(await store.conversations.isEmpty)
        }

        @Test
        func `a message handled after the deletion starts no new record`() async throws {
            try await service.deleteRoomConversation(jid: testRoomJID, accountID: testAccountID)

            await service.handleEvent(.roomMessageReceived(makeGroupMessage(from: testRoomJID, senderNickname: "other", body: "Hi")), accountID: testAccountID)

            #expect(await transcripts.messages.isEmpty)
            #expect(await store.conversations.isEmpty)
        }

        @Test
        func `a failure to delete what was stored before the record went is thrown`() async {
            await #expect(throws: DeleteFailure.self) {
                try await deleteHistory {
                    await transcripts.setDeleteTranscriptsError(DeleteFailure())
                }
            }

            #expect(await store.conversations.isEmpty)
        }
    }

    /// A room that an owner destroyed keeps its history and record. The record carries the mark until the user joins the
    /// room again.
    @MainActor
    struct Destroyed {
        private let store = makeStore()
        private let transcripts = makeTranscripts()
        private let service: ChatService
        private let destruction = RoomDestruction(reason: "Moved", replacement: BareJID(localPart: "new", domainPart: "conference.example.com"))

        init() {
            self.service = makeChatService(store: store, transcripts: transcripts)
        }

        @Test
        func `A destroyed room keeps its history and record, marked with the reason and replacement`() async throws {
            let conversation = await addRoom(destruction: nil)
            try await service.loadConversations(for: testAccountID)
            try await transcripts.appendMessage(ChatMessage(
                id: UUID(), conversationID: conversation.id, fromJID: "other", body: "history", timestamp: Date(),
                isOutgoing: false, isDelivered: true, isEdited: false, type: "groupchat"
            ))

            await destroy(destruction)

            let stored = try #require(await storedRoom())
            #expect(stored.id == conversation.id)
            #expect(stored.roomDestruction == destruction)
            #expect(!stored.rejoinsOnConnect)
            #expect(service.openConversations.first { $0.id == conversation.id }?.roomDestruction == destruction)
            let messages = try await transcripts.fetchMessages(for: conversation.id, before: nil, limit: 50)
            #expect(messages.map(\.body) == ["history"])
        }

        @Test(arguments: [false, true])
        func `A later join clears the mark unless it is a visit`(isVisit: Bool) async throws {
            await addRoom(destruction: destruction)
            try await service.loadConversations(for: testAccountID)
            service.roomJoinsAreVisits = isVisit

            await join()

            let expected = isVisit ? destruction : nil
            #expect(try #require(await storedRoom()).roomDestruction == expected)
            #expect(try #require(service.openConversations.first).roomDestruction == expected)
        }

        @Test
        func `A join handled while a destroy looks up the room leaves it unmarked`() async throws {
            await addRoom(destruction: nil)

            try await holdingLookup(of: { await destroy(destruction) }, during: { await join() })

            #expect(try #require(await storedRoom()).roomDestruction == nil)
        }

        @Test
        func `A destroy handled while a join looks up the room leaves it marked`() async throws {
            await addRoom(destruction: RoomDestruction(reason: "Earlier", replacement: nil))

            try await holdingLookup(of: { await join() }, during: { await destroy(destruction) })

            #expect(await storedRoom()?.roomDestruction == destruction)
        }

        /// Runs `held` up to its lookup of the stored room, then all of `other`, then the rest of `held`.
        private func holdingLookup(of held: @escaping @MainActor () async -> Void, during other: @MainActor () async -> Void) async throws {
            let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
            await store.installFetchConversationGate(entered: entered, release: release)
            let handling = Task { await held() }
            try #require(try await boundedOutcome { await entered.wait() } != nil, "The stored room was not looked up")
            await other()
            await release.signal()
            await handling.value
        }

        @discardableResult
        private func addRoom(destruction: RoomDestruction?) async -> Conversation {
            let conversation = Conversation(
                id: UUID(), accountID: testAccountID, jid: testRoomJID, type: .groupchat, isMuted: false, unreadCount: 0,
                roomNickname: "me", rejoinsOnConnect: destruction == nil, roomDestruction: destruction, createdAt: Date()
            )
            await store.addConversation(conversation)
            return conversation
        }

        private func storedRoom() async -> Conversation? {
            await store.conversations.first { $0.jid == testRoomJID }
        }

        private func join() async {
            let occupancy = RoomOccupancy(nickname: "me", occupants: [], subject: nil)
            await service.handleEvent(.roomJoined(room: testRoomJID, occupancy: occupancy, isNewlyCreated: false), accountID: testAccountID)
        }

        private func destroy(_ destruction: RoomDestruction) async {
            await service.handleEvent(
                .roomDestroyed(room: testRoomJID, reason: destruction.reason, alternateVenue: destruction.replacement), accountID: testAccountID
            )
        }
    }

    /// Locks `clearRoomState`'s contract that all three per-room snapshots
    /// (`roomParticipants`, `roomFlags`, `newlyCreatedRoomJIDs`) drop together
    /// for one JID. Direct call covers the contract; `roomDestroyed` covers
    /// the wiring through `RoomService.noteRoomDestroyed`. `leaveRoom`'s wiring is
    /// exercised transitively by `IntegrationTests` (it calls into
    /// `MUCModule.leaveRoom` which is not stubbed in unit tests).
    struct ClearRoomStateTests {
        @Test
        @MainActor
        func `clearRoomState drops all three room maps`() async {
            let store = makeStore()
            let transcripts = makeTranscripts()
            let service = makeChatService(store: store, transcripts: transcripts)
            let key = testRoomJID.description

            let occupancy = RoomOccupancy(
                nickname: "me",
                occupants: [RoomOccupant(nickname: "me", affiliation: .owner, role: .moderator)],
                subject: nil,
                flags: [.nonAnonymous, .logged]
            )
            await service.handleEvent(
                .roomJoined(room: testRoomJID, occupancy: occupancy, isNewlyCreated: true),
                accountID: testAccountID
            )

            #expect(!service.participants(forRoomJIDString: key, accountID: testAccountID).isEmpty)
            #expect(!service.roomFlags(forRoomJIDString: key, accountID: testAccountID).isEmpty)
            #expect(service.isRoomNewlyCreated(jidString: key, accountID: testAccountID))

            service.roomService.clearRoomState(for: testRoomJID, accountID: testAccountID)

            #expect(service.participants(forRoomJIDString: key, accountID: testAccountID).isEmpty)
            #expect(service.roomFlags(forRoomJIDString: key, accountID: testAccountID).isEmpty)
            #expect(!service.isRoomNewlyCreated(jidString: key, accountID: testAccountID))
        }

        @Test
        @MainActor
        func `roomDestroyed clears all three room maps`() async {
            let store = makeStore()
            let transcripts = makeTranscripts()
            let service = makeChatService(store: store, transcripts: transcripts)
            let key = testRoomJID.description

            let occupancy = RoomOccupancy(
                nickname: "me",
                occupants: [RoomOccupant(nickname: "me", affiliation: .owner, role: .moderator)],
                subject: nil,
                flags: [.nonAnonymous]
            )
            await service.handleEvent(
                .roomJoined(room: testRoomJID, occupancy: occupancy, isNewlyCreated: true),
                accountID: testAccountID
            )

            await service.handleEvent(
                .roomDestroyed(room: testRoomJID, reason: nil, alternateVenue: nil),
                accountID: testAccountID
            )

            #expect(service.participants(forRoomJIDString: key, accountID: testAccountID).isEmpty)
            #expect(service.roomFlags(forRoomJIDString: key, accountID: testAccountID).isEmpty)
            #expect(!service.isRoomNewlyCreated(jidString: key, accountID: testAccountID))
        }

        /// Only the room's word that a nickname change is the user's updates the stored nickname. Another occupant can
        /// hold the stored nickname while a join under another one is pending, so an old nickname matching the stored
        /// one ("earlier") proves nothing. The update reaches the store even though the room is not among the listed
        /// conversations.
        @Test(arguments: [(true, "me"), (false, "me"), (false, "earlier")])
        @MainActor
        func `Only the user's own nickname change updates the stored nickname`(isSelf: Bool, oldNickname: String) async throws {
            let store = makeStore()
            let service = makeChatService(store: store, transcripts: makeTranscripts())
            await store.addConversation(Conversation(
                id: UUID(), accountID: testAccountID, jid: testRoomJID, type: .groupchat, isMuted: false,
                unreadCount: 0, roomNickname: "earlier", createdAt: Date()
            ))

            await service.handleEvent(
                .roomOccupantNickChanged(
                    room: testRoomJID, oldNickname: oldNickname,
                    occupant: RoomOccupant(nickname: "carol", affiliation: .member, role: .participant), isSelf: isSelf
                ),
                accountID: testAccountID
            )
            for task in service.takePendingTasks() {
                await task.value
            }

            let stored = try await store.fetchConversations(for: testAccountID).first { $0.jid == testRoomJID }
            #expect(stored?.roomNickname == (isSelf ? "carol" : "earlier"))
        }

        /// An open room window reads the cached room, so the nickname a room confirms on a join reaches it too.
        @Test
        @MainActor
        func `The nickname a room confirms on a join reaches the open room`() async throws {
            let store = makeStore()
            let service = makeChatService(store: store, transcripts: makeTranscripts())
            await store.addConversation(Conversation(
                id: UUID(), accountID: testAccountID, jid: testRoomJID, type: .groupchat, isMuted: false,
                unreadCount: 0, roomNickname: "me", createdAt: Date()
            ))
            try await service.loadConversations(for: testAccountID)
            try #require(service.openConversations.first { $0.jid == testRoomJID }?.roomNickname == "me")

            let occupant = RoomOccupant(nickname: "me2", affiliation: .member, role: .participant)
            let occupancy = RoomOccupancy(nickname: "me2", occupants: [occupant], subject: nil)
            await service.handleEvent(.roomJoined(room: testRoomJID, occupancy: occupancy, isNewlyCreated: false), accountID: testAccountID)

            #expect(service.openConversations.first { $0.jid == testRoomJID }?.roomNickname == "me2")
        }

        /// Deletion while the captured nickname write is suspended must not re-insert the room.
        @Test
        @MainActor
        func `self-nick update does not resurrect a concurrently deleted room`() async throws {
            let store = makeStore()
            let transcripts = makeTranscripts()
            let service = makeChatService(store: store, transcripts: transcripts)

            let occupancy = RoomOccupancy(
                nickname: "me",
                occupants: [RoomOccupant(nickname: "me", affiliation: .owner, role: .moderator)],
                subject: nil
            )
            await service.handleEvent(
                .roomJoined(room: testRoomJID, occupancy: occupancy, isNewlyCreated: true),
                accountID: testAccountID
            )
            try await service.loadConversations(for: testAccountID)
            let conversation = try #require(
                try await store.fetchConversations(for: testAccountID).first { $0.jid == testRoomJID }
            )

            let entered = AsyncSemaphore()
            let release = AsyncSemaphore()
            await store.installConversationWriteGate(entered: entered, release: release)
            defer { Task { await release.signal() } }

            await service.handleEvent(
                .roomOccupantNickChanged(
                    room: testRoomJID,
                    oldNickname: "me",
                    occupant: RoomOccupant(nickname: "me2", affiliation: .owner, role: .moderator),
                    isSelf: true
                ),
                accountID: testAccountID
            )
            let suspended = try await boundedOutcome { await entered.wait() }
            try #require(suspended != nil)
            try await store.deleteConversation(conversation.id)
            await release.signal()

            let pending = service.takePendingTasks()
            #expect(!pending.isEmpty)
            for task in pending {
                await task.value
            }

            // The guard saw the missing store row and returned false: the deleted
            // conversation was not re-inserted. (The in-memory cache deliberately
            // still holds the room here — this isolates the store-write guard; the
            // full `deleteRoomConversation` path is what clears the cache.)
            let afterStore = try await store.fetchConversations(for: testAccountID)
            #expect(afterStore.isEmpty)
        }

        /// A message whose room was deleted while it was on its way must not re-insert the room, and what was
        /// written for it goes too. A chat with a contact does start again with such a message.
        @Test(arguments: [Conversation.ConversationType.groupchat, .chat])
        @MainActor
        func `a message for a conversation deleted meanwhile brings back a chat but not a room`(
            type: Conversation.ConversationType
        ) async throws {
            let store = makeStore()
            let transcripts = makeTranscripts()
            let service = makeChatService(store: store, transcripts: transcripts)
            // The copy the message's handler holds, of a row that is gone from the store by now.
            let conversation = Conversation(
                id: UUID(), accountID: testAccountID, jid: testRoomJID, type: type,
                isMuted: false, unreadCount: 0, createdAt: Date()
            )
            var notified = false
            service.onIncomingMessage = { _, _ in notified = true }

            let stanza = makeEncryptedStanza(from: .bare(testRoomJID), id: "late-1")
            await service.ingestEncryptedMessage(
                EncryptedArrival(stanza: stanza, content: EncryptedContent(encryptedOutcome(of: stanza, body: "late")), sender: "nick", isOutgoing: false, sentTime: Date()),
                in: conversation, accountID: testAccountID
            )

            let isStored = try await store.fetchConversations(for: testAccountID).contains { $0.id == conversation.id }
            let isTranscriptDeleted = await transcripts.deletedTranscriptConversationIDs.contains(conversation.id)
            #expect(isStored == (type == .chat))
            #expect(isTranscriptDeleted == (type == .groupchat))
            #expect(notified == (type == .chat))
        }

        @Test
        @MainActor
        func `disconnect clears all three room maps`() async {
            let store = makeStore()
            let transcripts = makeTranscripts()
            let service = makeChatService(store: store, transcripts: transcripts)
            let key = testRoomJID.description

            let occupancy = RoomOccupancy(
                nickname: "me",
                occupants: [RoomOccupant(nickname: "me", affiliation: .owner, role: .moderator)],
                subject: nil,
                flags: [.logged]
            )
            await service.handleEvent(
                .roomJoined(room: testRoomJID, occupancy: occupancy, isNewlyCreated: true),
                accountID: testAccountID
            )

            await service.handleEvent(.disconnected(.requested), accountID: testAccountID)

            #expect(service.participants(forRoomJIDString: key, accountID: testAccountID).isEmpty)
            #expect(service.roomFlags(forRoomJIDString: key, accountID: testAccountID).isEmpty)
            #expect(!service.isRoomNewlyCreated(jidString: key, accountID: testAccountID))
        }

        /// Locks the per-account scope of the disconnect-time clear: when
        /// account A disconnects, only A's rooms drop from the in-memory
        /// maps; account B's rooms stay intact so the still-connected
        /// session keeps working. A regression that reintroduced the
        /// global `removeAll()` would silently erase B's state.
        @Test
        @MainActor
        func `disconnect clears only the disconnecting account's rooms`() async throws {
            let store = makeStore()
            let transcripts = makeTranscripts()
            let service = makeChatService(store: store, transcripts: transcripts)
            let accountA = UUID()
            let accountB = UUID()
            let roomA = try #require(BareJID.parse("alpha@conference.example.com"))
            let roomB = try #require(BareJID.parse("beta@conference.example.com"))

            let occupancy = RoomOccupancy(
                nickname: "me",
                occupants: [RoomOccupant(nickname: "me", affiliation: .owner, role: .moderator)],
                subject: nil,
                flags: [.logged]
            )
            await service.handleEvent(
                .roomJoined(room: roomA, occupancy: occupancy, isNewlyCreated: true),
                accountID: accountA
            )
            await service.handleEvent(
                .roomJoined(room: roomB, occupancy: occupancy, isNewlyCreated: true),
                accountID: accountB
            )

            // Disconnect only account A.
            await service.handleEvent(.disconnected(.requested), accountID: accountA)

            // A's room state is gone.
            #expect(service.participants(forRoomJIDString: roomA.description, accountID: accountA).isEmpty)
            #expect(service.roomFlags(forRoomJIDString: roomA.description, accountID: accountA).isEmpty)
            #expect(!service.isRoomNewlyCreated(jidString: roomA.description, accountID: accountA))

            // B's room state is preserved.
            #expect(!service.participants(forRoomJIDString: roomB.description, accountID: accountB).isEmpty)
            #expect(!service.roomFlags(forRoomJIDString: roomB.description, accountID: accountB).isEmpty)
            #expect(service.isRoomNewlyCreated(jidString: roomB.description, accountID: accountB))
        }

        /// Pending room invites are one-shot messages the server never re-delivers, so they must outlive a
        /// transient blip (`connectionLost`/`streamError`/`redirect`) but drop on a user-initiated teardown.
        /// `purgeAccount` is the real disconnect/delete path; the `.disconnected(.requested)` branch is the
        /// defensive symmetry with `PresenceService`. Both clears are scoped to the one account, never global.
        @Test
        @MainActor
        func `invites survive a blip but clear on user-initiated teardown`() async throws {
            let store = makeStore()
            let transcripts = makeTranscripts()
            let service = makeChatService(store: store, transcripts: transcripts)
            let accountA = UUID()
            let accountB = UUID()
            let room = try #require(BareJID.parse("room@conference.example.com"))
            let inviter = try #require(BareJID.parse("inviter@example.com"))
            let invite = RoomInvite(room: room, from: .bare(inviter))

            await service.handleEvent(.roomInviteReceived(invite), accountID: accountA)
            await service.handleEvent(.roomInviteReceived(invite), accountID: accountB)
            #expect(service.pendingInvites.contains { $0.accountID == accountA })
            #expect(service.pendingInvites.contains { $0.accountID == accountB })

            // Seed live room state on A so the blip below proves the divergence: a blip clears the blip-safe
            // live state (rooms/locks/typing) while preserving invites — not the other way around.
            let occupancy = RoomOccupancy(
                nickname: "me",
                occupants: [RoomOccupant(nickname: "me", affiliation: .owner, role: .moderator)],
                subject: nil,
                flags: [.logged]
            )
            await service.handleEvent(.roomJoined(room: room, occupancy: occupancy, isNewlyCreated: true), accountID: accountA)
            #expect(!service.roomFlags(forRoomJIDString: room.description, accountID: accountA).isEmpty)

            // A blip preserves invites but still clears live room state: dropped connection, stream error, and
            // redirect all leave invites intact.
            await service.handleEvent(.disconnected(.connectionLost("network down")), accountID: accountA)
            #expect(service.pendingInvites.contains { $0.accountID == accountA })
            #expect(service.roomFlags(forRoomJIDString: room.description, accountID: accountA).isEmpty)
            await service.handleEvent(.disconnected(.streamError(nil, text: nil)), accountID: accountA)
            #expect(service.pendingInvites.contains { $0.accountID == accountA })
            await service.handleEvent(.disconnected(.redirect(host: "example.com", port: 5222)), accountID: accountA)
            #expect(service.pendingInvites.contains { $0.accountID == accountA })

            // User-initiated teardown drops only A's invites; B's still-connected invite stays (no global clear).
            service.purgeAccount(accountA)
            #expect(!service.pendingInvites.contains { $0.accountID == accountA })
            #expect(service.pendingInvites.contains { $0.accountID == accountB })

            // Defensive symmetry: the `.requested` branch clears invites if the event ever reaches the handler.
            await service.handleEvent(.roomInviteReceived(invite), accountID: accountA)
            #expect(service.pendingInvites.contains { $0.accountID == accountA })
            await service.handleEvent(.disconnected(.requested), accountID: accountA)
            #expect(!service.pendingInvites.contains { $0.accountID == accountA })
            #expect(service.pendingInvites.contains { $0.accountID == accountB })
        }
    }
}

@MainActor
extension ChatServiceMUCTests {
    @Test(arguments: [false, true], [false, true])
    static func `room and private room stanza metadata survives transcript reopening`(privateRoom: Bool, hasReply: Bool) async throws {
        try await verifyPersistedInboundMetadata(origin: privateRoom ? .privateRoom : .room, hasReply: hasReply)
    }
}
