import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let accountJID = "alice@example.com"
private let contactJID = BareJID(localPart: "contact", domainPart: "example.com")!
private let strangerJID = BareJID(localPart: "stranger", domainPart: "example.org")!
private let roomJID = BareJID(localPart: "room", domainPart: "conference.example.com")!
private let otherRoomJID = BareJID(localPart: "other", domainPart: "conference.example.com")!
private let omemoPayload = "<encrypted xmlns='urn:xmpp:omemo:2'><header sid='1'/><payload>AAAA</payload></encrypted>"

private func date(_ stamp: String) -> Date {
    guard let date = Date(xmppTimestamp: stamp) else { preconditionFailure("\(stamp) is a timestamp") }
    return date
}

/// When the account was added, before every entry but the ones that say otherwise.
private let accountCreatedAt = date("2026-02-01T00:00:00Z")

/// What `sender` wrote, known to the archive as `arch-<id>`.
private func entry(_ id: String, from sender: BareJID = contactJID, at stamp: String = "2026-03-01T10:00:00Z", _ content: String? = nil) -> ArchiveEntry {
    ArchiveEntry(
        archiveID: "arch-\(id)",
        message: "<message from='\(sender)/phone' to='\(accountJID)/ducko' type='chat' id='\(id)'>\(content ?? "<body>\(id)</body>")</message>",
        stamp: stamp
    )
}

private func live(_ id: String, from sender: BareJID = contactJID) -> XMPPMessage {
    var message = XMPPMessage(type: .chat, to: JID.parse(accountJID), id: id)
    message.from = JID.parse("\(sender)/phone")
    message.body = id
    message.element.addChild(DuckoXMPP.XMLElement(
        name: "stanza-id", namespace: XMPPNamespaces.stanzaID, attributes: ["id": "arch-\(id)", "by": accountJID]
    ))
    return message
}

private func chat(with jid: BareJID, accountID: UUID, lastMessageAt stamp: String? = nil, type: Conversation.ConversationType = .chat) -> Conversation {
    Conversation(
        id: UUID(), accountID: accountID, jid: jid, type: type, isMuted: false, lastMessageDate: stamp.map(date), unreadCount: 0,
        createdAt: accountCreatedAt
    )
}

/// Holds the first body it filters until `release` is signaled, signaling `entered` once it is held.
private actor HoldingFilter: MessageFilter {
    nonisolated let priority = 0
    let entered = AsyncSemaphore()
    let release = AsyncSemaphore()
    private var holds = true

    func filter(_ content: MessageContent, direction _: FilterDirection, context _: FilterContext) async -> MessageContent {
        if holds {
            holds = false
            await entered.signal()
            await release.wait()
        }
        return content
    }
}

/// Catch-up counts what the user missed, quietly, and stores each message once however its copies arrive.
@MainActor
struct ChatServiceMissedMessageTests {
    private func connect(
        filters: [any MessageFilter] = [], modules: [any XMPPModule] = [MAMModule()],
        seed: (_ store: MockPersistenceStore, _ transcripts: MockTranscriptStore, _ accountID: UUID) async throws -> Void = { _, _, _ in }
    ) async throws -> CatchUpHarness {
        try await CatchUpHarness.connect(modules: modules, accountCreatedAt: accountCreatedAt, filters: filters, seed: seed)
    }

    private func unreadCount(_ harness: CatchUpHarness, with jid: BareJID = contactJID) async throws -> Int? {
        try await harness.store.fetchConversations(for: harness.accountID).first { $0.jid == jid && $0.occupantNickname == nil }?.unreadCount
    }

    private func publishedUnreadCount(_ harness: CatchUpHarness, with jid: BareJID = contactJID) -> Int? {
        harness.chatService.openConversations.first { $0.jid == jid && $0.occupantNickname == nil }?.unreadCount
    }

    // MARK: - Counting

    @Test func `missed messages count without drawing attention, and reading the page again leaves the count`() async throws {
        let harness = try await connect { store, _, accountID in
            try await store.upsertConversation(chat(with: contactJID, accountID: accountID, lastMessageAt: "2026-03-01T09:00:00Z"))
        }
        var notified = 0
        harness.chatService.onIncomingMessage = { _, _ in notified += 1 }
        let page = [entry("m1"), entry("m2", at: "2026-03-01T10:01:00Z")]

        _ = try await harness.catchUp(pages: [page])
        #expect(publishedUnreadCount(harness) == 2)
        await harness.chatService.captureCatchUpStart(accountID: harness.accountID)
        _ = try await harness.catchUp(pages: [page])

        #expect(try await unreadCount(harness) == 2)
        #expect(await harness.transcripts.messages.count == 2)
        #expect(notified == 0)
        await harness.disconnect()
    }

    @Test func `an account that stored nothing counts what came since it was added, and none of its history`() async throws {
        let harness = try await connect()

        _ = try await harness.catchUp(pages: [[
            entry("old", at: "2026-01-15T10:00:00Z"), entry("same second", at: "2026-02-01T00:00:00Z"), entry("missed")
        ]])

        #expect(await harness.transcripts.messages.count == 3)
        #expect(try await unreadCount(harness) == 1)
        await harness.disconnect()
    }

    /// An import can leave a chat whose last message is years older than the account here.
    @Test func `what lies between an imported chat and the account's adding is history`() async throws {
        let harness = try await connect { store, _, accountID in
            try await store.upsertConversation(chat(with: contactJID, accountID: accountID, lastMessageAt: "2010-01-01T00:00:00Z"))
        }

        _ = try await harness.catchUp(pages: [[entry("old", at: "2015-06-01T10:00:00Z"), entry("missed")]])

        #expect(try await unreadCount(harness) == 1)
        await harness.disconnect()
    }

    @Test func `a message sent before the read position is not counted`() async throws {
        let harness = try await connect { store, _, accountID in
            var conversation = chat(with: contactJID, accountID: accountID, lastMessageAt: "2026-03-01T09:00:00Z")
            conversation.readPosition = ReadPosition(messageID: UUID(), timestamp: date("2026-03-01T10:00:30Z"))
            try await store.upsertConversation(conversation)
        }

        _ = try await harness.catchUp(pages: [[entry("read"), entry("missed", at: "2026-03-01T10:01:00Z")]])

        #expect(try await unreadCount(harness) == 1)
        await harness.disconnect()
    }

    /// Timestamps are stored to the second, so catch-up starts in the last stored message's own.
    @Test func `a message missed in the same second as the last stored one counts`() async throws {
        let harness = try await connect { store, _, accountID in
            var conversation = chat(with: contactJID, accountID: accountID, lastMessageAt: "2026-03-01T09:00:00Z")
            conversation.readPosition = ReadPosition(messageID: UUID(), timestamp: date("2026-03-01T09:00:00Z"))
            try await store.upsertConversation(conversation)
        }

        _ = try await harness.catchUp(pages: [[entry("missed", at: "2026-03-01T09:00:00Z")]])

        #expect(try await unreadCount(harness) == 1)
        await harness.disconnect()
    }

    /// Seconds from the read position. A message counts there too, unless it is the one read last.
    @Test(arguments: [(-1.0, false), (0.0, true), (0.9, true), (1.0, true)])
    func `a received message counts from the read position's second on`(offset: TimeInterval, counts: Bool) {
        var conversation = chat(with: contactJID, accountID: UUID())
        var message = ChatMessage(
            id: UUID(), conversationID: conversation.id, fromJID: contactJID.description, body: "hi",
            timestamp: date("2026-03-01T10:00:00Z").addingTimeInterval(offset), isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
        )
        conversation.readPosition = ReadPosition(messageID: UUID(), timestamp: date("2026-03-01T10:00:00Z"))
        #expect(conversation.countsAsUnread(message) == counts)

        message.isOutgoing = true
        #expect(!conversation.countsAsUnread(message))
        message.isOutgoing = false
        conversation.readPosition = ReadPosition(messageID: message.id, timestamp: message.timestamp)
        #expect(!conversation.countsAsUnread(message))
    }

    /// `ducko history --server` reads the older messages before catch-up gets to them.
    @Test func `a missed message stored by an older-history read counts once`() async throws {
        let harness = try await connect { store, _, accountID in
            try await store.upsertConversation(chat(with: contactJID, accountID: accountID, lastMessageAt: "2026-03-01T09:00:00Z"))
        }
        var answered: Set<String> = []
        let fetch = Task {
            try await harness.chatService.fetchServerHistory(jid: contactJID, accountID: harness.accountID, before: nil, limit: 50)
        }
        try await harness.answerNextQuery(with: [entry("old", at: "2026-03-01T08:00:00Z"), entry("missed")], answered: &answered)
        _ = try await fetch.value
        #expect(try await unreadCount(harness) == 1)
        // Catch-up will find it stored, and publishes nothing then.
        #expect(publishedUnreadCount(harness) == 1)

        _ = try await harness.catchUp(pages: [[entry("missed")]])
        #expect(try await unreadCount(harness) == 1)
        #expect(publishedUnreadCount(harness) == 1)

        // Once catch-up ended, older history is no longer missed.
        let later = Task {
            try await harness.chatService.fetchServerHistory(jid: contactJID, accountID: harness.accountID, before: nil, limit: 50)
        }
        answered = []
        await harness.transport.clearSentBytes()
        try await harness.answerNextQuery(with: [entry("late", at: "2026-03-01T09:30:00Z")], answered: &answered)
        _ = try await later.value
        #expect(try await unreadCount(harness) == 1)
        await harness.disconnect()
    }

    /// The page stores nothing new, and the badge would otherwise keep a message that is gone.
    @Test func `a catch-up that reads only a retraction publishes the lower count`() async throws {
        let harness = try await connect { store, transcripts, accountID in
            var conversation = chat(with: contactJID, accountID: accountID, lastMessageAt: "2026-03-01T09:00:00Z")
            conversation.unreadCount = 1
            try await store.upsertConversation(conversation)
            await transcripts.addMessage(ChatMessage(
                id: UUID(), conversationID: conversation.id, stanzaID: "m1", fromJID: contactJID.description, body: "oops",
                timestamp: date("2026-03-01T09:00:00Z"), isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
            ))
        }
        try await harness.chatService.loadConversations(for: harness.accountID)
        #expect(publishedUnreadCount(harness) == 1)

        _ = try await harness.catchUp(pages: [[entry("r1", "<retract xmlns='urn:xmpp:message-retract:1' id='m1'/>")]])

        #expect(publishedUnreadCount(harness) == 0)
        await harness.disconnect()
    }

    /// The archive can list the retraction ahead of its message. The retraction is then tried again at the end.
    @Test(arguments: [false, true])
    func `a missed message that was retracted meanwhile does not count`(retractionComesFirst: Bool) async throws {
        let harness = try await connect { store, _, accountID in
            try await store.upsertConversation(chat(with: contactJID, accountID: accountID, lastMessageAt: "2026-03-01T09:00:00Z"))
        }
        let retraction = entry("r1", at: "2026-03-01T10:02:00Z", "<retract xmlns='urn:xmpp:message-retract:1' id='m1'/>")
        let messages = [entry("m1"), entry("m2", at: "2026-03-01T10:01:00Z")]

        _ = try await harness.catchUp(pages: [retractionComesFirst ? [retraction] + messages : messages + [retraction]])

        #expect(publishedUnreadCount(harness) == 1)
        await harness.disconnect()
    }

    @Test func `a page that fails after another still publishes what that one counted`() async throws {
        let harness = try await connect { store, _, accountID in
            try await store.upsertConversation(chat(with: contactJID, accountID: accountID, lastMessageAt: "2026-03-01T09:00:00Z"))
        }
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        try await harness.answerNextQuery(with: [entry("m1")], complete: false, answered: &answered)
        let query = try await nextArchiveQuery(on: harness.transport, answered: &answered)
        await harness.transport.simulateReceive(
            "<iq type='error' id='\(query.iqID)'><error type='cancel'><service-unavailable xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
        )
        try await CatchUpHarness.drain(tasks)

        #expect(publishedUnreadCount(harness) == 1)
        await harness.disconnect()
    }

    @Test func `a message missed in the chat in view is unread until the chat is looked at again`() async throws {
        let harness = try await connect { store, _, accountID in
            try await store.upsertConversation(chat(with: contactJID, accountID: accountID, lastMessageAt: "2026-03-01T09:00:00Z"))
        }
        try await harness.chatService.loadConversations(for: harness.accountID)
        let conversation = try #require(harness.chatService.openConversations.first)
        await harness.chatService.selectConversation(conversation.id, accountID: harness.accountID)

        _ = try await harness.catchUp(pages: [[entry("m1")]])
        #expect(publishedUnreadCount(harness) == 1)
        #expect(await harness.chatService.unreadStart(in: conversation.id)?.messageID == harness.transcripts.messages.first?.id)

        await harness.chatService.selectConversation(conversation.id, accountID: harness.accountID)
        await harness.chatService.finishQueuedOperations()
        let stored = try #require(try await harness.store.fetchConversations(for: harness.accountID).first)
        #expect(stored.unreadCount == 0)
        #expect(await harness.chatService.unreadStart(in: conversation.id) == nil)
        #expect(await stored.readPosition?.messageID == harness.transcripts.messages.first?.id)
        await harness.disconnect()
    }

    /// The server also delivers what it held for the user live, and one that shows before the ones ahead of it leaves a gap.
    @Test func `the chat window shows what catch-up stored all at once, when it ended`() async throws {
        let harness = try await connect { store, _, accountID in
            try await store.upsertConversation(chat(with: contactJID, accountID: accountID, lastMessageAt: "2026-03-01T09:00:00Z"))
        }
        try await harness.chatService.loadConversations(for: harness.accountID)
        let conversation = try #require(harness.chatService.openConversations.first)
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        try await harness.answerNextQuery(with: [entry("m1")], complete: false, answered: &answered)
        try await eventually { await harness.transcripts.messages.count == 1 }

        await harness.chatService.handleEvent(.messageReceived(live("now")), accountID: harness.accountID)
        func shown(limit: Int = 50) async throws -> [String?] {
            try await harness.chatService.fetchShownMessages(for: conversation.id, before: nil, limit: limit).map(\.stanzaID)
        }
        #expect(try await shown().isEmpty)
        #expect(try await harness.chatService.fetchMessageHistory(for: conversation.id, before: nil, limit: 50).map(\.stanzaID) == ["m1", "now"])
        let revision = harness.chatService.messagesRevisions[conversation.id]
        let ended = Task { await harness.chatService.finishCatchUp(of: conversation) }
        try await harness.answerNextQuery(with: [entry("m2", at: "2026-03-01T10:01:00Z")], answered: &answered)
        try await CatchUpHarness.drain(tasks)

        try #require(try await boundedOutcome { _ = await ended.value } != nil)
        #expect(await ended.value)
        #expect(try await shown() == ["m1", "m2", "now"])
        #expect(try await shown(limit: 1) == ["now"])
        #expect(await harness.chatService.unreadStart(in: conversation.id)?.messageCount == 3)
        // The chat window takes both up at once.
        #expect(harness.chatService.messagesRevisions[conversation.id] == (revision ?? 0) + 1)
        await harness.disconnect()
    }

    /// The chat stays the active one through a dropped connection.
    @Test func `a live message in the chat in view does not read the missed ones that wait to be shown`() async throws {
        let harness = try await connect { store, _, accountID in
            try await store.upsertConversation(chat(with: contactJID, accountID: accountID, lastMessageAt: "2026-03-01T09:00:00Z"))
        }
        try await harness.chatService.loadConversations(for: harness.accountID)
        let conversation = try #require(harness.chatService.openConversations.first)
        await harness.chatService.selectConversation(conversation.id, accountID: harness.accountID)
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        try await harness.answerNextQuery(with: [entry("m1")], complete: false, answered: &answered)
        try await eventually { await harness.transcripts.messages.count == 1 }

        await harness.chatService.handleEvent(.messageReceived(live("now")), accountID: harness.accountID)
        try await harness.answerNextQuery(with: [], answered: &answered)
        try await CatchUpHarness.drain(tasks)

        #expect(publishedUnreadCount(harness) == 2)
        #expect(await harness.chatService.unreadStart(in: conversation.id)?.messageID == harness.transcripts.messages.first { $0.stanzaID == "m1" }?.id)
        // Nothing waits any more, so the next one is seen.
        await harness.chatService.handleEvent(.messageReceived(live("next")), accountID: harness.accountID)
        #expect(try await unreadCount(harness) == 0)
        await harness.disconnect()
    }

    /// A room's server can take its time, or never finish.
    @Test func `the missed messages of a chat show and count while a room's archive is still read`() async throws {
        let harness = try await connect { store, _, accountID in
            try await store.upsertConversation(chat(with: contactJID, accountID: accountID, lastMessageAt: "2026-03-01T09:00:00Z"))
            try await store.upsertConversation(chat(with: roomJID, accountID: accountID, type: .groupchat))
        }
        try await harness.chatService.loadConversations(for: harness.accountID)
        let conversation = try #require(harness.chatService.openConversations.first { $0.type == .chat })
        let room = try #require(harness.chatService.openConversations.first { $0.type == .groupchat })
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        try await harness.answerNextQuery(with: [entry("m1")], answered: &answered)
        let query = try await nextArchiveQuery(on: harness.transport, answered: &answered)

        try #require(try await boundedOutcome { _ = await harness.chatService.finishCatchUp(of: conversation) } != nil)
        #expect(publishedUnreadCount(harness) == 1)
        #expect(try await harness.chatService.fetchShownMessages(for: conversation.id, before: nil, limit: 50).map(\.stanzaID) == ["m1"])

        let roomEnded = Task { await harness.chatService.finishCatchUp(of: room) }
        #expect(!harness.chatService.hasCatchUpEnded(accountID: harness.accountID))
        await harness.transport.simulateReceive(
            "<iq type='result' id='\(query.iqID)' from='\(roomJID)'><fin xmlns='urn:xmpp:mam:2' complete='true'/></iq>"
        )
        try await CatchUpHarness.drain(tasks)
        try #require(try await boundedOutcome { _ = await roomEnded.value } != nil)
        #expect(await roomEnded.value)
        #expect(harness.chatService.hasCatchUpEnded(accountID: harness.accountID))
        await harness.disconnect()
    }

    @Test func `a room read once its join confirms does not end the catch-up still running`() async throws {
        let harness = try await connect { store, _, accountID in
            try await store.upsertConversation(chat(with: roomJID, accountID: accountID, type: .groupchat))
            var other = chat(with: otherRoomJID, accountID: accountID, type: .groupchat)
            other.roomOccupantID = "occupant-alice"
            try await store.upsertConversation(other)
        }
        harness.chatService.featureSource = FixedFeatureSource.archiving(roomFeatures: [XMPPNamespaces.occupantID])
        try await harness.chatService.loadConversations(for: harness.accountID)
        let other = try #require(harness.chatService.openConversations.first { $0.jid == otherRoomJID })
        var endings = 0
        harness.chatService.onCatchUpEnded = { _ in endings += 1 }
        func finish(_ query: ArchiveQuery, of room: BareJID) async {
            await harness.transport.simulateReceive(
                "<iq type='result' id='\(query.iqID)' from='\(room)'><fin xmlns='urn:xmpp:mam:2' complete='true'/></iq>"
            )
        }
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        try await harness.answerNextQuery(with: [], answered: &answered)
        let otherQuery = try await nextArchiveQuery(on: harness.transport, answered: &answered)
        try #require(otherQuery.iq.contains("to=\"\(otherRoomJID)\""))

        let joinTasks = await harness.confirmJoin()
        try await finish(nextArchiveQuery(on: harness.transport, answered: &answered), of: roomJID)
        try await CatchUpHarness.drain(joinTasks)

        #expect(!harness.chatService.hasCatchUpEnded(accountID: harness.accountID))
        #expect(!harness.chatService.isReadToEnd(archiveOf: other))
        #expect(endings == 0)
        await finish(otherQuery, of: otherRoomJID)
        try await CatchUpHarness.drain(tasks)
        #expect(harness.chatService.isReadToEnd(archiveOf: other))
        #expect(endings == 1)
        await harness.disconnect()
    }

    @Test func `the end of catch-up is not waited for once the connection ended`() async throws {
        let harness = try await connect { store, _, accountID in
            try await store.upsertConversation(chat(with: contactJID, accountID: accountID, lastMessageAt: "2026-03-01T09:00:00Z"))
        }
        try await harness.chatService.loadConversations(for: harness.accountID)
        _ = await harness.startCatchUp()

        let conversation = try #require(harness.chatService.openConversations.first)
        let ended = Task { await harness.chatService.finishCatchUp(of: conversation) }
        await leaveTimeForUnwantedWork()
        await harness.disconnect()

        try #require(try await boundedOutcome { _ = await ended.value } != nil)
        // It was waited for until then.
        #expect(await ended.value)
    }

    // MARK: - Entry by Entry

    @Test func `an entry that cannot be stored leaves the others of its page, and only a plaintext one comes back`() async throws {
        let harness = try await connect { store, _, accountID in
            try await store.upsertConversation(chat(with: contactJID, accountID: accountID, lastMessageAt: "2026-03-01T09:00:00Z"))
        }
        await harness.transcripts.setUnstorableStanzaIDs(["failing"])
        let page = [entry("failing"), entry("m2"), entry("m3", from: strangerJID, omemoPayload)]

        _ = try await harness.catchUp(pages: [page])
        #expect(await harness.transcripts.messages.map(\.stanzaID) == ["m2", "m3"])
        await harness.transcripts.setUnstorableStanzaIDs([])
        await harness.chatService.captureCatchUpStart(accountID: harness.accountID)
        let queries = try await harness.catchUp(pages: [page])

        #expect(queries.first?.contains("2026-03-01T09:00:00Z") == true)
        #expect(await harness.transcripts.messages.map(\.stanzaID) == ["m2", "m3", "failing"])
        #expect(try await unreadCount(harness) == 2)
        #expect(try await unreadCount(harness, with: strangerJID) == 1)
        await harness.disconnect()
    }

    @Test func `a session that ends during a page stores the entry in hand and leaves the rest`() async throws {
        let harness = try await connect { store, _, accountID in
            try await store.upsertConversation(chat(with: contactJID, accountID: accountID, lastMessageAt: "2026-03-01T09:00:00Z"))
        }
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        await harness.store.installConversationWriteGate(entered: entered, release: release)
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        try await harness.answerNextQuery(with: [entry("m1"), entry("m2", at: "2026-03-01T10:01:00Z")], answered: &answered)
        try #require(try await boundedOutcome { await entered.wait() } != nil)

        await harness.disconnect()
        await release.signal()
        try await CatchUpHarness.drain(tasks)

        #expect(await harness.transcripts.messages.map(\.body) == ["m1"])
        #expect(try await unreadCount(harness) == 1)
        #expect(harness.chatService.catchUpStarts[harness.accountID]?.chats == date("2026-03-01T09:00:00Z"))
    }

    /// Its chats then belong to no account.
    @Test func `an account removed with its history kept while a page is stored keeps the page's transcripts`() async throws {
        let filter = HoldingFilter()
        let harness = try await connect(filters: [filter]) { store, _, accountID in
            try await store.upsertConversation(chat(with: contactJID, accountID: accountID, lastMessageAt: "2026-03-01T09:00:00Z"))
        }
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        try await harness.answerNextQuery(with: [entry("m1"), entry("m2", at: "2026-03-01T10:01:00Z")], answered: &answered)
        await filter.entered.wait()

        await harness.disconnect()
        try await harness.store.unlinkConversations(for: harness.accountID, restoreImportSourceJID: accountJID)
        await filter.release.signal()
        try await CatchUpHarness.drain(tasks)

        #expect(try await harness.store.fetchConversations(for: harness.accountID).isEmpty)
        #expect(await harness.transcripts.messages.map(\.stanzaID) == ["m1"])
    }

    /// The correction comes from the archive while the message it names still waits to be stored.
    @Test func `a correction read before its live original is stored applies when catch-up ends`() async throws {
        let filter = HoldingFilter()
        let harness = try await connect(filters: [filter]) { store, _, accountID in
            try await store.upsertConversation(chat(with: contactJID, accountID: accountID, lastMessageAt: "2026-03-01T09:00:00Z"))
        }
        let original = Task { await harness.chatService.handleEvent(.messageReceived(live("helo")), accountID: harness.accountID) }
        await filter.entered.wait()
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        let correction = entry("fix", at: "2026-03-01T10:01:00Z", "<body>hello</body><replace xmlns='urn:xmpp:message-correct:0' id='helo'/>")
        try await harness.answerNextQuery(with: [correction], complete: false, answered: &answered)
        let query = try await nextArchiveQuery(on: harness.transport, answered: &answered)
        await filter.release.signal()
        await original.value

        await harness.transport.simulateReceive("<iq type='result' id='\(query.iqID)'><fin xmlns='urn:xmpp:mam:2' complete='true'/></iq>")
        try await CatchUpHarness.drain(tasks)

        let stored = try #require(await harness.transcripts.messages.first)
        #expect(try await harness.transcripts.findMessage(id: stored.id, conversationID: stored.conversationID)?.body == "hello")
        await harness.disconnect()
    }

    // MARK: - One Row from Two Copies

    /// The live copy looks its chat up after it found no copy stored.
    @Test func `a live message whose archived copy is stored while it waits adds nothing`() async throws {
        let harness = try await connect { store, _, accountID in
            try await store.upsertConversation(chat(with: contactJID, accountID: accountID, lastMessageAt: "2026-03-01T09:00:00Z"))
        }
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        try await harness.chatService.loadConversations(for: harness.accountID)
        await harness.store.installFetchConversationsGate(entered: entered, release: release)
        let delivery = Task { await harness.chatService.handleEvent(.messageReceived(live("m1")), accountID: harness.accountID) }
        await entered.wait()

        _ = try await harness.catchUp(pages: [[entry("m1")]])
        await release.signal()
        await delivery.value

        #expect(await harness.transcripts.messages.count == 1)
        #expect(try await unreadCount(harness) == 1)
        await harness.disconnect()
    }

    enum LaterCopy: CaseIterable {
        case live, receivedCarbon, sentCarbon
    }

    /// Not every client gives its messages an id. The archive's is the only one the copies share then.
    @Test(arguments: LaterCopy.allCases)
    func `a room's private message without an id is one row, also when its archived copy came first`(copy: LaterCopy) async throws {
        let harness = try await connect { store, _, accountID in
            try await store.upsertConversation(chat(with: roomJID, accountID: accountID, type: .groupchat))
        }
        try await harness.chatService.loadConversations(for: harness.accountID)
        let (from, to) = copy == .sentCarbon ? ("\(accountJID)/phone", "\(roomJID)/bob") : ("\(roomJID)/bob", accountJID)
        _ = try await harness.catchUp(pages: [[ArchiveEntry(
            archiveID: "S1", message: "<message from='\(from)' to='\(to)' type='chat'><body>psst</body></message>", stamp: "2026-03-01T10:00:00Z"
        )]], rooms: 1)
        try #require(await harness.transcripts.messages.map(\.serverID) == ["S1"])
        var element = DuckoXMPP.XMLElement(name: "message", attributes: ["from": from, "to": to, "type": "chat"])
        var body = DuckoXMPP.XMLElement(name: "body")
        body.addText("psst")
        element.addChild(body)
        element.addChild(DuckoXMPP.XMLElement(name: "stanza-id", namespace: XMPPNamespaces.stanzaID, attributes: ["id": "S1", "by": accountJID]))
        let message = XMPPMessage(element: element)

        let event: XMPPEvent = switch copy {
        case .live: .mucPrivateMessageReceived(message, author: nil)
        case .receivedCarbon: .messageCarbonReceived(ForwardedMessage(message: message, timestamp: nil))
        case .sentCarbon: .messageCarbonSent(ForwardedMessage(message: message, timestamp: nil))
        }
        await harness.chatService.handleEvent(event, accountID: harness.accountID)

        #expect(await harness.transcripts.messages.map(\.body) == ["psst"])
        let chat = try await harness.store.fetchConversations(for: harness.accountID).first { $0.occupantNickname == "bob" }
        #expect(chat?.unreadCount == (copy == .sentCarbon ? 0 : 1))
        await harness.disconnect()
    }

    @Test func `an archived message whose live copy is stored while it waits adds nothing`() async throws {
        let filter = HoldingFilter()
        let harness = try await connect(filters: [filter]) { store, _, accountID in
            try await store.upsertConversation(chat(with: contactJID, accountID: accountID, lastMessageAt: "2026-03-01T09:00:00Z"))
        }
        let tasks = await harness.startCatchUp()
        var answered: Set<String> = []
        try await harness.answerNextQuery(with: [entry("m1")], answered: &answered)
        await filter.entered.wait()

        await harness.chatService.handleEvent(.messageReceived(live("m1")), accountID: harness.accountID)
        await filter.release.signal()
        try await CatchUpHarness.drain(tasks)

        #expect(await harness.transcripts.messages.count == 1)
        #expect(try await unreadCount(harness) == 1)
        await harness.disconnect()
    }

    @Test func `a room message whose archived copy is stored while it waits adds nothing`() async throws {
        let harness = try await ArchiveHarness.connect()
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        try await harness.chatService.loadConversations(for: harness.accountID)
        let store = try #require(harness.chatService.store as? MockPersistenceStore)
        var message = XMPPMessage(type: .groupchat, to: JID.parse(accountJID), id: "m1")
        message.from = JID.parse("\(roomJID)/bob")
        message.body = "hi"
        message.element.addChild(DuckoXMPP.XMLElement(
            name: "stanza-id", namespace: XMPPNamespaces.stanzaID, attributes: ["id": "R1", "by": roomJID.description]
        ))
        let author = RoomAuthorIdentity(roomSupportsOccupantIDs: true, occupantID: "occupant-bob")
        await store.installFetchConversationsGate(entered: entered, release: release)
        let delivery = Task { await harness.chatService.handleEvent(.roomMessageReceived(message, author: author), accountID: harness.accountID) }
        await entered.wait()

        var answered: Set<String> = []
        let catchUp = try await harness.startCatchUp(answered: &answered)
        try await harness.answerNextQuery(with: [.original("m1", serverID: "R1", body: "hi", at: "10:00:00")], complete: true, answered: &answered)
        await catchUp.value
        await release.signal()
        await delivery.value

        #expect(try await harness.storedMessages().count == 1)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    @Test func `the two copies of a new contact's first message make one chat`() async throws {
        let harness = try await connect()
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        await harness.store.installConversationWriteGate(entered: entered, release: release)
        let delivery = Task { await harness.chatService.handleEvent(.messageReceived(live("m1")), accountID: harness.accountID) }
        await entered.wait()

        _ = try await harness.catchUp(pages: [[entry("m1")]])
        await release.signal()
        await delivery.value

        #expect(try await harness.store.fetchConversations(for: harness.accountID).count == 1)
        #expect(await harness.transcripts.messages.count == 1)
        #expect(try await unreadCount(harness) == 1)
        await harness.disconnect()
    }

    /// Someone in a room can use one message id in the room and in the private chat, which is the newer conversation.
    @Test func `a room message is no copy of one in a private chat at the room's address`() async throws {
        let harness = try await connect { store, transcripts, accountID in
            let room = chat(with: roomJID, accountID: accountID, type: .groupchat)
            var privateChat = chat(with: roomJID, accountID: accountID, lastMessageAt: "2026-03-01T09:00:00Z")
            privateChat.occupantNickname = "bob"
            try await store.upsertConversation(room)
            try await store.upsertConversation(privateChat)
            await transcripts.addMessage(ChatMessage(
                id: UUID(), conversationID: privateChat.id, stanzaID: "m1", fromJID: "bob", body: "psst", timestamp: date("2026-03-01T09:00:00Z"),
                isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
            ))
        }
        try await harness.chatService.loadConversations(for: harness.accountID)
        var message = XMPPMessage(type: .groupchat, to: JID.parse(accountJID), id: "m1")
        message.from = JID.parse("\(roomJID)/bob")
        message.body = "hello all"

        await harness.chatService.handleEvent(.roomMessageReceived(message), accountID: harness.accountID)

        #expect(await harness.transcripts.messages.map(\.body) == ["psst", "hello all"])
        await harness.disconnect()
    }
}
