import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let account = BareJID.parse(testJIDString)!
private let contact = BareJID(localPart: "bob", domainPart: "example.com")!
private let room = BareJID(localPart: "room", domainPart: "conference.example.com")!
private let start = Date(timeIntervalSince1970: 1_772_359_200)

/// The chats whose read position is shared.
private enum ChatKind: CaseIterable {
    case contact, room, privateChat

    func conversation(id: UUID, accountID: UUID) -> Conversation {
        Conversation(
            id: id, accountID: accountID, jid: self == .contact ? DuckoCoreTests.contact : DuckoCoreTests.room, type: self == .room ? .groupchat : .chat,
            isMuted: false, lastMessageDate: start.addingTimeInterval(180), unreadCount: 3, occupantNickname: self == .privateChat ? "bob" : nil,
            createdAt: start
        )
    }

    /// The position at the message its archive knows as `stanzaID`: a room's own, else the account's.
    func position(_ stanzaID: String) -> DisplayedPosition {
        let address = switch self {
        case .contact: DuckoCoreTests.contact.description
        case .room: DuckoCoreTests.room.description
        case .privateChat: "\(DuckoCoreTests.room)/bob"
        }
        guard let chat = JID.parse(address) else { preconditionFailure("\(address) is an address") }
        return DisplayedPosition(chat: chat, stanzaID: stanzaID, assignedBy: self == .room ? DuckoCoreTests.room : account)
    }
}

/// The position at the message the account's archive knows as `stanzaID`.
private func position(_ stanzaID: String, assignedBy: BareJID = account) -> DisplayedPosition {
    DisplayedPosition(chat: .bare(contact), stanzaID: stanzaID, assignedBy: assignedBy)
}

/// A real `AppEnvironment` whose account holds a chat, with bob unless `kind` is another: `S1`, `S2` and `S3`, received a
/// minute apart and unread.
@MainActor
private final class ReadStateHarness {
    let server: ScriptedReadStateServer
    let store = MockPersistenceStore()
    let transcripts = MockTranscriptStore()
    let environment: AppEnvironment
    let accountID = UUID()
    let chatID = UUID()
    private let transports: [MockTransport]
    private var connections = 0

    init(_ server: ScriptedReadStateServer, kind: ChatKind = .contact, readUpTo readID: String? = nil, connections: Int = 1) async throws {
        let transports = (0 ..< connections).map { _ in MockTransport() }
        for transport in transports {
            await server.serve(on: transport)
        }
        let next = TransportVendor(transports)
        self.server = server
        self.transports = transports
        self.environment = AppEnvironment(
            store: store, transcripts: transcripts, credentialStore: MockCredentialStore(),
            clientFactory: MockXMPPClientFactory(
                transportForAccount: { _ in next.next() },
                modulesForAccount: { _ in
                    let pepModule = PEPModule()
                    pepModule.registerNotifyInterest(XMPPNamespaces.displayedSynchronization)
                    return [ServiceDiscoveryModule(), pepModule, PresenceModule(), RosterModule(), MAMModule(), ChatModule()]
                }
            )
        )
        await store.addAccount(Account(
            id: accountID, jid: account, isEnabled: true, connectOnLaunch: false, host: "example.com", port: 5222, requireTLS: false,
            createdAt: start.addingTimeInterval(-3600)
        ))
        var chat = kind.conversation(id: chatID, accountID: accountID)
        for index in 1 ... 3 {
            let message = row("S\(index)", at: index)
            await transcripts.addMessage(message)
            if message.serverID == readID {
                chat.readPosition = ReadPosition(messageID: message.id, timestamp: message.timestamp)
                chat.unreadCount = 3 - index
            }
        }
        await store.addConversation(chat)
        try await environment.accountService.loadAccounts()
        try await environment.chatService.loadConversations(for: accountID)
    }

    var transport: MockTransport {
        transports[connections - 1]
    }

    func row(_ serverID: String, at minute: Int) -> ChatMessage {
        ChatMessage(
            id: UUID(), conversationID: chatID, stanzaID: "m-\(serverID)", serverID: serverID, fromJID: contact.description, body: serverID,
            timestamp: start.addingTimeInterval(Double(minute) * 60), isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
        )
    }

    /// Stores a message the user sent, which its archive has not told an id for yet.
    func addOwnMessage(at minutes: Double) async {
        await transcripts.addMessage(ChatMessage(
            id: UUID(), conversationID: chatID, stanzaID: UUID().uuidString, fromJID: contact.description, body: "mine",
            timestamp: start.addingTimeInterval(minutes * 60), isOutgoing: true, isDelivered: false, isEdited: false, type: "chat"
        ))
    }

    func connect() async throws {
        let transport = transports[connections]
        connections += 1
        let connection = Task { try await self.environment.accountService.connect(accountID: self.accountID, password: "secret") }
        await simulateNoTLSConnect(transport)
        try await connection.value
        try await awaitConnected(accountID, on: environment.accountService)
    }

    /// The count the contact row and the tab show, once no work on the chat is left.
    func unreadCount() async -> Int? {
        await environment.chatService.finishQueuedOperations()
        return environment.chatService.openConversations.first { $0.id == chatID }?.unreadCount
    }

    func notify(_ position: DisplayedPosition, from sender: String = testJIDString) async {
        await transport.simulateReceive("""
        <message from='\(sender)' to='\(testJIDString)/ducko' type='headline'><event xmlns='http://jabber.org/protocol/pubsub#event'>\
        <items node='\(XMPPNamespaces.displayedSynchronization)'><item id='\(position.chat)'>\(position.toXMLElement().xmlString)</item></items>\
        </event></message>
        """)
    }

    /// Hands the account a message from bob, which the archive knows as `serverID`.
    func receive(_ serverID: String, at minute: Int) async {
        let stamp = start.addingTimeInterval(Double(minute) * 60).formatted(.iso8601)
        await transport.simulateReceive("""
        <message from='\(contact)/phone' to='\(testJIDString)/ducko' type='chat' id='m-\(serverID)'><body>\(serverID)</body>\
        <stanza-id xmlns='urn:xmpp:sid:0' id='\(serverID)' by='\(testJIDString)'/>\
        <delay xmlns='urn:xmpp:delay' from='example.com' stamp='\(stamp)'/></message>
        """)
    }

    func select() async {
        await environment.chatService.selectConversation(chatID, accountID: accountID)
    }

    func awaitCatchUp() async throws {
        try await eventually { self.environment.chatService.hasCatchUpEnded(accountID: self.accountID) }
    }

    /// Waits for work that would publish or read, then for the main actor to have nothing of it left.
    func settle() async {
        await environment.chatService.finishQueuedOperations()
        await leaveTimeForUnwantedWork()
    }

    func close() async {
        await environment.accountService.disconnect(accountID: accountID)
        await environment.shutdown(within: .seconds(2))
    }
}

@MainActor
struct ReadStateServiceTests {
    // MARK: - Receiving

    /// Published while this Mac was offline.
    @Test(arguments: [("S1", 2), ("S2", 1), ("S3", 0)])
    func `a position on the server clears the messages up to it on connect`(stanzaID: String, unread: Int) async throws {
        let harness = try await ReadStateHarness(ScriptedReadStateServer(positions: [position(stanzaID)]))

        try await harness.connect()

        try await eventually { await harness.unreadCount() == unread }
        #expect(try await harness.store.fetchConversations(for: harness.accountID).first?.unreadCount == unread)
        try await harness.awaitCatchUp()
        await harness.settle()
        #expect(harness.server.published.isEmpty)
        await harness.close()
    }

    @Test func `a notified position clears up to its message, and an older or unknown one changes nothing`() async throws {
        let harness = try await ReadStateHarness(ScriptedReadStateServer())
        try await harness.connect()

        await harness.notify(position("S2"))
        try await eventually { await harness.unreadCount() == 1 }
        for stanzaID in ["S1", "unknown"] {
            await harness.notify(position(stanzaID))
            try await eventually { harness.environment.chatService.positionsReadElsewhere[harness.accountID]?[.bare(contact)]?.stanzaID == stanzaID }
            await harness.settle()
            #expect(await harness.unreadCount() == 1)
        }
        await harness.close()
    }

    /// Both positions wait for the chat to be looked up. Another device can fall behind the one that read further.
    @Test func `an older position that arrives before a newer one was applied does not take its place`() async throws {
        let harness = try await ReadStateHarness(ScriptedReadStateServer())
        try await harness.connect()
        try await harness.awaitCatchUp()
        await harness.settle()
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        await harness.store.installFetchConversationsGate(entered: entered, release: release)
        await harness.notify(position("S3"))
        try #require(try await boundedOutcome { await entered.wait() } != nil)

        await harness.notify(position("S1"))
        try await eventually { harness.environment.chatService.positionsReadElsewhere[harness.accountID]?[.bare(contact)]?.stanzaID == "S1" }
        await release.signal()

        try await eventually { await harness.unreadCount() == 0 }
        await harness.close()
    }

    /// Timestamps are stored to the second, so only the order of the messages tells which is the later.
    @Test func `a position at an earlier message of the same second changes nothing`() async throws {
        let harness = try await ReadStateHarness(ScriptedReadStateServer())
        let later = harness.row("S4", at: 3)
        await harness.transcripts.addMessage(later)
        try await harness.connect()
        await harness.notify(position("S4"))
        try await eventually { await harness.unreadCount() == 0 }

        await harness.notify(position("S3"))
        try await eventually { harness.environment.chatService.positionsReadElsewhere[harness.accountID]?[.bare(contact)]?.stanzaID == "S3" }
        await harness.settle()

        #expect(try await harness.store.fetchConversations(for: harness.accountID).first?.readPosition?.messageID == later.id)
        await harness.close()
    }

    @Test func `the user's own messages between the received ones neither count nor hide how far the chat was read`() async throws {
        let server = ScriptedReadStateServer()
        let harness = try await ReadStateHarness(server)
        await harness.addOwnMessage(at: 2.5)
        await harness.addOwnMessage(at: 4)
        try await harness.connect()
        try await harness.awaitCatchUp()

        await harness.notify(position("S1"))
        try await eventually { await harness.unreadCount() == 2 }
        let unread = try #require(await harness.environment.chatService.unreadStart(in: harness.chatID))
        #expect(await harness.transcripts.messages.first { $0.id == unread.messageID }?.serverID == "S2")
        #expect(unread.messageCount == 4)

        await harness.select()
        try await eventually { server.published.map(\.stanzaID) == ["S3"] }
        await harness.close()
    }

    /// Nothing is known of the node yet, as for every chat when read state is first shared.
    @Test func `a chat that ends in the user's own message is published at the received one before it`() async throws {
        let server = ScriptedReadStateServer()
        let harness = try await ReadStateHarness(server)
        await harness.addOwnMessage(at: 4)
        try await harness.connect()
        try await harness.awaitCatchUp()

        await harness.select()

        try await eventually { server.published == [.init(chat: contact.description, stanzaID: "S3")] }
        await harness.close()
    }

    /// The device the user answered or read on tells how far it read the chat.
    @Test(arguments: [false, true])
    func `an answer or a displayed marker from another device reads the chat without publishing its position`(isMarker: Bool) async throws {
        let server = ScriptedReadStateServer()
        let harness = try await ReadStateHarness(server)
        try await harness.connect()
        try await harness.awaitCatchUp()
        await harness.settle()
        var answer = XMPPMessage(type: .chat, to: .bare(contact), id: "own-1")
        answer.from = JID.parse("\(testJIDString)/phone")
        if isMarker {
            answer.element.addChild(DuckoXMPP.XMLElement(name: "displayed", namespace: XMPPNamespaces.chatMarkers, attributes: ["id": "m-S3"]))
        } else {
            answer.body = "Yes"
        }

        await harness.environment.chatService.handleEvent(
            .messageCarbonSent(ForwardedMessage(message: answer, timestamp: nil)), accountID: harness.accountID
        )
        await harness.settle()

        #expect(await harness.unreadCount() == 0)
        #expect(server.published.isEmpty)
        await harness.close()
    }

    @Test(arguments: ChatKind.allCases)
    private func `a room's and a private chat's position is shared as a contact's is`(kind: ChatKind) async throws {
        let server = ScriptedReadStateServer()
        let harness = try await ReadStateHarness(server, kind: kind)
        try await harness.connect()
        try await harness.awaitCatchUp()

        await harness.notify(kind.position("S2"))
        try await eventually { await harness.unreadCount() == 1 }
        await harness.select()

        try await eventually { server.published.map(\.stanzaID) == ["S3"] }
        #expect(server.position(of: kind.position("S3").chat.description) == kind.position("S3"))
        await harness.close()
    }

    @Test func `a position that names a message not stored yet applies once it is`() async throws {
        let harness = try await ReadStateHarness(ScriptedReadStateServer())
        try await harness.connect()
        await harness.notify(position("S4"))
        try await eventually { harness.environment.chatService.positionsReadElsewhere[harness.accountID]?.isEmpty == false }
        #expect(await harness.unreadCount() == 3)

        await harness.receive("S4", at: 4)

        try await eventually { await harness.unreadCount() == 0 }
        await harness.close()
    }

    @Test func `a position that arrives while its message is stored but not counted leaves none unread`() async throws {
        let harness = try await ReadStateHarness(ScriptedReadStateServer())
        try await harness.connect()
        try await harness.awaitCatchUp()
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        await harness.store.installConversationWriteGate(entered: entered, release: release)
        await harness.receive("S4", at: 4)
        try #require(try await boundedOutcome { await entered.wait() } != nil)

        await harness.notify(position("S4"))
        try await eventually { harness.environment.chatService.positionsReadElsewhere[harness.accountID]?.isEmpty == false }
        await leaveTimeForUnwantedWork()
        await release.signal()

        try await eventually { await harness.unreadCount() == 0 }
        await harness.close()
    }

    @Test func `a retraction that arrives while its message is stored but not counted leaves it uncounted`() async throws {
        let harness = try await ReadStateHarness(ScriptedReadStateServer())
        try await harness.connect()
        try await harness.awaitCatchUp()
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        await harness.store.installConversationWriteGate(entered: entered, release: release)
        await harness.receive("S4", at: 4)
        try #require(try await boundedOutcome { await entered.wait() } != nil)

        await harness.transport.simulateReceive("""
        <message from='\(contact)/phone' to='\(testJIDString)/ducko' type='chat' id='r1'>\
        <retract xmlns='urn:xmpp:message-retract:1' id='m-S4'/></message>
        """)
        await leaveTimeForUnwantedWork()
        await release.signal()

        try await eventually { await harness.transcripts.amendments.count == 1 }
        #expect(await harness.unreadCount() == 3)
        await harness.close()
    }

    @Test func `a chat read here or on another device settles its messages up to the read position`() async throws {
        let harness = try await ReadStateHarness(ScriptedReadStateServer())
        try await harness.connect()
        try await harness.awaitCatchUp()
        var settled: [SettledMessages] = []
        harness.environment.chatService.onMessagesSettled = { settled.append($0) }
        let later = await Set(harness.transcripts.messages.filter { $0.serverID != "S1" }.map(\.id))

        await harness.notify(position("S1"))
        try await eventually { await harness.unreadCount() == 2 }
        #expect(settled == [.read(conversationID: harness.chatID, later: later)])

        await harness.select()
        try await eventually { await harness.unreadCount() == 0 }
        #expect(settled.last == .read(conversationID: harness.chatID, later: []))
        await harness.close()
    }

    /// The node was read before the notification went out, so the notification is the later one.
    @Test func `a notification handled before the node's answer wins over it`() async throws {
        var script = ScriptedReadStateServer.Script()
        script.answersNode = false
        let server = ScriptedReadStateServer(script, positions: [position("S1")])
        let harness = try await ReadStateHarness(server)
        try await harness.connect()
        try await eventually { server.holds(.node) }
        await harness.notify(position("S3"))
        try await eventually { await harness.unreadCount() == 0 }

        await server.answerHeld(.node, on: harness.transport)
        try await harness.awaitCatchUp()
        await harness.settle()

        #expect(harness.environment.chatService.positionsReadElsewhere[harness.accountID]?[.bare(contact)]?.stanzaID == "S3")
        #expect(server.published.isEmpty)
        await harness.close()
    }

    @Test func `a position from another address, or with an id the account's archive did not assign, is ignored`() async throws {
        let harness = try await ReadStateHarness(ScriptedReadStateServer())
        try await harness.connect()

        await harness.notify(position("S3"), from: contact.description)
        await harness.notify(position("S3", assignedBy: contact))
        try await eventually { harness.environment.chatService.positionsReadElsewhere[harness.accountID]?.isEmpty == false }
        await harness.settle()

        #expect(await harness.unreadCount() == 3)
        await harness.close()
    }

    // MARK: - Publishing

    @Test func `looking at a chat publishes its newest message, but not before the node was read`() async throws {
        var script = ScriptedReadStateServer.Script()
        script.answersNode = false
        let server = ScriptedReadStateServer(script)
        let harness = try await ReadStateHarness(server)
        try await harness.connect()
        try await eventually { server.holds(.node) }
        try await harness.awaitCatchUp()

        await harness.select()
        await harness.settle()
        #expect(server.published.isEmpty)
        await server.answerHeld(.node, on: harness.transport)

        try await eventually { server.published == [.init(chat: contact.description, stanzaID: "S3")] }
        // The server knows now, so looking again tells it nothing.
        await harness.select()
        await harness.settle()
        #expect(server.published.count == 1)
        await harness.close()
    }

    @Test func `a chat read while offline is published once catch-up ended, and again after a resumed stream when that failed`() async throws {
        var script = ScriptedReadStateServer.Script()
        script.answersArchive = false
        let server = ScriptedReadStateServer(script, positions: [position("S1")])
        let harness = try await ReadStateHarness(server, readUpTo: "S2")
        try await harness.connect()
        try await eventually { server.holds(.archive) && server.nodeRequests == 1 }
        await harness.settle()
        #expect(server.published.isEmpty)
        await harness.transport.failNextSend(matching: "<publish ", error: XMPPClientError.sendFailed("The connection was closed"))
        await server.answerHeld(.archive, on: harness.transport)
        try await harness.awaitCatchUp()
        await harness.settle()
        #expect(server.published.isEmpty)

        try harness.environment.readStateService.handleEvent(.streamResumed(#require(FullJID.parse(testJIDString + "/ducko"))), accountID: harness.accountID)

        try await eventually { server.published == [.init(chat: contact.description, stanzaID: "S2")] }
        #expect(server.nodeRequests == 1)
        await harness.close()
    }

    /// The node can hold a later position, which only a read of it tells.
    @Test func `a node that could not be read is not published to until a resumed stream reads it`() async throws {
        var script = ScriptedReadStateServer.Script()
        script.nodeFails = true
        let server = ScriptedReadStateServer(script, positions: [position("S3")])
        let harness = try await ReadStateHarness(server, readUpTo: "S1")
        try await harness.connect()
        try await harness.awaitCatchUp()
        try await eventually { server.nodeRequests == 1 }
        await harness.settle()
        #expect(server.published.isEmpty)
        server.update { $0.nodeFails = false }

        try harness.environment.readStateService.handleEvent(.streamResumed(#require(FullJID.parse(testJIDString + "/ducko"))), accountID: harness.accountID)

        try await eventually { await harness.unreadCount() == 0 }
        await harness.settle()
        #expect(server.nodeRequests == 2)
        #expect(server.published.isEmpty)
        await harness.close()
    }

    /// The notification tells what the node holds after the publish.
    @Test func `a position notified while a publish waits for its answer stays the known one`() async throws {
        var script = ScriptedReadStateServer.Script()
        script.answersPublish = false
        let server = ScriptedReadStateServer(script)
        let harness = try await ReadStateHarness(server)
        try await harness.connect()
        try await harness.awaitCatchUp()
        await harness.settle()
        await harness.select()
        try await eventually { server.holds(.publish) }

        await harness.notify(position("S5"))
        try await eventually { harness.environment.chatService.positionsReadElsewhere[harness.accountID]?[.bare(contact)]?.stanzaID == "S5" }
        await server.answerHeld(.publish, on: harness.transport)
        await harness.settle()

        #expect(harness.environment.chatService.positionsReadElsewhere[harness.accountID]?[.bare(contact)]?.stanzaID == "S5")
        await harness.close()
    }

    /// The session goes on without a roster.
    @Test func `catch-up runs and ends when the server refuses the roster`() async throws {
        var script = ScriptedReadStateServer.Script()
        script.rosterFails = true
        script.archive = [ArchiveEntry(
            archiveID: "S4", message: "<message from='\(contact)/phone' to='\(testJIDString)' type='chat' id='m-S4'><body>S4</body></message>",
            stamp: start.addingTimeInterval(240).formatted(.iso8601)
        )]
        let harness = try await ReadStateHarness(ScriptedReadStateServer(script))

        try await harness.connect()

        try await harness.awaitCatchUp()
        #expect(await harness.unreadCount() == 4)
        await harness.close()
    }

    /// Each message read moves the position on, and the server only needs the last one.
    @Test func `reads during a publish are followed by one publish of the newest`() async throws {
        var script = ScriptedReadStateServer.Script()
        script.answersPublish = false
        let server = ScriptedReadStateServer(script)
        let harness = try await ReadStateHarness(server)
        try await harness.connect()
        try await harness.awaitCatchUp()
        await harness.settle()
        await harness.select()
        try await eventually { server.holds(.publish) }

        for index in 4 ... 6 {
            await harness.receive("S\(index)", at: index)
        }
        try await eventually { await harness.transcripts.messages.count == 6 }
        await harness.settle()
        #expect(server.published.map(\.stanzaID) == ["S3"])
        await server.answerHeld(.publish, on: harness.transport)

        try await eventually { server.published.map(\.stanzaID) == ["S3", "S6"] }
        await harness.settle()
        #expect(server.published.count == 2)
        await harness.close()
    }

    /// The archive can still hold the message the position names until it was read to its end.
    @Test(arguments: [false, true])
    func `an unknown position holds back publishing until the archive was read to its end`(archiveFails: Bool) async throws {
        var script = ScriptedReadStateServer.Script()
        script.answersArchive = false
        script.archiveFails = archiveFails
        let server = ScriptedReadStateServer(script, positions: [position("gone")])
        let harness = try await ReadStateHarness(server, readUpTo: "S3")
        try await harness.connect()
        try await eventually { server.holds(.archive) && server.nodeRequests == 1 }
        await harness.settle()
        await harness.select()
        await harness.settle()
        #expect(server.published.isEmpty)

        await server.answerHeld(.archive, on: harness.transport)
        try await harness.awaitCatchUp()

        if archiveFails {
            await harness.settle()
            #expect(server.published.isEmpty)
        } else {
            try await eventually { server.published.map(\.stanzaID) == ["S3"] }
        }
        await harness.close()
    }

    @Test(arguments: [false, true])
    func `a later position kept from the server is never published over, also when it arrives during the look-up`(isDuringLookUp: Bool) async throws {
        let harness = try await ReadStateHarness(ScriptedReadStateServer(), readUpTo: "S1")
        let chatService = harness.environment.chatService
        let known = [JID.bare(contact): position("S2")]
        // Without anything kept, the position is told.
        try #require(await chatService.positionToPublish(for: harness.chatID) == position("S1"))

        let published: DisplayedPosition?
        if isDuringLookUp {
            let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
            await harness.transcripts.installFetchMessagesGate(entered: entered, release: release)
            let lookUp = Task { await chatService.positionToPublish(for: harness.chatID) }
            await entered.wait()
            chatService.positionsReadElsewhere[harness.accountID] = known
            await release.signal()
            published = await lookUp.value
        } else {
            chatService.positionsReadElsewhere[harness.accountID] = known
            published = await chatService.positionToPublish(for: harness.chatID)
        }

        #expect(published == nil)
    }

    @Test func `a catch-up that ended on an earlier connection does not count for the next one`() async throws {
        let server = ScriptedReadStateServer()
        let harness = try await ReadStateHarness(server, connections: 2)
        try await harness.connect()
        try await harness.awaitCatchUp()
        await harness.environment.accountService.disconnect(accountID: harness.accountID)
        await harness.select()
        await harness.settle()
        server.update { $0.answersArchive = false }

        try await harness.connect()
        try await eventually { server.holds(.archive) && server.nodeRequests == 2 }
        await harness.settle()

        #expect(!harness.environment.chatService.hasCatchUpEnded(accountID: harness.accountID))
        #expect(server.published.isEmpty)
        await server.answerHeld(.archive, on: harness.transport)
        try await eventually { server.published.map(\.stanzaID) == ["S3"] }
        await harness.close()
    }

    // MARK: - Without Syncing

    @Test func `a server without private PEP storage still has missed messages counted, and is told nothing`() async throws {
        var script = ScriptedReadStateServer.Script()
        script.isPEPPrivate = false
        script.archive = [ArchiveEntry(
            archiveID: "S4", message: "<message from='\(contact)/phone' to='\(testJIDString)' type='chat' id='m-S4'><body>S4</body></message>",
            stamp: start.addingTimeInterval(240).formatted(.iso8601)
        )]
        let server = ScriptedReadStateServer(script)
        let harness = try await ReadStateHarness(server)
        try await harness.connect()
        try await harness.awaitCatchUp()
        #expect(await harness.unreadCount() == 4)

        await harness.select()
        await harness.settle()

        #expect(await harness.unreadCount() == 0)
        #expect(server.nodeRequests == 0)
        #expect(server.published.isEmpty)
        await harness.close()
    }

    /// As in every `ducko` command.
    @Test func `with syncing off, the node is neither read nor written, and its notifications are ignored`() async throws {
        let server = ScriptedReadStateServer(positions: [position("S3")])
        let harness = try await ReadStateHarness(server)
        harness.environment.readStateService.syncsReadState = false
        try await harness.connect()
        try await harness.awaitCatchUp()

        await harness.notify(position("S3"))
        await harness.receive("S4", at: 4)
        try await eventually { await harness.transcripts.messages.count == 4 }
        await harness.settle()
        #expect(await harness.unreadCount() == 4)
        await harness.select()
        await harness.settle()

        #expect(server.nodeRequests == 0)
        #expect(server.published.isEmpty)
        await harness.close()
    }
}
