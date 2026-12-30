import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let testAccountID = UUID()
private let roomJID = BareJID(localPart: "room", domainPart: "conference.example.com")!
private let bookmarkedRoomJID = BareJID(localPart: "bookmarked", domainPart: "conference.example.com")!
private let leftRoomJID = BareJID(localPart: "left", domainPart: "conference.example.com")!

@MainActor
private func makeChatService(store: MockPersistenceStore) -> ChatService {
    ChatService(store: store, transcripts: MockTranscriptStore(), filterPipeline: MessageFilterPipeline())
}

private func storedRoom(_ room: BareJID, in store: MockPersistenceStore, accountID: UUID) async throws -> Conversation? {
    try await store.fetchConversation(jid: room.description, type: .groupchat, accountID: accountID, importSourceJID: nil)
}

private func isJoinPresence(_ stanza: String) -> Bool {
    stanza.contains("<presence") && stanza.contains("/alice")
}

private func makeRoom(_ jid: BareJID, accountID: UUID, rejoinsOnConnect: Bool) -> Conversation {
    Conversation(
        id: UUID(), accountID: accountID, jid: jid, type: .groupchat,
        isMuted: false, unreadCount: 0,
        roomNickname: "alice", rejoinsOnConnect: rejoinsOnConnect, createdAt: Date()
    )
}

/// A connected account whose client can join rooms, with the bookmarks service wired to the chat service.
@MainActor
private struct RejoinHarness {
    let store: MockPersistenceStore
    let transport: MockTransport
    let accountService: AccountService
    let chatService: ChatService
    let bookmarksService: BookmarksService
    let accountID: UUID

    func rejoinsOnConnect(_ room: BareJID) async throws -> Bool? {
        try await storedRoom(room, in: store, accountID: accountID)?.rejoinsOnConnect
    }

    func joinPresences() async -> [String] {
        await transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }.filter(isJoinPresence)
    }
}

@MainActor
private func makeRejoinHarness() async throws -> RejoinHarness {
    let store = MockPersistenceStore()
    let transport = MockTransport()
    for room in [roomJID, bookmarkedRoomJID, leftRoomJID] {
        await transport.answerDiscoInfo(of: room.description)
    }
    let factory = MockXMPPClientFactory(transport: transport, modules: [MUCModule(), PEPModule()])
    let accountService = makeAccountService(store: store, clientFactory: factory)
    let chatService = makeChatService(store: store)
    chatService.setAccountService(accountService)
    let bookmarksService = BookmarksService()
    bookmarksService.setAccountService(accountService)
    bookmarksService.setChatService(chatService)

    let connectTask = Task { @MainActor in
        try await accountService.createAndConnect(
            jidString: testJIDString, password: "secret", host: "example.com", port: 5222
        )
    }
    await simulateNoTLSConnect(transport)
    let accountID = try await connectedAccountID(from: connectTask, on: accountService)

    return RejoinHarness(
        store: store, transport: transport, accountService: accountService,
        chatService: chatService, bookmarksService: bookmarksService, accountID: accountID
    )
}

/// Joins `roomJID` as `nickname` and has the room confirm it with `occupantID`, to the module and to the chat service.
@MainActor
private func joinConfirmed(_ harness: RejoinHarness, as nickname: String = "alice", occupantID: String? = nil) async throws {
    let chatService = harness.chatService
    let accountID = harness.accountID
    let join = Task { @MainActor in
        try await chatService.joinRoomAwaitingEcho(jid: roomJID, nickname: nickname, accountID: accountID)
    }
    _ = await harness.transport.waitForSent { $0.contains("<presence") && $0.contains("/\(nickname)") }
    try await confirmJoin(harness, as: nickname, occupantID: occupantID)
    try await join.value
}

/// Has the room confirm the join of `roomJID` that went out under `nickname`.
@MainActor
private func confirmJoin(_ harness: RejoinHarness, as nickname: String = "alice", occupantID: String? = nil) async throws {
    let chatService = harness.chatService
    let accountID = harness.accountID
    try await eventually { try await storedRoom(roomJID, in: harness.store, accountID: accountID) != nil }
    await harness.transport.simulateReceive(
        "<presence from='\(roomJID)/\(nickname)'><x xmlns='http://jabber.org/protocol/muc#user'>"
            + "<item affiliation='member' role='participant'/><status code='110'/></x></presence>"
    )
    let muc = try #require(await harness.accountService.client(for: accountID)?.module(ofType: MUCModule.self))
    try await eventually { muc.confirmedNickname(in: roomJID) == nickname }
    let occupancy = RoomOccupancy(
        nickname: nickname, occupants: [RoomOccupant(nickname: nickname, affiliation: .member, role: .participant)], subject: nil, ownOccupantID: occupantID
    )
    await chatService.handleEvent(.roomJoined(room: roomJID, occupancy: occupancy, isNewlyCreated: false), accountID: accountID)
}

@MainActor
private func membership(of room: BareJID, in chatService: ChatService, accountID: UUID) -> RoomMembership {
    chatService.roomService.membership(forRoomJIDString: room.description, accountID: accountID)
}

private func refusedPresenceError(_ condition: XMPPStanzaError.Condition) -> XMPPStanzaError {
    XMPPStanzaError(errorType: .cancel, condition: condition)
}

enum RoomRejoinTests {
    struct Remembering {
        @Test(arguments: [false, true])
        @MainActor
        func `a join is remembered under the confirmed nickname unless it is a visit`(isVisit: Bool) async throws {
            let harness = try await makeRejoinHarness()
            let accountID = harness.accountID
            let chatService = harness.chatService
            await harness.store.addConversation(makeRoom(roomJID, accountID: accountID, rejoinsOnConnect: false))
            chatService.roomJoinsAreVisits = isVisit

            let join = Task { @MainActor in
                try await chatService.joinRoomAwaitingEcho(jid: roomJID, nickname: "alice", accountID: accountID)
            }
            _ = await harness.transport.waitForSent(matching: isJoinPresence)
            // The room's answer takes a round trip, so the join has stored its conversation by then.
            try await eventually { try await storedRoom(roomJID, in: harness.store, accountID: accountID) != nil }
            // The room gives another nickname than the one asked for.
            let occupancy = RoomOccupancy(
                nickname: "alice_",
                occupants: [RoomOccupant(nickname: "alice_", affiliation: .member, role: .participant)],
                subject: nil
            )
            await chatService.handleEvent(.roomJoined(room: roomJID, occupancy: occupancy, isNewlyCreated: false), accountID: accountID)
            try await join.value

            #expect(try await harness.rejoinsOnConnect(roomJID) == !isVisit)
            // Rejoining on a later connect asks for the nickname the room confirmed, which a visit leaves alone.
            #expect(try await storedRoom(roomJID, in: harness.store, accountID: accountID)?.roomNickname == (isVisit ? "alice" : "alice_"))

            await harness.accountService.disconnect(accountID: accountID)
        }

        @Test
        @MainActor
        func `a destroy handled while a join stores the room's rejoin turns that rejoin off`() async throws {
            let harness = try await makeRejoinHarness()
            let chatService = harness.chatService
            let accountID = harness.accountID
            await harness.store.addConversation(makeRoom(roomJID, accountID: accountID, rejoinsOnConnect: false))
            let join = Task { @MainActor in
                try await chatService.joinRoomAwaitingEcho(jid: roomJID, nickname: "alice", accountID: accountID)
            }
            _ = await harness.transport.waitForSent(matching: isJoinPresence)
            // Under an unchanged nickname, storing the rejoin is the join's first write.
            let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
            await harness.store.installConversationWriteGate(entered: entered, release: release)
            try await confirmJoin(harness)
            try #require(try await boundedOutcome { await entered.wait() } != nil, "The join stored nothing")

            await chatService.handleEvent(.roomDestroyed(room: roomJID, reason: nil, alternateVenue: nil), accountID: accountID)
            await release.signal()
            try await join.value

            let stored = try #require(try await storedRoom(roomJID, in: harness.store, accountID: accountID))
            #expect(stored.roomDestruction == RoomDestruction(reason: nil, replacement: nil))
            #expect(!stored.rejoinsOnConnect)
            await harness.accountService.disconnect(accountID: accountID)
        }

        @Test(arguments: [true, false])
        @MainActor
        func `leaving forgets the room unless it ends a visit`(forget: Bool) async throws {
            let harness = try await makeRejoinHarness()
            await harness.store.addConversation(makeRoom(roomJID, accountID: harness.accountID, rejoinsOnConnect: true))

            try await harness.chatService.leaveRoom(jid: roomJID, accountID: harness.accountID, forget: forget)

            #expect(try await harness.rejoinsOnConnect(roomJID) == !forget)

            await harness.accountService.disconnect(accountID: harness.accountID)
        }

        @Test
        @MainActor
        func `leaving while offline still keeps the room from being joined again`() async throws {
            let store = MockPersistenceStore()
            let service = makeChatService(store: store)
            await store.addConversation(makeRoom(roomJID, accountID: testAccountID, rejoinsOnConnect: true))

            await #expect(throws: ChatService.ChatServiceError.self) {
                try await service.leaveRoom(jid: roomJID, accountID: testAccountID)
            }

            #expect(try await storedRoom(roomJID, in: store, accountID: testAccountID)?.rejoinsOnConnect == false)
        }

        @Test(arguments: [
            (OccupantLeaveReason.kicked(actor: nil, reason: nil), false),
            (.banned(actor: nil, reason: nil), false),
            (.affiliationChanged(actor: nil, reason: nil), false),
            (.serviceShutdown, true),
            (nil, true)
        ] as [(OccupantLeaveReason?, Bool)])
        @MainActor
        func `only being thrown out of a room forgets it`(reason: OccupantLeaveReason?, staysRemembered: Bool) async throws {
            // A nickname other than the stored one: the room's word alone says the removal is the user's.
            let room = try await roomAfterOccupantLeft(nickname: "alice_", reason: reason, isSelf: true)

            #expect(room.rejoinsOnConnect == staysRemembered)
        }

        /// "alice" is the stored nickname, which another occupant may hold while a join under another one is pending.
        @Test(arguments: ["bob", "alice"])
        @MainActor
        func `someone else being removed changes nothing`(nickname: String) async throws {
            let room = try await roomAfterOccupantLeft(nickname: nickname, reason: .kicked(actor: nil, reason: nil), isSelf: false)

            #expect(room.rejoinsOnConnect)
        }

        @MainActor
        private func roomAfterOccupantLeft(nickname: String, reason: OccupantLeaveReason?, isSelf: Bool) async throws -> Conversation {
            let store = MockPersistenceStore()
            let service = makeChatService(store: store)
            await store.addConversation(makeRoom(roomJID, accountID: testAccountID, rejoinsOnConnect: true))

            let occupant = RoomOccupant(nickname: nickname, affiliation: .none, role: .none)
            await service.handleEvent(.roomOccupantLeft(room: roomJID, occupant: occupant, reason: reason, isSelf: isSelf), accountID: testAccountID)

            return try #require(try await storedRoom(roomJID, in: store, accountID: testAccountID))
        }
    }

    struct Membership {
        @Test(arguments: [
            (OccupantLeaveReason.kicked(actor: "mod", reason: "spam"), RoomMembership.removed(RoomRemoval(kind: .kicked, actor: "mod", reason: "spam"))),
            (.banned(actor: nil, reason: nil), .removed(RoomRemoval(kind: .banned, actor: nil, reason: nil))),
            (.affiliationChanged(actor: "owner", reason: nil), .removed(RoomRemoval(kind: .membershipRevoked, actor: "owner", reason: nil))),
            (.serviceShutdown, .notJoined),
            (nil, .notJoined)
        ] as [(OccupantLeaveReason?, RoomMembership)])
        @MainActor
        func `the user's own departure empties the room and says why`(reason: OccupantLeaveReason?, expected: RoomMembership) async {
            let store = MockPersistenceStore()
            let service = makeChatService(store: store)
            await store.addConversation(makeRoom(roomJID, accountID: testAccountID, rejoinsOnConnect: true))
            let occupants = ["alice", "bob"].map { RoomOccupant(nickname: $0, affiliation: .member, role: .participant) }
            let occupancy = RoomOccupancy(nickname: "alice", occupants: occupants, subject: nil)
            await service.handleEvent(.roomJoined(room: roomJID, occupancy: occupancy, isNewlyCreated: false), accountID: testAccountID)

            let own = RoomOccupant(nickname: "alice", affiliation: .none, role: .none)
            await service.handleEvent(.roomOccupantLeft(room: roomJID, occupant: own, reason: reason, isSelf: true), accountID: testAccountID)

            #expect(service.participants(forRoomJIDString: roomJID.description, accountID: testAccountID).isEmpty)
            #expect(membership(of: roomJID, in: service, accountID: testAccountID) == expected)
        }

        @Test
        @MainActor
        func `a refusal drops the occupants seen before it`() async {
            let service = makeChatService(store: MockPersistenceStore())
            let bob = RoomOccupant(nickname: "bob", affiliation: .member, role: .participant)
            await service.handleEvent(.roomOccupantJoined(room: roomJID, occupant: bob), accountID: testAccountID)

            let refusal = XMPPEvent.roomJoinRefused(room: roomJID, nickname: "alice", error: refusedPresenceError(.registrationRequired))
            await service.handleEvent(refusal, accountID: testAccountID)

            #expect(service.participants(forRoomJIDString: roomJID.description, accountID: testAccountID).isEmpty)
            let expected = RoomJoinRefusal(condition: .registrationRequired, text: nil, attemptedNickname: "alice")
            #expect(membership(of: roomJID, in: service, accountID: testAccountID) == .refused(expected))
        }

        @Test(arguments: [
            (XMPPStanzaError.Condition.forbidden, false), (.registrationRequired, false), (.conflict, true), (.notAuthorized, true),
            (.notAcceptable, true), (.notAllowed, true)
        ] as [(XMPPStanzaError.Condition, Bool)])
        @MainActor
        func `only a refusal the room repeats for every join stops the room rejoining on connect`(
            condition: XMPPStanzaError.Condition, staysRemembered: Bool
        ) async throws {
            let store = MockPersistenceStore()
            let service = makeChatService(store: store)
            await store.addConversation(makeRoom(roomJID, accountID: testAccountID, rejoinsOnConnect: true))

            let refusal = XMPPEvent.roomJoinRefused(room: roomJID, nickname: "alice", error: refusedPresenceError(condition))
            await service.handleEvent(refusal, accountID: testAccountID)

            #expect(try await storedRoom(roomJID, in: store, accountID: testAccountID)?.rejoinsOnConnect == staysRemembered)
        }

        @Test
        @MainActor
        func `a refused first join fails with the room's reason and leaves the new room unlisted`() async throws {
            let harness = try await makeRejoinHarness()
            let chatService = harness.chatService
            let accountID = harness.accountID
            let join = Task { @MainActor in
                try await chatService.joinRoomAwaitingEcho(jid: roomJID, nickname: "alice", accountID: accountID, timeout: .seconds(60))
            }
            _ = await harness.transport.waitForSent(matching: isJoinPresence)

            let refusal = XMPPEvent.roomJoinRefused(room: roomJID, nickname: "alice", error: refusedPresenceError(.registrationRequired))
            await chatService.handleEvent(refusal, accountID: accountID)

            let error = await #expect(throws: ChatService.ChatServiceError.self) { try await join.value }
            guard case let .roomJoinRefused(room, roomRefusal)? = error else {
                Issue.record("Expected roomJoinRefused, got \(String(describing: error))")
                return
            }
            #expect(room == roomJID)
            #expect(roomRefusal.reason == .membersOnly)
            #expect(try await storedRoom(roomJID, in: harness.store, accountID: accountID)?.isListed == false)
            #expect(chatService.roomMembership(forRoomJIDString: roomJID.description, accountID: accountID) == .refused(roomRefusal))
            await harness.accountService.disconnect(accountID: accountID)
        }
    }

    /// One-shot CLI commands make their joins visits, which leave the app's list and nickname alone.
    struct Visits {
        @Test
        @MainActor
        func `a visit to an unknown room keeps it unlisted, with the history sent before the room's answer in it`() async throws {
            let harness = try await makeRejoinHarness()
            let chatService = harness.chatService
            let accountID = harness.accountID
            chatService.roomJoinsAreVisits = true
            let join = Task { @MainActor in
                try await chatService.joinRoomAwaitingEcho(jid: roomJID, nickname: "alice", accountID: accountID)
            }
            _ = await harness.transport.waitForSent(matching: isJoinPresence)

            var history = try XMPPMessage(type: .groupchat, to: .bare(#require(BareJID.parse(testJIDString))), id: "h1")
            history.from = try .full(#require(FullJID(bareJID: roomJID, resourcePart: "bob")))
            history.body = "Earlier"
            await chatService.handleEvent(.roomMessageReceived(history, author: nil), accountID: accountID)
            try await confirmJoin(harness)
            try await join.value

            let rooms = try await harness.store.fetchConversations(for: accountID).filter { $0.jid == roomJID && $0.type == .groupchat }
            #expect(rooms.count == 1)
            #expect(rooms.first?.isListed == false)
            #expect(rooms.first?.lastMessagePreview == "Earlier")
            await harness.accountService.disconnect(accountID: accountID)
        }

        @Test
        @MainActor
        func `a visit leaves a listed room listed`() async throws {
            let harness = try await makeRejoinHarness()
            await harness.store.addConversation(makeRoom(roomJID, accountID: harness.accountID, rejoinsOnConnect: false))
            harness.chatService.roomJoinsAreVisits = true

            try await joinConfirmed(harness)

            #expect(try await storedRoom(roomJID, in: harness.store, accountID: harness.accountID)?.isListed == true)
            await harness.accountService.disconnect(accountID: harness.accountID)
        }

        @Test
        @MainActor
        func `a confirmed join lists a room that was not listed and shows it`() async throws {
            let harness = try await makeRejoinHarness()
            var unlisted = makeRoom(roomJID, accountID: harness.accountID, rejoinsOnConnect: false)
            unlisted.isListed = false
            await harness.store.addConversation(unlisted)

            try await joinConfirmed(harness)

            #expect(try await storedRoom(roomJID, in: harness.store, accountID: harness.accountID)?.isListed == true)
            #expect(harness.chatService.openConversations.contains { $0.id == unlisted.id && $0.isListed })
            await harness.accountService.disconnect(accountID: harness.accountID)
        }

        @Test
        @MainActor
        func `a visit's own rename leaves the stored nickname`() async throws {
            let harness = try await makeRejoinHarness()
            let chatService = harness.chatService
            await harness.store.addConversation(makeRoom(roomJID, accountID: harness.accountID, rejoinsOnConnect: true))
            chatService.roomJoinsAreVisits = true
            try await joinConfirmed(harness)

            let renamed = RoomOccupant(nickname: "alice2", affiliation: .member, role: .participant)
            await chatService.handleEvent(.roomOccupantNickChanged(room: roomJID, oldNickname: "alice", occupant: renamed, isSelf: true), accountID: harness.accountID)
            for task in chatService.takePendingTasks() {
                await task.value
            }

            #expect(try await storedRoom(roomJID, in: harness.store, accountID: harness.accountID)?.roomNickname == "alice")
            await harness.accountService.disconnect(accountID: harness.accountID)
        }

        @Test
        @MainActor
        func `a visit's confirmation leaves the stored occupant id`() async throws {
            let harness = try await makeRejoinHarness()
            var room = makeRoom(roomJID, accountID: harness.accountID, rejoinsOnConnect: true)
            room.roomOccupantID = "occupant-app"
            await harness.store.addConversation(room)
            harness.chatService.roomJoinsAreVisits = true

            try await joinConfirmed(harness, occupantID: "occupant-visit")

            #expect(try await storedRoom(roomJID, in: harness.store, accountID: harness.accountID)?.roomOccupantID == "occupant-app")
            await harness.accountService.disconnect(accountID: harness.accountID)
        }

        @Test
        @MainActor
        func `after a visit under another nickname the room is joined again under the app's`() async throws {
            let harness = try await makeRejoinHarness()
            let chatService = harness.chatService
            let accountID = harness.accountID
            await harness.store.addConversation(makeRoom(roomJID, accountID: accountID, rejoinsOnConnect: true))
            chatService.roomJoinsAreVisits = true
            try await joinConfirmed(harness, as: "visitor")
            try await chatService.leaveRoom(jid: roomJID, accountID: accountID, forget: false)
            let joinsBefore = await harness.joinPresences().count

            let facts = chatService.sessionFacts(for: roomJID, accountID: accountID)
            #expect(await chatService.ownNickname(facts: facts) == "alice")
            await chatService.rejoinRooms(accountID: accountID, excluding: [])
            await chatService.handleEvent(.mucSelfPingFailed(room: roomJID, reason: .notJoined), accountID: accountID)

            #expect(await harness.joinPresences().count == joinsBefore + 2)
            await harness.accountService.disconnect(accountID: accountID)
        }
    }

    /// A join to a room the user is in keeps the room. Under the same nickname it sends nothing, and under another one
    /// XEP-0045 treats it as a nickname change. Only the self-ping rejoin joins afresh.
    struct JoinedRoom {
        private struct LookupFailure: Error {}

        @Test
        @MainActor
        func `a nickname change whose conversation lookup fails keeps the room joined`() async throws {
            let harness = try await makeRejoinHarness()
            try await joinConfirmed(harness)
            await harness.store.setFetchConversationsError(LookupFailure())

            await #expect(throws: LookupFailure.self) {
                try await harness.chatService.joinRoom(jid: roomJID, nickname: "alice2", accountID: harness.accountID)
            }

            #expect(membership(of: roomJID, in: harness.chatService, accountID: harness.accountID) == .joined)
            await harness.store.setFetchConversationsError(nil)
            await harness.accountService.disconnect(accountID: harness.accountID)
        }

        @Test
        @MainActor
        func `joining a room the user is in under the same nickname completes at once`() async throws {
            let harness = try await makeRejoinHarness()
            // Joined without remembering, as an auto-join bookmark does.
            harness.chatService.roomJoinsAreVisits = true
            try await joinConfirmed(harness)
            harness.chatService.roomJoinsAreVisits = false
            try #require(try await harness.rejoinsOnConnect(roomJID) == false)
            let sentBefore = await harness.transport.sentBytes.count

            try await harness.chatService.joinRoomAwaitingEcho(jid: roomJID, nickname: "alice", accountID: harness.accountID, timeout: .milliseconds(200))

            #expect(await harness.transport.sentBytes.count == sentBefore)
            #expect(try await harness.rejoinsOnConnect(roomJID) == true)
            await harness.accountService.disconnect(accountID: harness.accountID)
        }

        @Test
        @MainActor
        func `joining a room the user is in under another nickname completes on the room's rename`() async throws {
            let harness = try await makeRejoinHarness()
            try await joinConfirmed(harness)
            let chatService = harness.chatService
            let accountID = harness.accountID

            let join = Task { @MainActor in
                try await chatService.joinRoomAwaitingEcho(jid: roomJID, nickname: "alice2", accountID: accountID)
            }
            _ = await harness.transport.waitForSent { $0.contains("<presence") && $0.contains("/alice2") }
            // Another occupant's rename does not answer the join.
            let bob = RoomOccupant(nickname: "bobby", affiliation: .member, role: .participant)
            await chatService.handleEvent(.roomOccupantNickChanged(room: roomJID, oldNickname: "bob", occupant: bob, isSelf: false), accountID: accountID)
            for task in chatService.takePendingTasks() {
                await task.value
            }
            #expect(chatService.roomJoinNotifiers[RoomJoinKey(accountID: accountID, room: roomJID)] != nil)
            let renamed = RoomOccupant(nickname: "alice2", affiliation: .member, role: .participant)
            await chatService.handleEvent(.roomOccupantNickChanged(room: roomJID, oldNickname: "alice", occupant: renamed, isSelf: true), accountID: accountID)
            try await join.value

            #expect(try await storedRoom(roomJID, in: harness.store, accountID: accountID)?.roomNickname == "alice2")
            await harness.accountService.disconnect(accountID: accountID)
        }

        @Test
        @MainActor
        func `the self-ping rejoin joins afresh though the module still holds the room`() async throws {
            let harness = try await makeRejoinHarness()
            try await joinConfirmed(harness)
            let joinsBefore = await harness.joinPresences().count

            await harness.chatService.handleEvent(.mucSelfPingFailed(room: roomJID, reason: .notJoined), accountID: harness.accountID)

            #expect(await harness.joinPresences().count == joinsBefore + 1)
            await harness.accountService.disconnect(accountID: harness.accountID)
        }
    }

    struct RejoinOnConnect {
        @Test(arguments: [true, false])
        @MainActor
        func `a connect joins again the remembered rooms that no auto-join bookmark covers`(autoJoinEnabled: Bool) async throws {
            let harness = try await makeRejoinHarness()
            let accountID = harness.accountID
            await harness.store.addConversation(makeRoom(roomJID, accountID: accountID, rejoinsOnConnect: true))
            await harness.store.addConversation(makeRoom(bookmarkedRoomJID, accountID: accountID, rejoinsOnConnect: true))
            await harness.store.addConversation(makeRoom(leftRoomJID, accountID: accountID, rejoinsOnConnect: false))
            harness.bookmarksService.autoJoinEnabled = autoJoinEnabled
            let bookmarksService = harness.bookmarksService

            let boundJID = try #require(FullJID.parse("\(testJIDString)/test"))
            let connected = Task { @MainActor in
                await bookmarksService.handleEvent(.connected(boundJID), accountID: accountID)
            }
            try await answerBookmarksFetch(on: harness.transport, autoJoin: [bookmarkedRoomJID])
            await connected.value

            let joined = await harness.joinPresences()
            let expectedJoins = autoJoinEnabled ? 1 : 0
            #expect(joined.count == 2 * expectedJoins)
            #expect(joined.count { $0.contains("\(bookmarkedRoomJID)/alice") } == expectedJoins)
            #expect(joined.count { $0.contains("\(roomJID)/alice") } == expectedJoins)

            await harness.accountService.disconnect(accountID: accountID)
        }

        @Test
        @MainActor
        func `a connect leaves out a destroyed room whose bookmark asks for auto-join, and keeps the bookmark`() async throws {
            let harness = await ActionHarness(
                bookmarks: [bookmarkItem(roomJID, autojoin: true), bookmarkItem(bookmarkedRoomJID, autojoin: true)],
                answeringDiscoOf: [roomJID, bookmarkedRoomJID]
            )
            await harness.addRoom(roomJID, rejoinsOnConnect: false, destruction: RoomDestruction(reason: nil, replacement: nil))
            await harness.addRoom(bookmarkedRoomJID, rejoinsOnConnect: false)

            try await harness.connect()
            try await harness.awaitSignInPass()

            #expect(await harness.joins(of: roomJID, on: harness.transport) == 0)
            #expect(await harness.joins(of: bookmarkedRoomJID, on: harness.transport) == 1)
            #expect(await harness.publishes(on: harness.transport) == 0)
            #expect(harness.keptAutojoin(roomJID) == true)
            await harness.close()
        }

        private struct StoreFailure: Error {}

        @Test
        @MainActor
        func `an auto-join is left out when nothing tells whether the room was destroyed`() async throws {
            let harness = await ActionHarness(bookmarks: [bookmarkItem(roomJID, autojoin: true)], answeringDiscoOf: [roomJID])
            await harness.addRoom(roomJID, rejoinsOnConnect: false, destruction: RoomDestruction(reason: nil, replacement: nil))
            await harness.store.setFetchConversationError(StoreFailure())

            try await harness.connect()
            try await harness.awaitSignInPass()

            #expect(harness.keptAutojoin(roomJID) == true)
            #expect(await harness.joins(of: roomJID, on: harness.transport) == 0)
            await harness.close()
        }

        @Test
        @MainActor
        func `an auto-join turned off while the stored room is looked up joins nothing`() async throws {
            let harness = await ActionHarness(answeringDiscoOf: [roomJID])
            try await harness.connect()
            try await harness.awaitSignInPass()
            let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
            await harness.store.installFetchConversationGate(entered: entered, release: release)

            let turnOn = Task { try await harness.deliverBookmarkPush(roomJID, autojoin: true) }
            try #require(try await boundedOutcome { await entered.wait() } != nil, "The stored room was not looked up")
            try await harness.deliverBookmarkPush(roomJID, autojoin: false)
            await release.signal()
            try await turnOn.value

            #expect(await harness.joins(of: roomJID, on: harness.transport) == 0)
            await harness.close()
        }
    }
}
