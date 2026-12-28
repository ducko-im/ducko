import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let roomJID = BareJID(localPart: "room", domainPart: "conference.example.com")!
private let omemoPayload = "<encrypted xmlns='urn:xmpp:omemo:2'><header sid='1'/><payload>AAAA</payload></encrypted>"

/// An account and rooms that archive and advertise occupant ids, where a room's features are no longer known once they
/// were asked for, as a rejoin of the room leaves them while it asks again.
@MainActor
private struct RejoiningFeatureSource: DiscoveredFeatureSource {
    let features = FixedFeatureSource.archiving(roomFeatures: [XMPPNamespaces.occupantID])

    func accountInfo(accountID: UUID) async -> ServiceDiscoveryModule.InfoResult? {
        await features.accountInfo(accountID: accountID)
    }

    func roomInfo(_ room: BareJID, accountID: UUID) async -> ServiceDiscoveryModule.InfoResult? {
        await features.roomInfo(room, accountID: accountID)
    }

    func knownAccountInfo(accountID: UUID) -> ServiceDiscoveryModule.InfoResult? {
        features.knownAccountInfo(accountID: accountID)
    }

    func knownRoomInfo(_ room: BareJID, accountID: UUID) -> ServiceDiscoveryModule.InfoResult? {
        nil
    }
}

/// A room's archive is read only when it advertises `urn:xmpp:mam:2` and, where the room advertises occupant ids, once
/// the user's own is known. Each entry is known by the archive's id for it.
@MainActor
struct ChatServiceRoomArchiveTests {
    private func archiveQueries(on transport: MockTransport) async -> [String] {
        await transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }.filter { $0.contains("urn:xmpp:mam:2") }
    }

    @Test
    func `History paging waits for the join while the user's own occupant id is unknown`() async throws {
        let harness = try await ArchiveHarness.connect(ownOccupantID: nil)

        let early = harness.fetchHistory()
        let error = await #expect(throws: ChatService.ChatServiceError.self) { try await early.value }
        guard case .archiveNotReady? = error else {
            Issue.record("Expected archiveNotReady, got \(String(describing: error))")
            return
        }
        #expect(await archiveQueries(on: harness.transport).isEmpty)

        let occupancy = RoomOccupancy(nickname: "alice", occupants: [], subject: nil, ownOccupantID: "occupant-alice")
        await harness.chatService.handleEvent(.roomJoined(room: roomJID, occupancy: occupancy, isNewlyCreated: false), accountID: harness.accountID)
        let fetch = harness.fetchHistory()
        var answered: Set<String> = []
        try await harness.answerNextQuery(with: [.original("m1", serverID: "R1", body: "hello", at: "10:00:00")], complete: true, answered: &answered)

        #expect(try await fetch.value.messages.map(\.body) == ["hello"])
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    // MARK: - Refusals

    /// Joins the room and has it confirm the join by the user's own presence. The harness wires no events, so the
    /// join's event is delivered here.
    private func joinRoomConfirmed(in harness: ArchiveHarness) async throws {
        await harness.transport.answerDiscoInfo(of: roomJID.description)
        let join = Task { @MainActor in
            try await harness.chatService.joinRoomAwaitingEcho(jid: roomJID, nickname: "alice", accountID: harness.accountID)
        }
        _ = try await awaitSent(on: harness.transport) { $0.contains("<presence") && $0.contains("\(roomJID)/alice") }
        await harness.transport.simulateReceive(selfPresence(in: roomJID))
        let muc = try #require(await harness.accountService.client(for: harness.accountID)?.module(ofType: MUCModule.self))
        try await eventually { muc.confirmedNickname(in: roomJID) == "alice" }
        await joinRoom(in: harness)
        try await join.value
    }

    private func markRoomDestroyed(in harness: ArchiveHarness) async throws {
        var room = harness.room
        room.roomDestruction = RoomDestruction(reason: nil, replacement: nil)
        try await harness.store.upsertConversation(room)
    }

    /// The error a history fetch ends with when the room refuses its archive with `refusal`.
    private func fetchError(refusedWith refusal: String, in harness: ArchiveHarness) async throws -> any Error {
        let fetch = harness.fetchHistory()
        var answered: Set<String> = []
        try await harness.refuseNextQuery(with: refusal, answered: &answered)
        return try #require(await #expect(throws: (any Error).self) { try await fetch.value })
    }

    private static let joinRequired = "<error type='auth'><forbidden xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/>"
        + "<text xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'>You must be joined to access the message archive</text></error>"
    private static let noSuchRoom = "<error type='cancel'><item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error>"

    @Test
    func `A room that refuses its archive before the join needs the join, and says why in its own words`() async throws {
        let harness = try await ArchiveHarness.connect()

        let error = try await fetchError(refusedWith: Self.joinRequired, in: harness)

        guard case let ChatService.ChatServiceError.archiveNeedsJoin(refusal) = error else {
            Issue.record("Expected archiveNeedsJoin, got \(error)")
            return
        }
        #expect(refusal.condition == .forbidden)
        #expect(refusal.text == "You must be joined to access the message archive")
        #expect(error.localizedDescription == refusal.localizedDescription)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    @Test
    func `A joined room's refusal of its archive stays the room's error`() async throws {
        let harness = try await ArchiveHarness.connect()
        try await joinRoomConfirmed(in: harness)

        let error = try await fetchError(refusedWith: Self.joinRequired, in: harness)

        #expect((error as? XMPPStanzaError)?.condition == .forbidden)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    /// The address of a destroyed room may no longer exist, and joining creates the room again.
    @Test(arguments: [false, true])
    func `A missing room needs the join only when it is marked destroyed`(isDestroyed: Bool) async throws {
        let harness = try await ArchiveHarness.connect()
        if isDestroyed {
            try await markRoomDestroyed(in: harness)
        }

        let error = try await fetchError(refusedWith: Self.noSuchRoom, in: harness)

        let refusal: XMPPStanzaError? = if case let ChatService.ChatServiceError.archiveNeedsJoin(refusal) = error {
            refusal
        } else {
            nil
        }
        #expect(refusal?.condition == (isDestroyed ? .itemNotFound : nil))
        #expect((error as? XMPPStanzaError)?.condition == (isDestroyed ? nil : .itemNotFound))
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    // MARK: - Reading

    @Test(arguments: [false, true])
    func `An archive that does not advertise mam:2 is not asked`(isRoom: Bool) async throws {
        let harness = try await ArchiveHarness.connect()
        harness.chatService.featureSource = FixedFeatureSource(
            accountFeatures: [XMPPNamespaces.stanzaID], roomFeatures: [XMPPNamespaces.stanzaID, XMPPNamespaces.occupantID]
        )
        let contactJID = try #require(BareJID.parse("bob@example.com"))

        let (messages, hasMore) = try await harness.chatService.fetchServerHistory(
            jid: isRoom ? roomJID : contactJID, accountID: harness.accountID, before: nil, limit: 50
        )

        #expect(messages.isEmpty)
        #expect(!hasMore)
        #expect(await archiveQueries(on: harness.transport).isEmpty)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    @Test
    func `Reading the same range twice adds nothing, though its entry carries no stanza-id`() async throws {
        let harness = try await ArchiveHarness.connect()
        var answered: Set<String> = []

        for _ in 0 ..< 2 {
            let fetch = harness.fetchHistory()
            try await harness.answerNextQuery(with: [RoomEntry(id: "m1", stamp: "10:00:00", body: "hello")], complete: true, answered: &answered)
            _ = try await fetch.value
        }

        let stored = try await harness.storedMessages()
        #expect(stored.map(\.serverID) == ["arch-m1"])
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    enum ArchivedSender: CaseIterable {
        case sameSender, sameNicknameStoredWithoutOccupantID, otherNickname, otherOccupantUnderTheNickname

        /// Whether the stored message is the entry's copy.
        var isSameMessage: Bool {
            switch self {
            case .sameSender, .sameNicknameStoredWithoutOccupantID: true
            case .otherNickname, .otherOccupantUnderTheNickname: false
            }
        }
    }

    /// A room's stanza-ids are not trusted while its features are unknown, so a live message can be stored without one.
    /// Someone who takes the sender's nickname can reuse the message's id, and only the occupant id tells them apart. A
    /// message stored without one is the same sender's under the nickname.
    @Test(arguments: ArchivedSender.allCases, [false, true])
    func `A room message stored without a server id gains the archive's id from the same sender's entry`(
        sender: ArchivedSender, isEncrypted: Bool
    ) async throws {
        let harness = try await ArchiveHarness.connect()
        let storedOccupantID = sender == .sameNicknameStoredWithoutOccupantID ? nil : "occupant-bob"
        await harness.addMessage("m1", serverID: nil, body: "hello", occupantID: storedOccupantID, isEncrypted: isEncrypted)
        var entry = RoomEntry.original("m1", serverID: "R1", body: "hello", at: "10:00:00")
        if isEncrypted {
            entry.payload = omemoPayload
        }
        switch sender {
        case .sameSender, .sameNicknameStoredWithoutOccupantID:
            break
        case .otherNickname:
            entry.nick = "carol"
            entry.occupantID = "occupant-carol"
        case .otherOccupantUnderTheNickname:
            entry.occupantID = "occupant-eve"
        }

        let fetch = harness.fetchHistory()
        var answered: Set<String> = []
        try await harness.answerNextQuery(with: [entry], complete: true, answered: &answered)
        _ = try await fetch.value

        let stored = try await harness.storedMessages()
        #expect(stored.count == (sender.isSameMessage ? 1 : 2))
        #expect(stored.filter { $0.serverID == nil }.map(\.roomSender?.occupantID) == (sender.isSameMessage ? [] : ["occupant-bob"]))
        let archived = try #require(await harness.transcripts.findMessage(serverID: "R1", conversationID: harness.room.id))
        #expect(archived.fromJID == entry.nick)
        #expect(archived.roomSender?.occupantID == (sender.isSameMessage ? storedOccupantID : entry.occupantID))
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    @Test(arguments: [false, true])
    func `The user's own archived message and correction stay theirs when the room's features are cleared during the read`(
        isCatchUp: Bool
    ) async throws {
        let harness = try await ArchiveHarness.connect()
        harness.chatService.featureSource = RejoiningFeatureSource()
        let original = RoomEntry(nick: "alice", occupantID: "occupant-alice", id: "m1", stamp: "10:00:00", body: "hello")
        var correction = RoomEntry.correction("m2", of: "m1", body: "hello again", at: "10:01:00")
        correction.nick = "alice"
        correction.occupantID = "occupant-alice"

        var answered: Set<String> = []
        if isCatchUp {
            let catchUp = try await harness.startCatchUp(answered: &answered)
            try await harness.answerNextQuery(with: [original, correction], complete: true, answered: &answered)
            await catchUp.value
        } else {
            let fetch = harness.fetchHistory()
            try await harness.answerNextQuery(with: [original, correction], complete: true, answered: &answered)
            _ = try await fetch.value
        }

        let stored = try #require(try await harness.storedMessages().first)
        #expect(stored.isOutgoing)
        #expect(stored.roomSender?.occupantID == "occupant-alice")
        #expect(stored.body == "hello again")
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    /// The archive returns an edited message as it was first sent.
    @Test(arguments: [false, true])
    func `The user's own room message whose echo was missed gets the archive's id, not a second row`(isEdited: Bool) async throws {
        let harness = try await ArchiveHarness.connect()
        let ownID = UUID()
        await harness.transcripts.addMessage(ChatMessage(
            id: ownID, conversationID: harness.room.id, stanzaID: "m1", fromJID: roomJID.description, body: "hello",
            timestamp: Date(timeIntervalSince1970: 1_772_272_800), isOutgoing: true, isDelivered: false, isEdited: false, type: "groupchat"
        ))
        if isEdited {
            try await harness.transcripts.appendAmendment(
                TranscriptAmendment(action: .edit, targetMessageID: ownID, body: "hello again"), conversationID: harness.room.id
            )
        }
        let echo = RoomEntry(nick: "alice", occupantID: "occupant-alice", id: "m1", stamp: "10:00:00", body: "hello")

        let fetch = harness.fetchHistory()
        var answered: Set<String> = []
        try await harness.answerNextQuery(with: [echo], complete: true, answered: &answered)
        _ = try await fetch.value

        let stored = try await harness.storedMessages()
        #expect(stored.map(\.id) == [ownID])
        #expect(stored.first?.body == (isEdited ? "hello again" : "hello"))
        #expect(try await harness.transcripts.findMessage(serverID: "arch-m1", conversationID: harness.room.id)?.id == ownID)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    // MARK: - The User's Own Message under a New Occupant ID

    enum OwnCopy: CaseIterable {
        case catchUp, joinHistory
    }

    /// The message this device sent as `m1` and never saw confirmed.
    private func addUnconfirmedMessage(to harness: ArchiveHarness, isEncrypted: Bool = false) async -> UUID {
        let id = UUID()
        await harness.transcripts.addMessage(ChatMessage(
            id: id, conversationID: harness.room.id, stanzaID: "m1", fromJID: roomJID.description, body: "hello",
            timestamp: Date(timeIntervalSince1970: 1_772_272_800), isOutgoing: true, awaitsAcknowledgement: true, isDelivered: false,
            isEdited: false, type: "groupchat", isEncrypted: isEncrypted
        ))
        return id
    }

    /// `m1` as the room returns it from an occupant id it gave the user before.
    private func copy(serverID: String = "R1", body: String = "hello", payload: String = "") -> RoomEntry {
        RoomEntry(nick: "alice", occupantID: "occupant-earlier", id: "m1", serverID: serverID, stamp: "10:00:00", body: body, payload: payload)
    }

    private func catchUp(_ entries: [RoomEntry], in harness: ArchiveHarness) async throws {
        await harness.transport.clearSentBytes()
        var answered: Set<String> = []
        let catchUp = try await harness.startCatchUp(answered: &answered)
        try await harness.answerNextQuery(with: entries, complete: true, answered: &answered)
        await catchUp.value
    }

    /// Has the room confirm the user's join, so what it stamps next is its history.
    private func joinRoom(in harness: ArchiveHarness) async {
        let occupancy = RoomOccupancy(nickname: "alice", occupants: [], subject: nil, ownOccupantID: "occupant-alice")
        await harness.chatService.handleEvent(.roomJoined(room: roomJID, occupancy: occupancy, isNewlyCreated: false), accountID: harness.accountID)
    }

    private func replay(serverID: String? = "R1", in harness: ArchiveHarness) async {
        var message = XMPPMessage(type: .groupchat, to: JID.parse(testJIDString), id: "m1")
        message.from = JID.parse("\(roomJID)/alice")
        message.body = "hello"
        message.element.addChild(DuckoXMPP.XMLElement(
            name: "delay", namespace: XMPPNamespaces.delay, attributes: ["from": roomJID.description, "stamp": "2026-02-28T10:00:00Z"]
        ))
        if let serverID {
            message.element.addChild(DuckoXMPP.XMLElement(
                name: "stanza-id", namespace: XMPPNamespaces.stanzaID, attributes: ["id": serverID, "by": roomJID.description]
            ))
        }
        let author = RoomAuthorIdentity(roomSupportsOccupantIDs: true, occupantID: "occupant-earlier")
        await harness.chatService.handleEvent(.roomMessageReceived(message, author: author), accountID: harness.accountID)
    }

    @Test(arguments: [[OwnCopy.catchUp], [.joinHistory], [.catchUp, .joinHistory], [.joinHistory, .catchUp]])
    func `A copy of the user's unconfirmed message under an earlier occupant id confirms it and adds no row`(copies: [OwnCopy]) async throws {
        let harness = try await ArchiveHarness.connect()
        let ownID = await addUnconfirmedMessage(to: harness)
        await joinRoom(in: harness)

        for origin in copies {
            switch origin {
            case .catchUp: try await catchUp([copy()], in: harness)
            case .joinHistory: await replay(in: harness)
            }
        }

        let stored = try await harness.storedMessages()
        #expect(stored.map(\.id) == [ownID])
        #expect(stored.first?.serverID == "R1")
        #expect(stored.first?.mayNotHaveBeenSent == false)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    /// Nothing else tells such a copy apart from another occupant's.
    @Test func `A replayed copy without a trusted stanza-id confirms nothing and is stored as received`() async throws {
        let harness = try await ArchiveHarness.connect()
        let ownID = await addUnconfirmedMessage(to: harness)
        await joinRoom(in: harness)

        await replay(serverID: nil, in: harness)

        let stored = try await harness.storedMessages()
        #expect(stored.count == 2)
        #expect(stored.first { $0.id == ownID }?.mayNotHaveBeenSent == true)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    /// The message confirms once, so whoever reuses its id and text afterwards is someone else.
    @Test(arguments: [false, true])
    func `A second copy under the same id is stored as the other occupant's`(atOnce: Bool) async throws {
        let harness = try await ArchiveHarness.connect()
        let ownID = await addUnconfirmedMessage(to: harness)
        await joinRoom(in: harness)

        if atOnce {
            async let first: Void = replay(in: harness)
            async let second: Void = replay(serverID: "R2", in: harness)
            _ = await (first, second)
        } else {
            try await catchUp([copy(), copy(serverID: "R2")], in: harness)
        }

        let stored = try await harness.storedMessages()
        #expect(stored.count == 2)
        #expect(stored.first { $0.id == ownID }?.serverID != nil)
        #expect(stored.first { $0.id != ownID }?.isOutgoing == false)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    @Test func `An entry with the unconfirmed message's id but another text is stored as received`() async throws {
        let harness = try await ArchiveHarness.connect()
        let ownID = await addUnconfirmedMessage(to: harness)

        try await catchUp([copy(body: "something else")], in: harness)

        let stored = try await harness.storedMessages()
        #expect(stored.count == 2)
        #expect(stored.first { $0.id == ownID }?.serverID == nil)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    /// The sending device never encrypts for itself, so what this device could read came from someone else.
    @Test(arguments: [false, true])
    func `An encrypted copy confirms the user's message only when this device could not read it`(isReadable: Bool) async throws {
        let harness = try await ArchiveHarness.connect()
        let ownID = await addUnconfirmedMessage(to: harness, isEncrypted: true)
        let accountJID = try #require(BareJID.parse(testJIDString))
        var stanza = XMPPMessage(type: .groupchat, to: JID.parse(testJIDString), id: "m1")
        stanza.from = JID.parse("\(roomJID)/alice")
        var encrypted = DuckoXMPP.XMLElement(name: "encrypted", namespace: XMPPNamespaces.omemo)
        encrypted.addChild(DuckoXMPP.XMLElement(name: "payload"))
        stanza.element.addChild(encrypted)
        let entry = ArchivedMessage(messageID: "R1", forwarded: ForwardedMessage(message: stanza, timestamp: "2026-02-28T10:00:00Z"))
        var read = await harness.chatService.archiveRead(
            of: harness.room, roomSupportsOccupantIDs: true, isCatchUp: true, countsSince: nil, accountID: harness.accountID
        )
        read.decrypted["R1"] = EncryptedContent(encryptedOutcome(of: stanza, body: isReadable ? "hello" : nil, reason: .notForThisDevice))

        _ = try await harness.chatService.storeArchivedEntry(entry, in: harness.room, read: read, accountJID: accountJID, accountID: harness.accountID)

        let stored = try await harness.storedMessages()
        #expect(stored.count == (isReadable ? 2 : 1))
        #expect(stored.first { $0.id == ownID }?.serverID == (isReadable ? nil : "R1"))
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    /// Confirming tells only that the room has the message.
    @Test func `A correction under the earlier occupant id is refused after its message was confirmed`() async throws {
        let harness = try await ArchiveHarness.connect()
        _ = await addUnconfirmedMessage(to: harness)
        var correction = RoomEntry.correction("m2", of: "m1", body: "changed", at: "10:01:00")
        correction.nick = "alice"
        correction.occupantID = "occupant-earlier"

        try await catchUp([copy(), correction], in: harness)

        #expect(try await harness.storedMessages().map(\.body) == ["hello"])
        await harness.accountService.disconnect(accountID: harness.accountID)
    }
}
