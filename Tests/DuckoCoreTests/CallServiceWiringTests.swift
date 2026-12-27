import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let caller = "bob@example.com/phone"
private let accountAddress = "alice@example.com"

private func callMessage(_ name: String, id: String = "in", content: String = "", delayedAt stamp: String? = nil) -> String {
    "<message type='chat' from='\(caller)' to='\(accountAddress)'>"
        + "<\(name) xmlns='urn:xmpp:jingle-message:0' id='\(id)'>\(content)</\(name)>"
        + (stamp.map { "<delay xmlns='urn:xmpp:delay' from='example.com' stamp='\($0)'/>" } ?? "") + "</message>"
}

private let audio = "<description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'/>"

/// Calls in a whole `AppEnvironment`, with real clients.
@MainActor
struct CallServiceWiringTests {
    /// A signed-in account on which bob's call rings.
    private func ringing(sessions: Int = 1) async throws -> (harness: SendSessionHarness, engine: ScriptedCallEngine) {
        let engine = ScriptedCallEngine(name: "mac")
        let harness = try await SendSessionHarness(transcripts: MockTranscriptStore(), sessions: sessions, callEngine: engine)
        try await harness.signIn()
        await harness.transports[0].simulateReceive(callMessage("propose", content: audio))
        _ = try await sentStanza(on: harness.transports[0], containing: "<ringing")
        return (harness, engine)
    }

    @Test
    func `the goodbyes of an answered call go out before the user goes offline`() async throws {
        let (harness, engine) = try await ringing()
        let calls = harness.environment.callService
        try await calls.accept(#require(calls.current?.id))
        _ = try await sentStanza(on: harness.transports[0], containing: "<proceed")

        try await harness.disconnect(acknowledging: true)

        let sent = await harness.transports[0].sentBytes.map { String(decoding: $0, as: UTF8.self) }
        let farewells = sent.indices.filter { sent[$0].contains("<reject") || sent[$0].contains("<finish") }
        let leaving = try #require(sent.firstIndex { $0.contains("type=\"unavailable\"") })
        #expect(farewells.count == 2)
        #expect(farewells.allSatisfy { $0 < leaving })
        #expect(engine.sessions.map(\.isClosed) == [true])
        await harness.close()
    }

    @Test
    func `quitting while a call rings frees the media and tells nobody`() async throws {
        let (harness, engine) = try await ringing()

        await harness.environment.shutdown(within: .seconds(2))
        await harness.close()

        #expect(harness.environment.callService.calls.isEmpty)
        #expect(engine.sessions.map(\.isClosed) == [true])
        let sent = await harness.transports[0].sentBytes.map { String(decoding: $0, as: UTF8.self) }
        #expect(!sent.contains { $0.contains("<reject") })
    }

    @Test
    func `quitting during a call stores how it ended, under the archive's id for its proposal`() async throws {
        let transcripts = MockTranscriptStore()
        let harness = try await SendSessionHarness(transcripts: transcripts, callEngine: ScriptedCallEngine(name: "mac"))
        try await harness.signIn()
        let stamped = callMessage("propose", content: audio)
            .replacing("</message>", with: "<stanza-id xmlns='urn:xmpp:sid:0' by='\(accountAddress)' id='A1'/></message>")
        await harness.transports[0].simulateReceive(stamped)
        _ = try await sentStanza(on: harness.transports[0], containing: "<ringing")
        let calls = harness.environment.callService
        try await calls.accept(#require(calls.current?.id))

        await harness.environment.shutdown(within: .seconds(2))
        await harness.close()

        let chatID = try #require(await harness.store.fetchConversations(for: harness.accountID).first { $0.isDirectChat }?.id)
        let row = try #require(await transcripts.findCall("in", conversationID: chatID))
        #expect(row.call?.outcome == .cancelled)
        #expect(row.serverID == "A1")
    }

    @Test
    func `after a resume the server's answer to a ping settles a proposal it had kept`() async throws {
        let harness = try await SendSessionHarness(transcripts: MockTranscriptStore(), sessions: 2, callEngine: ScriptedCallEngine(name: "mac"))
        let calls = harness.environment.callService
        var changes: [CallChange] = []
        calls.onCallChanged = { changes.append($1) }
        harness.chat.featureSource = FixedFeatureSource(accountFeatures: [], roomFeatures: [])
        try await harness.signIn()
        // Otherwise the archive still has more to tell than the resumed stream.
        try await eventually { calls.openQuestions[harness.accountID] == nil }
        try await harness.drop()
        try await harness.signIn(on: 1, .resumed(received: 0))
        let ping = try await sentStanza(on: harness.transports[1], containing: "urn:xmpp:ping")

        let stamp = Date(timeIntervalSinceNow: -120).formatted(.iso8601)
        await harness.transports[1].simulateReceive(callMessage("propose", content: audio, delayedAt: stamp))
        try await eventually { calls.openQuestions[harness.accountID]?.heldMessages.count == 1 }
        #expect(changes.isEmpty)
        let pingID = try #require(extractIQID(from: ping))
        await harness.transports[1].simulateReceive("<iq type='result' id='\(pingID)'/>")

        try await eventually { changes.count == 2 }
        #expect(changes == [.began, .ended(CallEnding(outcome: .missed, problem: nil, length: nil))])
        await harness.close()
    }

    @Test
    func `only a host with an engine gives its clients call sessions`() {
        func sessions(_ engine: (any CallMediaEngine)?) -> JingleCallSessions? {
            let environment = AppEnvironment(
                store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore(), callEngine: engine
            )
            return environment.accountService.callSessions?(UUID())
        }

        #expect(sessions(nil) == nil)
        #expect(sessions(ScriptedCallEngine(name: "mac")) != nil)
    }

    // MARK: - The Archive

    @Test(arguments: [true, false])
    func `the call messages of a catch-up are handed over together, and none becomes a message`(isStable: Bool) async throws {
        let harness = try await CatchUpHarness.connect(accountCreatedAt: Date(timeIntervalSince1970: 0))
        var handedOver: [(ids: [String], coverage: CallService.ArchiveCoverage)] = []
        harness.chatService.onCallArchiveRead = { messages, coverage, _ in handedOver.append((messages.map(\.messageID), coverage)) }
        let entries = [
            ArchiveEntry(archiveID: "1", message: callMessage("propose", content: audio).replacing("</message>", with: "<body>Call</body></message>")),
            ArchiveEntry(archiveID: "2", message: "<message type='chat' from='\(caller)' to='\(accountAddress)' id='m'><body>Hi</body></message>"),
            ArchiveEntry(archiveID: "3", message: callMessage("retract"))
        ]

        _ = try await harness.catchUp(pages: [entries], isStable: isStable)

        #expect(handedOver.map(\.ids) == [isStable ? ["1", "3"] : []])
        #expect(handedOver.map(\.coverage) == [isStable ? .complete : .incomplete])
        #expect(await harness.transcripts.messages.map(\.body) == (isStable ? ["Hi"] : []))
        await harness.disconnect()
    }

    @Test
    func `a server without an archive leaves nothing to wait for`() async throws {
        let harness = try await CatchUpHarness.connect()
        harness.chatService.featureSource = FixedFeatureSource(accountFeatures: [], roomFeatures: [])
        var coverages: [CallService.ArchiveCoverage] = []
        harness.chatService.onCallArchiveRead = { _, coverage, _ in coverages.append(coverage) }

        try await CatchUpHarness.drain(harness.startCatchUp())

        #expect(coverages == [.noArchive])
        await harness.disconnect()
    }

    // MARK: - Contacts and Chats

    @Test
    func `contacts, muted chats, rooms and Do Not Disturb are read where they are kept`() async throws {
        let store = MockPersistenceStore()
        let environment = AppEnvironment(store: store, transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
        let accountID = try await environment.accountService.createAccount(jidString: accountAddress)
        let bob = try #require(BareJID.parse("bob@example.com"))
        let carol = try #require(BareJID.parse("carol@example.com"))
        let room = try #require(BareJID.parse("room@muc.example.com"))
        for (jid, type) in [(bob, Conversation.ConversationType.chat), (room, .groupchat)] {
            await store.addConversation(Conversation(
                id: UUID(), accountID: accountID, jid: jid, type: type, isMuted: jid == bob, unreadCount: 0, createdAt: Date()
            ))
        }
        let accounts = ServiceCallAccounts(
            accountService: environment.accountService, chatService: environment.chatService, presenceService: environment.presenceService,
            rosterService: environment.rosterService, contactFeatures: environment.fileTransferService.contactFeatures, store: store
        )
        let roster = RosterServiceFixture(store: store, service: environment.rosterService)
        let both = [bob, carol].map { RosterItem(jid: $0, name: nil, subscription: .both) }
        await roster.deliver(.snapshot(both), accountID: accountID)
        #expect(await accounts.isContact(carol, accountID: accountID, within: .seconds(1)))

        await roster.deliver(.snapshot([both[0]]), accountID: accountID)
        // The chats are not loaded yet.
        await accounts.noteRooms(accountID: accountID)

        #expect(await !accounts.isContact(carol, accountID: accountID, within: .seconds(1)))
        #expect(await accounts.isContact(bob, accountID: accountID, within: .seconds(1)))
        #expect(await accounts.isMuted(bob, accountID: accountID))
        #expect(await !accounts.isMuted(carol, accountID: accountID))
        await store.setFetchConversationsError(CocoaError(.fileReadUnknown))
        #expect(await accounts.isMuted(carol, accountID: accountID))
        #expect(accounts.isRoom(room, accountID: accountID))
        #expect(!accounts.isRoom(bob, accountID: accountID))

        environment.accountService.connectionStates[accountID] = try .connected(#require(FullJID.parse("\(accountAddress)/mac")))
        await environment.presenceService.setPresence(.away, message: nil, accountID: accountID)
        #expect(!accounts.isDoNotDisturb(accountID))
        await environment.presenceService.setPresence(.dnd, message: nil, accountID: accountID)
        #expect(accounts.isDoNotDisturb(accountID))
    }

    @Test
    func `a stranger can always be called, and a contact only on a device that takes calls`() async throws {
        let store = MockPersistenceStore()
        let environment = AppEnvironment(store: store, transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore(), callEngine: ScriptedCallEngine(name: "mac"))
        let accountID = try await environment.accountService.createAccount(jidString: accountAddress)
        let calls = environment.callService
        let room = try #require(BareJID.parse("room@muc.example.com"))
        await store.addConversation(Conversation(
            id: UUID(), accountID: accountID, jid: room, type: .groupchat, isMuted: false, unreadCount: 0, createdAt: Date()
        ))
        try await environment.chatService.loadConversations(for: accountID)
        let contact = try RosterItem(jid: #require(BareJID.parse("bob@example.com")), name: nil, subscription: .both)
        await RosterServiceFixture(store: store, service: environment.rosterService).deliver(.snapshot([contact]), accountID: accountID)

        #expect(!calls.canCall("carol@example.com", accountID: accountID))
        environment.accountService.connectionStates[accountID] = try .connected(#require(FullJID.parse("\(accountAddress)/mac")))

        #expect(calls.canCall("carol@example.com", accountID: accountID))
        #expect(!calls.canCall("bob@example.com", accountID: accountID))
        #expect(!calls.canCall(room.description, accountID: accountID))
        #expect(!calls.canCall("\(room)/nick", accountID: accountID))
        #expect(!calls.canCall(accountAddress, accountID: accountID))
    }
}
