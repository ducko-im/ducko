import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let account = BareJID.parse(testJIDString)!
private let contact = BareJID(localPart: "bob", domainPart: "example.org")!
private let roomJID = BareJID(localPart: "room", domainPart: "conference.example.com")!

private extension RoomEntry {
    static func reaction(_ emojis: [String], id: String, at stamp: String, nick: String = "bob", occupantID: String = "occupant-bob", besides: String = "") -> RoomEntry {
        RoomEntry(
            nick: nick, occupantID: occupantID, id: id, stamp: stamp, payload: MessageReactions(to: "R1", emojis: emojis).element.xmlString + besides
        )
    }
}

/// Reactions read from the archives, at catch-up and while a chat's older messages are read.
@MainActor
struct ChatServiceArchivedReactionTests {
    // MARK: - Reading a Room Back

    private let original = RoomEntry.original("m1", serverID: "R1", body: "Lunch?", at: "10:00:00")

    /// Reads the room's older messages from `pages`, newest page first. The archive goes on before the last one unless it
    /// `isComplete`. Returns nil when the read asks for more than that.
    private func readBack(_ pages: [[RoomEntry]], isComplete: Bool = true, in harness: ArchiveHarness) async throws -> [ChatMessage]? {
        await harness.transport.clearSentBytes()
        let fetch = harness.fetchHistory()
        var answered: Set<String> = []
        for (index, page) in pages.enumerated() {
            try await harness.answerNextQuery(with: page, complete: isComplete && index == pages.count - 1, answered: &answered)
        }
        return try await boundedResult(of: fetch)?.get().messages
    }

    @Test(arguments: [false, true])
    func `a reaction read with its message or a page before it applies at its own time`(isSamePage: Bool) async throws {
        let harness = try await ArchiveHarness.connect()
        let reaction = RoomEntry.reaction(["👍"], id: "x1", at: "10:01:00")

        let read = try await readBack(isSamePage ? [[reaction, original]] : [[reaction], [original]], in: harness)

        let message = try #require(read?.first)
        #expect(read?.count == 1)
        #expect(message.reactions == [MessageReaction(
            reactor: Reactor(isOwn: false, address: "bob", identity: RoomSenderIdentity(occupantID: "occupant-bob")), emojis: ["👍"],
            timestamp: Date(timeIntervalSince1970: 1_772_272_860), stanzaID: "x1"
        )])
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    /// An occupant can hold the user's nickname while the user is away.
    @Test(arguments: [("occupant-alice", true), ("occupant-eve", false)])
    func `an archived reaction under the user's nickname is theirs only by the occupant id`(occupantID: String, isOwn: Bool) async throws {
        let harness = try await ArchiveHarness.connect()

        let read = try await readBack([[original, .reaction(["👍"], id: "x1", at: "10:01:00", nick: "alice", occupantID: occupantID)]], in: harness)

        #expect(read?.first?.reactions.map(\.reactor.isOwn) == [isOwn])
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    /// Without occupant ids, the user's nickname tells an archived message apart as theirs, and never a reaction.
    @Test func `an ignored reaction, also one under the user's nickname, has no further page read`() async throws {
        let harness = try await ArchiveHarness.connect()
        harness.chatService.featureSource = FixedFeatureSource.archiving()

        let read = try await readBack([[original, .reaction(["👍"], id: "x1", at: "10:01:00", nick: "alice")]], isComplete: false, in: harness)

        #expect(read?.map(\.body) == ["Lunch?"])
        #expect(read?.first?.reactions.isEmpty == true)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    @Test(arguments: [["👍"], []])
    func `an archived reaction older than its sender's newest reaction or removal is stale`(newest: [String]) async throws {
        let harness = try await ArchiveHarness.connect()

        _ = try await readBack([[original, .reaction(newest, id: "x2", at: "10:02:00")]], in: harness)

        _ = try await readBack([[.reaction(["😂"], id: "x1", at: "10:01:00")]], in: harness)
        #expect(try await harness.storedMessages().first?.reactions.map(\.emojis) == [newest])
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    @Test func `an archived reaction newer than the stored one replaces it at its own time`() async throws {
        let harness = try await ArchiveHarness.connect()
        _ = try await readBack([[original, .reaction(["👍"], id: "x1", at: "10:01:00")]], in: harness)

        _ = try await readBack([[.reaction(["😂"], id: "x2", at: "10:02:00")]], in: harness)

        let reaction = try #require(try await harness.storedMessages().first?.reactions.first)
        #expect(reaction.emojis == ["😂"])
        #expect(reaction.timestamp == Date(timeIntervalSince1970: 1_772_272_920))
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    /// The room can give a copy an id of its own, and its clock differs from the Mac's.
    @Test func `the archive's copy of the stored reaction, known by its origin-id, changes nothing`() async throws {
        let harness = try await ArchiveHarness.connect()
        let originID = "<origin-id xmlns='urn:xmpp:sid:0' id='o1'/>"
        _ = try await readBack([[original, .reaction(["👍"], id: "o1", at: "10:01:00")]], in: harness)

        _ = try await readBack([[.reaction(["👍"], id: "rewritten", at: "10:01:30", besides: originID)]], in: harness)

        #expect(await harness.transcripts.amendments.count == 1)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    /// Transcripts keep whole seconds, so what is read back is a fraction older than the archive's copy.
    @Test(arguments: [(["👍"], 1), (["😂"], 2)])
    func `an archived reaction of the stored one's second applies only with another set`(emojis: [String], writes: Int) async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await ArchiveHarness.connect()
            let transcripts = FileTranscriptStore(baseDirectory: directory)
            let chatService = ChatService(store: harness.chatService.store, transcripts: transcripts, filterPipeline: MessageFilterPipeline())
            chatService.setAccountService(harness.accountService)
            chatService.featureSource = harness.chatService.featureSource
            try await transcripts.appendMessage(ChatMessage(
                id: UUID(), conversationID: harness.room.id, stanzaID: "m1", serverID: "R1", fromJID: "bob", body: "Lunch?",
                timestamp: Date(timeIntervalSince1970: 1_772_272_800), isOutgoing: false, isDelivered: false, isEdited: false, type: "groupchat"
            ))
            let time = Date(timeIntervalSince1970: 1_772_272_860.6)
            var amendedCount = 0
            for set in [["👍"], emojis] {
                let message = reactionMessage(set, to: "R1", from: "\(roomJID)/bob", type: .groupchat, id: nil)
                let author = RoomAuthorIdentity(roomSupportsOccupantIDs: true, occupantID: "occupant-bob")
                let amendment = try #require(MessageAmendment(
                    message, timestamp: time, delayedTime: time, roomAuthor: author, in: harness.room, isDecrypted: false
                ))
                amendedCount += await chatService.applyArchivedAmendments([amendment], in: harness.room, accountID: harness.accountID).amendedIDs.count
            }

            #expect(amendedCount == writes)
            #expect(try await transcripts.fetchMessages(for: harness.room.id, before: nil, limit: 1).first?.reactions.map(\.emojis) == [emojis])
            await harness.accountService.disconnect(accountID: harness.accountID)
        }
    }

    // MARK: - Catching Up

    /// A harness with a stored message `m1` in the 1:1 chat with `contact`, or in the private chat with `nickname`.
    private func connect(nickname: String? = nil) async throws -> (harness: CatchUpHarness, conversationID: UUID) {
        let conversationID = UUID()
        let harness = try await CatchUpHarness.connect { store, transcripts, accountID in
            await store.addConversation(Conversation(
                id: conversationID, accountID: accountID, jid: nickname == nil ? contact : roomJID, type: .chat, isMuted: false,
                lastMessageDate: Date(timeIntervalSince1970: 1_772_272_800), unreadCount: 0, occupantNickname: nickname, createdAt: Date()
            ))
            await transcripts.addMessage(ChatMessage(
                id: UUID(), conversationID: conversationID, stanzaID: "m1", fromJID: nickname ?? contact.description, body: "Lunch?",
                timestamp: Date(timeIntervalSince1970: 1_772_272_800), isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
            ))
        }
        harness.chatService.featureSource = FixedFeatureSource.archiving(roomFeatures: [XMPPNamespaces.occupantID])
        return (harness, conversationID)
    }

    private func entry(_ message: XMPPMessage, archiveID: String, at time: String = "10:01:00") -> ArchiveEntry {
        ArchiveEntry(archiveID: archiveID, message: message.element.xmlString, stamp: "2026-03-01T\(time)Z")
    }

    private func reactions(_ harness: CatchUpHarness, in conversationID: UUID, stanzaID: String = "m1") async throws -> [MessageReaction] {
        try #require(try await harness.transcripts.findMessage(stanzaID: stanzaID, conversationID: conversationID)).reactions
    }

    @Test func `catch-up applies a reaction to a stored message, and one read before its message once that is stored`() async throws {
        let (harness, conversationID) = try await connect()
        let early = reactionMessage(["😂"], to: "m2", from: "\(contact)/desktop", id: "x2")
        var message = XMPPMessage(type: .chat, to: .bare(account), id: "m2")
        message.from = .bare(contact)
        message.body = "Or dinner?"

        _ = try await harness.catchUp(pages: [
            [entry(reactionMessage(["👍"], to: "m1", from: "\(contact)/desktop"), archiveID: "A1"), entry(early, archiveID: "A2")],
            [entry(message, archiveID: "A3")]
        ])

        #expect(try await reactions(harness, in: conversationID).map(\.emojis) == [["👍"]])
        #expect(try await reactions(harness, in: conversationID, stanzaID: "m2").map(\.emojis) == [["😂"]])
        #expect(await harness.transcripts.messages.count == 2)
        let chat = try #require(try await harness.store.fetchConversations(for: harness.accountID).first)
        #expect(chat.unreadCount == 0)
        #expect(chat.lastMessagePreview == "Or dinner?")
        await harness.disconnect()
    }

    @Test func `the user's reaction in a private chat from another device is theirs in the archive, and an occupant's is told by the occupant id`() async throws {
        let (harness, conversationID) = try await connect(nickname: "carol")
        let occupant = DuckoXMPP.XMLElement(name: "occupant-id", namespace: XMPPNamespaces.occupantID, attributes: ["id": "occupant-carol"])

        _ = try await harness.catchUp(pages: [[
            entry(reactionMessage(["👍"], to: "m1", from: "\(account)/phone", at: "\(roomJID)/carol"), archiveID: "A1"),
            entry(reactionMessage(["❤️"], to: "m1", from: "\(roomJID)/carol", besides: [occupant]), archiveID: "A2"),
            entry(reactionMessage(["😂"], to: "m1", from: "\(roomJID)/carol"), archiveID: "A3")
        ]])

        let stored = try await reactions(harness, in: conversationID)
        #expect(stored.map(\.reactor) == [
            Reactor(isOwn: true, address: account.description),
            Reactor(isOwn: false, address: "carol", identity: RoomSenderIdentity(occupantID: "occupant-carol"))
        ])
        #expect(stored.map(\.emojis) == [["👍"], ["❤️"]])
        await harness.disconnect()
    }

    @Test func `catch-up makes no chat for a reaction`() async throws {
        let (harness, conversationID) = try await connect()

        _ = try await harness.catchUp(pages: [[entry(reactionMessage(["👍"], to: "m1", from: "eve@example.net/desktop"), archiveID: "A1")]])

        #expect(try await harness.store.fetchConversations(for: harness.accountID).map(\.id) == [conversationID])
        await harness.disconnect()
    }

    /// `DirectArrival` tells of the server having held a message only while catch-up is still to run.
    @Test(arguments: [false, true])
    func `a reaction the server held is stale beside a newer one, before and after catch-up`(isCaughtUp: Bool) async throws {
        let (harness, conversationID) = try await connect()
        harness.chatService.startSession(accountID: harness.accountID)
        if isCaughtUp {
            _ = try await harness.catchUp(pages: [[]])
        }
        try #require(harness.chatService.isCatchingUp(on: .account, accountID: harness.accountID) == !isCaughtUp)
        await harness.chatService.handleEvent(reactionEvent(reactionMessage(["👍"], to: "m1", from: "\(contact)/desktop")), accountID: harness.accountID)
        let delay = DuckoXMPP.XMLElement(
            name: "delay", namespace: XMPPNamespaces.delay, attributes: ["from": "example.com", "stamp": "2026-03-01T10:00:00Z"]
        )

        let held = reactionMessage(["😂"], to: "m1", from: "\(contact)/desktop", id: "x2", besides: [delay])
        await harness.chatService.handleEvent(reactionEvent(held), accountID: harness.accountID)

        #expect(try await reactions(harness, in: conversationID).map(\.emojis) == [["👍"]])
        await harness.disconnect()
    }
}
