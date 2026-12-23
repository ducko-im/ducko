import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let contactJID = BareJID(localPart: "contact", domainPart: "example.com")!
private let roomJID = BareJID(localPart: "room", domainPart: "conference.example.com")!
private let otherRoomJID = BareJID(localPart: "other", domainPart: "conference.example.com")!

/// When each archive's catch-up ends, and what of a chat shows and can be read until then.
@MainActor
struct ChatServiceCatchUpEndTests {
    /// An account added before the messages below, with a chat for each of `jids`, whose last message came at 09:00.
    func connect(
        with jids: [BareJID], modules: [any XMPPModule] = [MAMModule()],
        seed: (_ transcripts: MockTranscriptStore, _ conversation: Conversation) async throws -> Void = { _, _ in }
    ) async throws -> CatchUpHarness {
        let addedAt = try Self.date("2026-02-01T00:00:00Z")
        let lastMessageAt = try Self.date("2026-03-01T09:00:00Z")
        let harness = try await CatchUpHarness.connect(modules: modules, accountCreatedAt: addedAt) { store, transcripts, accountID in
            for jid in jids {
                let conversation = Conversation(
                    id: UUID(), accountID: accountID, jid: jid, type: jid == contactJID ? .chat : .groupchat, isMuted: false,
                    lastMessageDate: lastMessageAt, unreadCount: 0, createdAt: addedAt
                )
                try await store.upsertConversation(conversation)
                try await seed(transcripts, conversation)
            }
        }
        try await harness.chatService.loadConversations(for: harness.accountID)
        harness.chatService.startSession(accountID: harness.accountID)
        return harness
    }

    /// The account's stream goes on where it was.
    private func resumeStream(in harness: CatchUpHarness) throws {
        let resumed = try XMPPEvent.streamResumed(#require(FullJID.parse("alice@example.com/ducko")))
        harness.accountService.handleEvent(resumed, accountID: harness.accountID)
        harness.chatService.receiveCatchUpEvent(resumed, accountID: harness.accountID)
    }

    private static func date(_ stamp: String) throws -> Date {
        try #require(Date(xmppTimestamp: stamp))
    }

    /// A stored message, from the contact or bob unless the user sent it.
    static func stored(
        _ id: String, in conversation: Conversation, serverID: String? = nil, at stamp: String, isOutgoing: Bool = false
    ) throws -> ChatMessage {
        try ChatMessage(
            id: UUID(), conversationID: conversation.id, stanzaID: id, serverID: serverID,
            fromJID: isOutgoing ? "alice@example.com" : conversation.type == .chat ? conversation.jid.description : "bob", body: id,
            timestamp: date(stamp), isOutgoing: isOutgoing,
            isDelivered: false, isEdited: false, type: conversation.type.rawValue
        )
    }

    /// What bob, or the contact, wrote at `minute` past ten, known to the archive as `arch-<id>`.
    private static func entry(_ id: String, in jid: BareJID, minute: Int = 0) -> ArchiveEntry {
        let sender = jid == contactJID ? "\(jid)/phone" : "\(jid)/bob"
        return ArchiveEntry(
            archiveID: "arch-\(id)",
            message: "<message from='\(sender)' to='alice@example.com/ducko' type='\(jid == contactJID ? "chat" : "groupchat")' id='\(id)'>"
                + "<body>\(id)</body></message>",
            stamp: String(format: "2026-03-01T10:%02d:00Z", minute)
        )
    }

    /// Waits for the next query of the archive of `room`, or the account's own when nil.
    private func query(of room: BareJID?, in harness: CatchUpHarness, answered: inout Set<String>) async throws -> ArchiveQuery {
        let seen = answered
        let iq = try await awaitSent(on: harness.transport) { iq in
            guard iq.contains("urn:xmpp:mam:2"), !seen.contains(extractIQID(from: iq) ?? "") else { return false }
            return room.map { iq.contains("to=\"\($0)\"") } ?? !iq.contains("conference.example.com")
        }
        let id = try #require(extractIQID(from: iq))
        answered.insert(id)
        return try ArchiveQuery(iq: iq, iqID: id, queryID: #require(extractQueryID(from: iq)))
    }

    private func answer(
        _ query: ArchiveQuery, of room: BareJID?, with page: [ArchiveEntry], complete: Bool = true, in harness: CatchUpHarness
    ) async {
        for entry in page {
            let result = entry.result(queryID: query.queryID)
            await harness.transport.simulateReceive(room.map { result.replacing("<message><result", with: "<message from='\($0)'><result") } ?? result)
        }
        await harness.transport.simulateReceive(
            "<iq type='result' id='\(query.iqID)'\(room.map { " from='\($0)'" } ?? "")><fin xmlns='urn:xmpp:mam:2'\(complete ? " complete='true'" : "")>"
                + "<set xmlns='http://jabber.org/protocol/rsm'>\(page.last.map { "<last>\($0.archiveID)</last>" } ?? "")</set></fin></iq>"
        )
    }

    private func fail(_ query: ArchiveQuery, in harness: CatchUpHarness) async {
        await harness.transport.simulateReceive(
            "<iq type='error' id='\(query.iqID)'><error type='cancel'><service-unavailable xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
        )
    }

    private func chat(with jid: BareJID, in harness: CatchUpHarness) throws -> Conversation {
        try #require(harness.chatService.openConversations.first { $0.jid == jid })
    }

    private func shown(in conversation: Conversation, limit: Int = 50, _ harness: CatchUpHarness) async throws -> [String?] {
        try await harness.chatService.fetchShownMessages(for: conversation.id, before: nil, limit: limit).map(\.stanzaID)
    }

    private func liveMessage(_ id: String, from sender: String = "\(contactJID)/phone") -> XMPPMessage {
        var message = XMPPMessage(type: .chat, to: JID.parse("alice@example.com"), id: id)
        message.from = JID.parse(sender)
        message.body = id
        return message
    }

    /// Hands the chat service the user's join of the room, after which the room replays its history. The room tells no
    /// occupant id of the user's.
    func confirmJoin(in harness: CatchUpHarness) async {
        let occupancy = RoomOccupancy(nickname: "alice", occupants: [], subject: nil)
        await harness.chatService.handleEvent(.roomJoined(room: roomJID, occupancy: occupancy, isNewlyCreated: false), accountID: harness.accountID)
    }

    /// What bob wrote in the room, replayed on join when `delayed`.
    func roomMessage(_ id: String, delayed stamp: String?, serverID: String? = nil) -> XMPPMessage {
        var message = XMPPMessage(type: .groupchat, to: JID.parse("alice@example.com"), id: id)
        message.from = JID.parse("\(roomJID)/bob")
        message.body = id
        if let stamp {
            message.element.addChild(DuckoXMPP.XMLElement(
                name: "delay", namespace: XMPPNamespaces.delay, attributes: ["stamp": stamp, "from": roomJID.description]
            ))
        }
        if let serverID {
            message.element.addChild(DuckoXMPP.XMLElement(
                name: "stanza-id", namespace: XMPPNamespaces.stanzaID, attributes: ["id": serverID, "by": roomJID.description]
            ))
        }
        return message
    }

    // MARK: - Rooms

    /// A room's server can take its time, or never finish.
    @Test func `a room is caught up on while another one's archive is still read`() async throws {
        let harness = try await connect(with: [roomJID, otherRoomJID])
        let other = try chat(with: otherRoomJID, in: harness)
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        try await answer(query(of: nil, in: harness, answered: &answered), of: nil, with: [], in: harness)
        let slow = try await query(of: roomJID, in: harness, answered: &answered)

        try await answer(
            query(of: otherRoomJID, in: harness, answered: &answered), of: otherRoomJID, with: [Self.entry("m1", in: otherRoomJID)], in: harness
        )

        try #require(try await boundedOutcome { _ = await harness.chatService.finishCatchUp(of: other) } != nil)
        #expect(try chat(with: otherRoomJID, in: harness).unreadCount == 1)
        #expect(try await shown(in: other, harness) == ["m1"])
        #expect(!harness.chatService.hasCatchUpEnded(accountID: harness.accountID))
        await answer(slow, of: roomJID, with: [], in: harness)
        try await CatchUpHarness.drain(tasks)
        #expect(harness.chatService.hasCatchUpEnded(accountID: harness.accountID))
        await harness.disconnect()
    }

    /// The pages of many rooms would share a slow connection until all of them time out.
    @Test func `a few rooms are read at once, and the next one starts when one of them is done`() async throws {
        let rooms = try (0 ..< 7).map { try #require(BareJID.parse("room\($0)@conference.example.com")) }
        let harness = try await connect(with: rooms)
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        try await answer(query(of: nil, in: harness, answered: &answered), of: nil, with: [], in: harness)
        var reading: [(room: BareJID, query: ArchiveQuery)] = []
        func takeNext() async throws {
            let next = try await nextArchiveQuery(on: harness.transport, answered: &answered)
            try reading.append((#require(rooms.first { next.iq.contains("to=\"\($0)\"") }), next))
        }
        for _ in 0 ..< 5 {
            try await takeNext()
        }
        func queryCount() async -> Int {
            await harness.transport.sentBytes.count { String(decoding: $0, as: UTF8.self).contains("urn:xmpp:mam:2") }
        }
        await leaveTimeForUnwantedWork()
        #expect(await queryCount() == 6)

        while let (room, query) = reading.popLast() {
            await answer(query, of: room, with: [], in: harness)
            if answered.count < 8 { try await takeNext() }
        }

        try await CatchUpHarness.drain(tasks)
        #expect(await queryCount() == 8)
        await harness.disconnect()
    }

    /// Its messages would count as read before the window has shown them, here and on the user's other devices.
    @Test func `a room read once its join confirms shows and reads nothing before it ends, also after the others`() async throws {
        let harness = try await connect(with: [roomJID])
        harness.chatService.featureSource = FixedFeatureSource.archiving(roomFeatures: [XMPPNamespaces.occupantID])
        let room = try chat(with: roomJID, in: harness)
        var endings = 0
        harness.chatService.onCatchUpEnded = { _ in endings += 1 }
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        try await answer(query(of: nil, in: harness, answered: &answered), of: nil, with: [], in: harness)
        try await CatchUpHarness.drain(tasks)
        try #require(endings == 1)
        // Nobody waits for a join that may never come.
        #expect(!harness.chatService.isCatchingUp(on: room))

        let joinTasks = await harness.confirmJoin()
        try await answer(
            query(of: roomJID, in: harness, answered: &answered), of: roomJID, with: [Self.entry("m1", in: roomJID)], complete: false, in: harness
        )
        let second = try await query(of: roomJID, in: harness, answered: &answered)
        let ended = Task { await harness.chatService.finishCatchUp(of: room) }
        #expect(try await shown(in: room, harness).isEmpty)
        // As a click on the room would, were the end not waited for.
        await harness.chatService.selectConversation(room.id, accountID: harness.accountID)
        await harness.chatService.finishQueuedOperations()
        #expect(try chat(with: roomJID, in: harness).unreadCount == 1)
        #expect(harness.chatService.messages.isEmpty)

        await answer(second, of: roomJID, with: [Self.entry("m2", in: roomJID, minute: 1)], in: harness)
        try await CatchUpHarness.drain(joinTasks)
        try #require(try await boundedOutcome { _ = await ended.value } != nil)
        #expect(await ended.value)
        #expect(try await shown(in: room, harness) == ["m1", "m2"])
        #expect(try chat(with: roomJID, in: harness).unreadCount == 2)
        #expect(endings == 2)
        await harness.disconnect()
    }

    /// Puts off the catch-up on `roomJID` until its join, and returns the room.
    private func putOffRoom(in harness: CatchUpHarness) async throws -> Conversation {
        harness.chatService.featureSource = FixedFeatureSource.archiving(roomFeatures: [XMPPNamespaces.occupantID])
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        try await answer(query(of: nil, in: harness, answered: &answered), of: nil, with: [], in: harness)
        try await CatchUpHarness.drain(tasks)
        let room = try chat(with: roomJID, in: harness)
        try #require(!harness.chatService.isCatchingUp(on: room))
        return room
    }

    private static let join = XMPPEvent.roomJoined(
        room: roomJID, occupancy: RoomOccupancy(nickname: "alice", occupants: [], subject: nil, ownOccupantID: "occupant-alice"), isNewlyCreated: false
    )

    /// Each event is handled in a task of its own, so what the room replays can be taken up before the join is.
    @Test func `what a room replays right after the join it waited for waits for its archive`() async throws {
        let harness = try await connect(with: [roomJID])
        let room = try await putOffRoom(in: harness)
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        harness.chatService.receiveCatchUpEvent(Self.join, accountID: harness.accountID)
        await harness.store.installFetchConversationGate(entered: entered, release: release)
        let joining = Task { await harness.chatService.handleEvent(Self.join, accountID: harness.accountID) }
        try #require(try await boundedOutcome { await entered.wait() } != nil)

        await harness.chatService.handleEvent(.roomMessageReceived(roomMessage("m2", delayed: "2026-03-01T10:01:00Z")), accountID: harness.accountID)
        try #require(await harness.transcripts.messages.map(\.stanzaID) == ["m2"])
        #expect(try await shown(in: room, harness).isEmpty)

        await release.signal()
        await joining.value
        let tasks = harness.chatService.takePendingTasks()
        var answered: Set<String> = []
        try await answer(query(of: roomJID, in: harness, answered: &answered), of: roomJID, with: [Self.entry("m1", in: roomJID)], in: harness)
        try await CatchUpHarness.drain(tasks)
        #expect(try await shown(in: room, harness) == ["m1", "m2"])
        await harness.disconnect()
    }

    @Test func `a room whose archive cannot be read after its join waits no longer`() async throws {
        let harness = try await connect(with: [roomJID])
        let room = try await putOffRoom(in: harness)
        harness.chatService.receiveCatchUpEvent(Self.join, accountID: harness.accountID)
        try #require(harness.chatService.isCatchingUp(on: room))
        await harness.disconnect()

        await harness.chatService.catchUpDeferredRoom(roomJID, accountID: harness.accountID)

        try resumeStream(in: harness)
        #expect(!harness.chatService.isCatchingUp(on: room))
        await harness.disconnect()
    }

    /// The room still waits for its join from the connection before.
    @Test func `a join before the catch-up looked which archives there are ends no other chat's wait`() async throws {
        let harness = try await connect(with: [contactJID, roomJID])
        _ = try await putOffRoom(in: harness)
        harness.chatService.startSession(accountID: harness.accountID)
        harness.chatService.receiveCatchUpEvent(Self.join, accountID: harness.accountID)
        await harness.chatService.handleEvent(Self.join, accountID: harness.accountID)
        let tasks = harness.chatService.takePendingTasks()
        await harness.transport.clearSentBytes()
        var answered: Set<String> = []
        let query = try await query(of: roomJID, in: harness, answered: &answered)

        #expect(try harness.chatService.isCatchingUp(on: chat(with: contactJID, in: harness)))
        await answer(query, of: roomJID, with: [], in: harness)
        try await CatchUpHarness.drain(tasks)
        #expect(try harness.chatService.isCatchingUp(on: chat(with: contactJID, in: harness)))
        await harness.disconnect()
    }

    /// A resumed stream brings no roster, which would start another catch-up.
    @Test func `rooms a catch-up did not reach wait for nothing once the stream is resumed`() async throws {
        let harness = try await connect(with: [contactJID, roomJID])
        let room = try chat(with: roomJID, in: harness)
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        _ = try await query(of: nil, in: harness, answered: &answered)
        try #require(harness.chatService.isCatchingUp(on: room))
        await harness.disconnect()
        try await CatchUpHarness.drain(tasks)

        try resumeStream(in: harness)

        #expect(!harness.chatService.isCatchingUp(on: room))
        #expect(try !harness.chatService.isCatchingUp(on: chat(with: contactJID, in: harness)))
        #expect(try await boundedOutcome { _ = await harness.chatService.finishCatchUp(of: room) } != nil)
        await harness.disconnect()
    }

    /// Answers `query` as a room does that lets only its occupants read.
    private func refuse(_ query: ArchiveQuery, in harness: CatchUpHarness) async {
        await harness.transport.simulateReceive(
            "<iq type='error' id='\(query.iqID)' from='\(roomJID)'><error type='auth'><forbidden xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
        )
    }

    /// Rooms are joined one after another, and a room can let only its occupants read its archive.
    @Test func `a room whose archive refuses before it is joined is read once it is, together with what it replays`() async throws {
        let harness = try await connect(with: [roomJID])
        let room = try chat(with: roomJID, in: harness)
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        try await answer(query(of: nil, in: harness, answered: &answered), of: nil, with: [], in: harness)
        try await refuse(query(of: roomJID, in: harness, answered: &answered), in: harness)
        try await CatchUpHarness.drain(tasks)
        // Nobody waits for a join that may never come.
        #expect(!harness.chatService.isCatchingUp(on: room))

        harness.chatService.receiveCatchUpEvent(Self.join, accountID: harness.accountID)
        await harness.chatService.handleEvent(Self.join, accountID: harness.accountID)
        let joinTasks = harness.chatService.takePendingTasks()
        await harness.chatService.handleEvent(.roomMessageReceived(roomMessage("m2", delayed: "2026-03-01T10:01:00Z")), accountID: harness.accountID)
        #expect(try await shown(in: room, harness).isEmpty)
        let query = try await query(of: roomJID, in: harness, answered: &answered)
        #expect(query.iq.contains("2026-03-01T09:00:00Z"))
        await answer(query, of: roomJID, with: [Self.entry("m1", in: roomJID), Self.entry("m2", in: roomJID, minute: 1)], in: harness)
        try await CatchUpHarness.drain(joinTasks)

        #expect(try await shown(in: room, harness) == ["m1", "m2"])
        await harness.disconnect()
    }

    /// Has the room confirm the user's join to `muc` alone, and returns the join.
    private func join(_ muc: MUCModule, in harness: CatchUpHarness) async throws -> Task<Void, any Error> {
        let joining = Task { _ = try await muc.joinRoom(roomJID, nickname: "alice") }
        try await eventually { muc.isInRoom(roomJID) }
        await harness.transport.simulateReceive(
            "<presence from='\(roomJID)/alice'><x xmlns='http://jabber.org/protocol/muc#user'><item affiliation='member' role='participant'/>"
                + "<status code='110'/></x></presence>"
        )
        try await eventually { muc.confirmedNickname(in: roomJID) != nil }
        return joining
    }

    /// The room the user left stays put off, and the other one is still to be read by the account's own catch-up.
    @Test func `a room that joins while another one is put off keeps waiting for its own archive`() async throws {
        let harness = try await connect(with: [roomJID, otherRoomJID])
        harness.chatService.deferredRoomCatchUps[harness.accountID] = try [chat(with: otherRoomJID, in: harness).id]
        let room = try chat(with: roomJID, in: harness)
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        let account = try await query(of: nil, in: harness, answered: &answered)
        harness.chatService.receiveCatchUpEvent(Self.join, accountID: harness.accountID)
        await harness.chatService.handleEvent(Self.join, accountID: harness.accountID)
        try await CatchUpHarness.drain(harness.chatService.takePendingTasks())

        #expect(harness.chatService.isCatchingUp(on: room))
        await harness.chatService.handleEvent(.roomMessageReceived(roomMessage("m2", delayed: "2026-03-01T10:01:00Z")), accountID: harness.accountID)
        #expect(try await shown(in: room, harness).isEmpty)

        await answer(account, of: nil, with: [], in: harness)
        try await answer(query(of: roomJID, in: harness, answered: &answered), of: roomJID, with: [Self.entry("m1", in: roomJID)], in: harness)
        try await CatchUpHarness.drain(tasks)
        #expect(try await shown(in: room, harness) == ["m1", "m2"])
        await harness.disconnect()
    }

    /// It was put off on the connection before, and joins before the account's own archive is read on this one.
    @Test func `a room read after its early join is not read again by the account's catch-up`() async throws {
        let harness = try await connect(with: [roomJID])
        _ = try await putOffRoom(in: harness)
        harness.chatService.startSession(accountID: harness.accountID)
        await harness.transport.clearSentBytes()
        harness.chatService.receiveCatchUpEvent(Self.join, accountID: harness.accountID)
        await harness.chatService.handleEvent(Self.join, accountID: harness.accountID)
        let joinTasks = harness.chatService.takePendingTasks()
        var answered: Set<String> = []
        try await answer(query(of: roomJID, in: harness, answered: &answered), of: roomJID, with: [], in: harness)
        try await CatchUpHarness.drain(joinTasks)

        let tasks = await harness.startCatchUp()
        try await answer(query(of: nil, in: harness, answered: &answered), of: nil, with: [], in: harness)
        try await CatchUpHarness.drain(tasks)

        #expect(await harness.sentArchiveQueries().count == 1)
        await harness.disconnect()
    }

    /// No join will tell then that the room can be read.
    @Test func `a room joined while its archive refused is asked again at once`() async throws {
        let muc = MUCModule()
        let harness = try await connect(with: [roomJID], modules: [MAMModule(), muc])
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        try await answer(query(of: nil, in: harness, answered: &answered), of: nil, with: [], in: harness)
        let refused = try await query(of: roomJID, in: harness, answered: &answered)
        let joining = try await join(muc, in: harness)

        await refuse(refused, in: harness)
        try await answer(query(of: roomJID, in: harness, answered: &answered), of: roomJID, with: [Self.entry("m1", in: roomJID)], in: harness)
        try await CatchUpHarness.drain(tasks)

        #expect(try await shown(in: chat(with: roomJID, in: harness), harness) == ["m1"])
        joining.cancel()
        await harness.disconnect()
    }

    /// It would be asked for good otherwise.
    @Test func `a joined room whose archive fails is not asked again`() async throws {
        let muc = MUCModule()
        let harness = try await connect(with: [roomJID], modules: [MAMModule(), muc])
        let room = try chat(with: roomJID, in: harness)
        let joining = try await join(muc, in: harness)
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        try await answer(query(of: nil, in: harness, answered: &answered), of: nil, with: [], in: harness)
        try await refuse(query(of: roomJID, in: harness, answered: &answered), in: harness)
        try await CatchUpHarness.drain(tasks)
        await harness.transport.clearSentBytes()

        try await CatchUpHarness.drain(harness.confirmJoin())

        #expect(await harness.sentArchiveQueries().isEmpty)
        #expect(!harness.chatService.isCatchingUp(on: room))
        joining.cancel()
        await harness.disconnect()
    }

    /// An account can have tens of rooms, most of them without anything new.
    @Test func `an archive with nothing new has the account's chats read from the store no second time`() async throws {
        let harness = try await connect(with: [roomJID, otherRoomJID])
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        try await answer(query(of: nil, in: harness, answered: &answered), of: nil, with: [], in: harness)
        let quiet = try await query(of: roomJID, in: harness, answered: &answered)
        let busy = try await query(of: otherRoomJID, in: harness, answered: &answered)
        // Only a read of the store shows it.
        try await harness.store.updateConversation(chat(with: roomJID, in: harness).id) { $0.unreadCount = 7 }

        await answer(quiet, of: roomJID, with: [], in: harness)
        let room = try chat(with: roomJID, in: harness)
        try #require(try await boundedOutcome { _ = await harness.chatService.finishCatchUp(of: room) } != nil)
        #expect(try chat(with: roomJID, in: harness).unreadCount == 0)

        await answer(busy, of: otherRoomJID, with: [Self.entry("m1", in: otherRoomJID)], in: harness)
        try await CatchUpHarness.drain(tasks)
        #expect(try chat(with: roomJID, in: harness).unreadCount == 7)
        await harness.disconnect()
    }

    /// A `ducko` command shares the store.
    @Test func `what was counted while the account was offline is published although catch-up finds nothing new`() async throws {
        let harness = try await connect(with: [contactJID])
        try await harness.store.updateConversation(chat(with: contactJID, in: harness).id) { $0.unreadCount = 2 }

        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        try await answer(query(of: nil, in: harness, answered: &answered), of: nil, with: [], in: harness)
        try await CatchUpHarness.drain(tasks)

        #expect(try chat(with: contactJID, in: harness).unreadCount == 2)
        await harness.disconnect()
    }

    // MARK: - Join History

    /// The room replays only its last messages, and the archive has the ones before them.
    @Test func `what a room replays on join shows together with the older messages its archive has`() async throws {
        let harness = try await connect(with: [roomJID])
        let room = try chat(with: roomJID, in: harness)
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        let account = try await query(of: nil, in: harness, answered: &answered)

        await confirmJoin(in: harness)
        await harness.chatService.handleEvent(.roomMessageReceived(roomMessage("m2", delayed: "2026-03-01T10:01:00Z")), accountID: harness.accountID)
        try #require(await harness.transcripts.messages.count == 1)
        #expect(try await shown(in: room, harness).isEmpty)
        await answer(account, of: nil, with: [], in: harness)
        try await answer(query(of: roomJID, in: harness, answered: &answered), of: roomJID, with: [
            Self.entry("m1", in: roomJID), Self.entry("m2", in: roomJID, minute: 1)
        ], in: harness)
        try await CatchUpHarness.drain(tasks)

        #expect(try await shown(in: room, harness) == ["m1", "m2"])
        await harness.disconnect()
    }

    enum UnreadRoom: CaseIterable {
        case notArchived, waitingForItsJoin, storedAfterTheOthers, archivesNotSupported, connectionLost, connectionLostBeforeCatchUp
    }

    @Test(arguments: UnreadRoom.allCases)
    func `what a room replays on join shows although its archive is not read`(room kind: UnreadRoom) async throws {
        let harness = try await connect(
            with: kind == .storedAfterTheOthers ? [] : [roomJID], modules: kind == .archivesNotSupported ? [] : [MAMModule()]
        )
        switch kind {
        case .notArchived: harness.chatService.featureSource = FixedFeatureSource(accountFeatures: [XMPPNamespaces.mam], roomFeatures: [])
        case .waitingForItsJoin: harness.chatService.featureSource = FixedFeatureSource.archiving(roomFeatures: [XMPPNamespaces.occupantID])
        case .storedAfterTheOthers, .archivesNotSupported, .connectionLost, .connectionLostBeforeCatchUp: break
        }
        // Where archives are not read at all, the messages come before the catch-up starts.
        let startsFirst = kind != .archivesNotSupported && kind != .connectionLostBeforeCatchUp
        var tasks = startsFirst ? await harness.startCatchUp() : []
        var answered: Set<String> = []
        let account = startsFirst ? try await query(of: nil, in: harness, answered: &answered) : nil
        await confirmJoin(in: harness)
        await harness.chatService.handleEvent(.roomMessageReceived(roomMessage("m1", delayed: "2026-03-01T10:00:00Z")), accountID: harness.accountID)
        let room = try chat(with: roomJID, in: harness)
        let isHeld = kind != .storedAfterTheOthers
        try #require(await harness.transcripts.messages.count == 1)
        #expect(try await shown(in: room, harness).isEmpty == isHeld)
        let revision = harness.chatService.messagesRevisions[room.id] ?? 0

        switch kind {
        case .notArchived, .waitingForItsJoin, .storedAfterTheOthers:
            try await answer(#require(account), of: nil, with: [], in: harness)
        case .archivesNotSupported:
            tasks = await harness.startCatchUp()
        case .connectionLost, .connectionLostBeforeCatchUp:
            await harness.disconnect()
            await harness.chatService.handleEvent(.disconnected(.connectionLost("lost")), accountID: harness.accountID)
        }
        try await CatchUpHarness.drain(tasks)

        #expect(try await shown(in: room, harness) == ["m1"])
        // The chat window is told.
        #expect((harness.chatService.messagesRevisions[room.id] ?? 0) == revision + (isHeld ? 1 : 0))
        await harness.disconnect()
    }

    @Test func `a room put off until its join shows what it replayed while another room is still read`() async throws {
        let harness = try await connect(with: [roomJID, otherRoomJID])
        harness.chatService.featureSource = FixedFeatureSource.archiving(roomFeatures: [XMPPNamespaces.occupantID])
        try await harness.store.updateConversation(chat(with: otherRoomJID, in: harness).id) { $0.roomOccupantID = "occupant-alice" }
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        let account = try await query(of: nil, in: harness, answered: &answered)
        await confirmJoin(in: harness)
        await harness.chatService.handleEvent(.roomMessageReceived(roomMessage("m1", delayed: "2026-03-01T10:00:00Z")), accountID: harness.accountID)
        let room = try chat(with: roomJID, in: harness)
        try #require(try await shown(in: room, harness).isEmpty)
        let revision = harness.chatService.messagesRevisions[room.id] ?? 0

        await answer(account, of: nil, with: [], in: harness)
        let other = try await query(of: otherRoomJID, in: harness, answered: &answered)

        try await eventually { harness.chatService.messagesRevisions[room.id] == revision + 1 }
        #expect(try await shown(in: room, harness) == ["m1"])
        await answer(other, of: otherRoomJID, with: [], in: harness)
        try await CatchUpHarness.drain(tasks)
        await harness.disconnect()
    }

    // MARK: - Waiting Messages

    enum LiveMessage: CaseIterable {
        case chat, encrypted, privateMessage
    }

    /// The chat a message of `kind` comes in, looked at by the user.
    private func chatInView(for kind: LiveMessage, in harness: CatchUpHarness) async throws -> Conversation {
        let conversation = if kind == .privateMessage {
            try await harness.chatService.openMUCPMConversation(roomJIDString: roomJID.description, nickname: "bob", accountID: harness.accountID)
        } else {
            try chat(with: contactJID, in: harness)
        }
        await harness.chatService.selectConversation(conversation.id, accountID: harness.accountID)
        return conversation
    }

    /// Hands the chat service a message, one the account's server kept and stamped when `stamp` tells since when.
    private func receive(_ id: String, _ kind: LiveMessage, heldSince stamp: String? = nil, in harness: CatchUpHarness) async {
        var message = liveMessage(id, from: kind == .privateMessage ? "\(roomJID)/bob" : "\(contactJID)/phone")
        if let stamp {
            message.element.addChild(DuckoXMPP.XMLElement(
                name: "delay", namespace: XMPPNamespaces.delay, attributes: ["stamp": stamp, "from": "example.com"]
            ))
        }
        switch kind {
        case .chat: await harness.chatService.handleEvent(.messageReceived(message), accountID: harness.accountID)
        case .privateMessage: await harness.chatService.handleEvent(.mucPrivateMessageReceived(message), accountID: harness.accountID)
        case .encrypted:
            await harness.chatService.receiveEncryptedMessage(
                message, content: .decrypted(message, sentTime: nil, isFromUntrustedDevice: false), origin: .live, accountID: harness.accountID
            )
        }
    }

    /// The server delivers what it kept as soon as the user signs in, before catch-up read anything.
    @Test(arguments: LiveMessage.allCases)
    func `a message the server kept while the user was away is a missed one in the chat in view too`(kind: LiveMessage) async throws {
        let harness = try await connect(with: [contactJID, roomJID])
        let conversation = try await chatInView(for: kind, in: harness)
        func unreadCount() -> Int? {
            harness.chatService.openConversations.first { $0.id == conversation.id }?.unreadCount
        }
        var announced: [String?] = []
        harness.chatService.onIncomingMessage = { message, _ in announced.append(message.stanzaID) }
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        let account = try await query(of: nil, in: harness, answered: &answered)

        await receive("held", kind, heldSince: "2026-03-01T10:01:00Z", in: harness)
        try #require(await harness.transcripts.messages.map(\.stanzaID) == ["held"])
        #expect(try await shown(in: conversation, harness).isEmpty)
        #expect(announced == ["held"])
        // The archive has it as well. That copy neither shows anything yet nor counts again.
        await answer(account, of: nil, with: [Self.entry("m1", in: contactJID), Self.entry("held", in: contactJID, minute: 1)], complete: false, in: harness)
        let second = try await query(of: nil, in: harness, answered: &answered)
        #expect(try await shown(in: conversation, harness).isEmpty)
        await answer(second, of: nil, with: [], in: harness)
        try await answer(query(of: roomJID, in: harness, answered: &answered), of: roomJID, with: [], in: harness)
        try await CatchUpHarness.drain(tasks)

        let missed = kind == .privateMessage ? ["held"] : ["m1", "held"]
        #expect(try await shown(in: conversation, harness) == missed)
        #expect(unreadCount() == missed.count)
        #expect(await harness.chatService.unreadStart(in: conversation.id)?.messageCount == missed.count)
        // As one sent again after the connection was resumed, which is seen as it comes.
        await receive("resent", kind, heldSince: "2026-03-01T10:02:00Z", in: harness)
        #expect(unreadCount() == 0)
        await harness.disconnect()
    }

    /// The archive's answer can fail before it returned the message.
    @Test func `a message the server kept is a missed one although catch-up ended before it was stored`() async throws {
        let harness = try await connect(with: [contactJID])
        let conversation = try await chatInView(for: .chat, in: harness)
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        let account = try await query(of: nil, in: harness, answered: &answered)
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        await harness.store.installFetchConversationsGate(entered: entered, release: release)
        let delivery = Task { await receive("held", .chat, heldSince: "2026-03-01T10:01:00Z", in: harness) }
        try #require(try await boundedOutcome { await entered.wait() } != nil)

        await fail(account, in: harness)
        try await CatchUpHarness.drain(tasks)
        try #require(!harness.chatService.isCatchingUp(on: conversation))
        await release.signal()
        await delivery.value

        #expect(try await shown(in: conversation, harness) == ["held"])
        #expect(try chat(with: contactJID, in: harness).unreadCount == 1)
        await harness.disconnect()
    }

    /// It is decrypted before it is filed.
    @Test func `an encrypted message is as held as it was when it arrived`() async throws {
        let harness = try await connect(with: [contactJID])
        _ = try await chatInView(for: .encrypted, in: harness)
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        try await answer(query(of: nil, in: harness, answered: &answered), of: nil, with: [], in: harness)
        try await CatchUpHarness.drain(tasks)
        let message = liveMessage("held")
        let arrival = try DirectArrival(sentTime: Self.date("2026-03-01T10:01:00Z"), isHeld: true)

        await harness.chatService.receiveEncryptedMessage(
            message, content: .decrypted(message, sentTime: nil, isFromUntrustedDevice: false), origin: .live,
            directArrival: arrival, accountID: harness.accountID
        )

        #expect(try chat(with: contactJID, in: harness).unreadCount == 1)
        await harness.disconnect()
    }

    @Test(arguments: LiveMessage.allCases)
    func `a message that comes when it is sent does not wait for catch-up`(kind: LiveMessage) async throws {
        let harness = try await connect(with: [contactJID, roomJID])
        let conversation = try await chatInView(for: kind, in: harness)
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        let account = try await query(of: nil, in: harness, answered: &answered)

        await receive("now", kind, in: harness)

        #expect(try await shown(in: conversation, harness) == ["now"])
        #expect(harness.chatService.openConversations.first { $0.id == conversation.id }?.unreadCount == 0)
        await answer(account, of: nil, with: [], in: harness)
        try await answer(query(of: roomJID, in: harness, answered: &answered), of: roomJID, with: [], in: harness)
        try await CatchUpHarness.drain(tasks)
        await harness.disconnect()
    }

    /// Catch-up starts in the second of the last stored message, so it mostly returns that one again.
    @Test func `a copy catch-up returns holds back no live message`() async throws {
        let harness = try await connect(with: [contactJID]) { transcripts, conversation in
            try await transcripts.addMessage(Self.stored("m0", in: conversation, serverID: "arch-m0", at: "2026-03-01T09:00:00Z"))
        }
        let conversation = try chat(with: contactJID, in: harness)
        await harness.chatService.selectConversation(conversation.id, accountID: harness.accountID)
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        try await answer(query(of: nil, in: harness, answered: &answered), of: nil, with: [Self.entry("m0", in: contactJID)], complete: false, in: harness)
        let second = try await query(of: nil, in: harness, answered: &answered)

        await harness.chatService.handleEvent(.messageReceived(liveMessage("now")), accountID: harness.accountID)

        #expect(try await shown(in: conversation, harness) == ["m0", "now"])
        #expect(try chat(with: contactJID, in: harness).unreadCount == 0)
        await answer(second, of: nil, with: [], in: harness)
        try await CatchUpHarness.drain(tasks)
        await harness.disconnect()
    }

    @Test func `the messages a chat had show while newer ones wait for catch-up`() async throws {
        let harness = try await connect(with: [contactJID]) { transcripts, conversation in
            try await transcripts.addMessage(Self.stored("m0", in: conversation, at: "2026-03-01T09:00:00Z"))
        }
        let conversation = try chat(with: contactJID, in: harness)
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        try await answer(query(of: nil, in: harness, answered: &answered), of: nil, with: [
            Self.entry("m1", in: contactJID), Self.entry("m2", in: contactJID, minute: 1)
        ], complete: false, in: harness)
        let second = try await query(of: nil, in: harness, answered: &answered)

        #expect(try await shown(in: conversation, limit: 1, harness) == ["m0"])
        await answer(second, of: nil, with: [], in: harness)
        try await CatchUpHarness.drain(tasks)
        await harness.disconnect()
    }

    @Test(arguments: [true, false])
    func `what catch-up stored before it was cut short shows, unread, and holds back nothing more`(connectionEnds: Bool) async throws {
        let harness = try await connect(with: [contactJID])
        let conversation = try chat(with: contactJID, in: harness)
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        try await answer(query(of: nil, in: harness, answered: &answered), of: nil, with: [Self.entry("m1", in: contactJID)], complete: false, in: harness)
        let second = try await query(of: nil, in: harness, answered: &answered)
        #expect(try await shown(in: conversation, harness).isEmpty)

        if connectionEnds {
            await harness.disconnect()
        } else {
            await fail(second, in: harness)
        }
        try await CatchUpHarness.drain(tasks)

        #expect(try await shown(in: conversation, harness) == ["m1"])
        #expect(try chat(with: contactJID, in: harness).unreadCount == 1)
        await harness.chatService.handleEvent(.messageReceived(liveMessage("now")), accountID: harness.accountID)
        #expect(try await shown(in: conversation, harness) == ["m1", "now"])
        await harness.disconnect()
    }

    // MARK: - Reconnecting

    /// The catch-up of the connection before can still be finishing.
    @Test func `a catch-up an earlier connection left behind neither ends the new one nor keeps it from a room`() async throws {
        let harness = try await connect(with: [contactJID, roomJID])
        let conversation = try chat(with: contactJID, in: harness)
        let earlier = await harness.startCatchUp()
        var answered: Set<String> = []
        try await answer(query(of: nil, in: harness, answered: &answered), of: nil, with: [], in: harness)
        let earlierRoom = try await query(of: roomJID, in: harness, answered: &answered)

        await harness.chatService.captureCatchUpStart(accountID: harness.accountID)
        harness.chatService.startSession(accountID: harness.accountID)
        let later = await harness.startCatchUp()
        try await answer(query(of: nil, in: harness, answered: &answered), of: nil, with: [Self.entry("m1", in: contactJID)], complete: false, in: harness)
        let second = try await query(of: nil, in: harness, answered: &answered)
        await answer(earlierRoom, of: roomJID, with: [], in: harness)
        try await CatchUpHarness.drain(earlier)

        #expect(try harness.chatService.isCatchingUp(on: chat(with: roomJID, in: harness)))
        #expect(!harness.chatService.hasCatchUpEnded(accountID: harness.accountID))
        #expect(try await shown(in: conversation, harness).isEmpty)
        await answer(second, of: nil, with: [], in: harness)
        try await answer(query(of: roomJID, in: harness, answered: &answered), of: roomJID, with: [], in: harness)
        try await CatchUpHarness.drain(later)
        #expect(harness.chatService.hasCatchUpEnded(accountID: harness.accountID))
        #expect(try await shown(in: conversation, harness) == ["m1"])
        await harness.disconnect()
    }

    /// Older messages read in between would count from when the account was added.
    @Test func `an archive's start is let go only when its catch-up ended`() async throws {
        let harness = try await connect(with: [contactJID])
        let conversation = try chat(with: contactJID, in: harness)
        let start = try #require(harness.chatService.catchUpStarts[harness.accountID]?.chats)
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        let account = try await query(of: nil, in: harness, answered: &answered)
        await answer(account, of: nil, with: [Self.entry("m1", in: contactJID)], complete: false, in: harness)
        let second = try await query(of: nil, in: harness, answered: &answered)
        // Holds the conversations read back at the end.
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        await harness.store.installFetchConversationsGate(entered: entered, release: release)
        await answer(second, of: nil, with: [], in: harness)
        try #require(try await boundedOutcome { await entered.wait() } != nil)

        #expect(harness.chatService.missedStartForOlderHistory(of: conversation, accountID: harness.accountID) == start)
        await release.signal()
        try await CatchUpHarness.drain(tasks)
        #expect(harness.chatService.missedStartForOlderHistory(of: conversation, accountID: harness.accountID) == nil)
        await harness.disconnect()
    }

    // MARK: - Where the New Messages Start

    /// A notice that was read later counts twice.
    @Test(arguments: [3, 2, 1])
    func `the unread messages start after the read position, however high the count`(unreadCount: Int) async throws {
        var stored: [ChatMessage] = []
        let harness = try await connect(with: [contactJID]) { transcripts, conversation in
            stored = try [("m0", "08:59"), ("m1", "09:00"), ("m2", "10:00"), ("m3", "10:01")].map { id, time in
                try Self.stored(id, in: conversation, at: "2026-03-01T\(time):00Z")
            }
            for message in stored {
                await transcripts.addMessage(message)
            }
        }
        let conversation = try chat(with: contactJID, in: harness)
        let read = stored[1]
        try await harness.store.updateConversation(conversation.id) {
            $0.readPosition = ReadPosition(messageID: read.id, timestamp: read.timestamp)
            $0.unreadCount = unreadCount
        }

        let start = await harness.chatService.unreadStart(in: conversation.id)

        #expect(start?.messageID == stored[unreadCount == 1 ? 3 : 2].id)
        #expect(start?.messageCount == (unreadCount == 1 ? 1 : 2))
        await harness.disconnect()
    }

    /// The app and a command can change the count at one moment. Each refresh of the chat would read its whole history.
    @Test func `a count above zero with nothing unread reads no further than the read position`() async throws {
        var stored: [ChatMessage] = []
        let harness = try await connect(with: [contactJID]) { transcripts, conversation in
            stored = try (0 ..< 40).map { try Self.stored("m\($0)", in: conversation, at: String(format: "2026-03-01T09:%02d:00Z", $0)) }
            try stored.append(Self.stored("reply", in: conversation, at: "2026-03-01T10:00:00Z", isOutgoing: true))
            for message in stored {
                await transcripts.addMessage(message)
            }
        }
        let conversation = try chat(with: contactJID, in: harness)
        let read = stored[39]
        try await harness.store.updateConversation(conversation.id) {
            $0.readPosition = ReadPosition(messageID: read.id, timestamp: read.timestamp)
            $0.unreadCount = 1
        }
        let limits = await harness.transcripts.fetchedLimits

        #expect(await harness.chatService.unreadStart(in: conversation.id) == nil)
        #expect(await harness.transcripts.fetchedLimits.count == limits.count + 1)
        await harness.disconnect()
    }

    /// The chat window asks for it before it shows a message, so it would show none until the last one came.
    @Test func `the unread messages' start is told while messages keep arriving`() async throws {
        let harness = try await connect(with: [contactJID]) { transcripts, conversation in
            try await transcripts.addMessage(Self.stored("m1", in: conversation, at: "2026-03-01T10:00:00Z"))
        }
        let conversation = try chat(with: contactJID, in: harness)
        try await harness.store.updateConversation(conversation.id) { $0.unreadCount = 1 }
        var isArriving = true
        // The next one is queued before each ends, so the queue is never empty.
        func arrive() {
            _ = harness.chatService.enqueueOperation(in: conversation.id, accountID: harness.accountID) {
                guard isArriving else { return }
                arrive()
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        arrive()

        let lookUp = Task { await harness.chatService.unreadStart(in: conversation.id)?.messageID }
        let isTold = try await boundedOutcome { _ = await lookUp.value } != nil
        isArriving = false

        try #require(isTold)
        #expect(await lookUp.value == harness.transcripts.messages.first?.id)
        await harness.chatService.finishQueuedOperations()
        await harness.disconnect()
    }

    /// One counted but not among the messages, or the other way round, would put the line at another message.
    @Test func `a message that arrives while the unread messages' start is looked up is left out of it`() async throws {
        let harness = try await connect(with: [contactJID]) { transcripts, conversation in
            try await transcripts.addMessage(Self.stored("m1", in: conversation, at: "2026-03-01T10:00:00Z"))
        }
        let conversation = try chat(with: contactJID, in: harness)
        try await harness.store.updateConversation(conversation.id) { $0.unreadCount = 1 }
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        await harness.transcripts.installFetchMessagesGate(entered: entered, release: release)

        let lookUp = Task { await harness.chatService.unreadStart(in: conversation.id) }
        try #require(try await boundedOutcome { await entered.wait() } != nil)
        let arrival = Task { await harness.chatService.handleEvent(.messageReceived(liveMessage("m2")), accountID: harness.accountID) }
        await leaveTimeForUnwantedWork()
        await release.signal()

        #expect(await lookUp.value?.messageID == harness.transcripts.messages.first?.id)
        #expect(await lookUp.value?.messageCount == 1)
        await arrival.value
        #expect(await harness.chatService.unreadStart(in: conversation.id)?.messageCount == 2)
        await harness.disconnect()
    }
}
