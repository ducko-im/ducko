import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// Live messages are stored at the time a trusted delay names, and a room's join history arrives quietly at the time the
/// room stamped on it.
@MainActor
struct ChatServiceDelayTests {
    enum Origin: CaseIterable {
        case live, privateRoom, room, encrypted
    }

    private static let room = BareJID(localPart: "room", domainPart: "conference.example.com")!
    private static let sentTime = Date(timeIntervalSince1970: 1_772_359_200)
    private static let stamp = "2026-03-01T10:00:00Z"

    private let store = MockPersistenceStore()
    private let transcripts = MockTranscriptStore()
    /// Held here, since the chat service holds it weakly.
    private let accountService: AccountService
    private let chatService: ChatService
    private let omemoStore = MockOMEMOStore()
    private let omemoService: OMEMOService
    private let accountID: UUID
    private let notified = Counter()

    final class Counter {
        var calls = 0
    }

    init() async throws {
        let account = try Account(id: UUID(), jid: #require(BareJID.parse(testJIDString)), isEnabled: true, connectOnLaunch: false, createdAt: Date())
        await store.addAccount(account)
        self.accountService = makeAccountService(store: store)
        try await accountService.loadAccounts()
        self.chatService = ChatService(store: store, transcripts: transcripts, filterPipeline: MessageFilterPipeline())
        chatService.setAccountService(accountService)
        self.omemoService = OMEMOService(omemoStore: omemoStore, trustOnFirstUse: { true })
        omemoService.setAccountService(accountService)
        omemoService.setChatService(chatService)
        chatService.setOMEMOService(omemoService)
        let notified = notified
        chatService.onIncomingMessage = { _, _ in notified.calls += 1 }
        self.accountID = account.id
    }

    private static func message(type: XMPPMessage.MessageType, from: JID, body: String, stampedBy stamper: String?) throws -> XMPPMessage {
        var message = try XMPPMessage(type: type, to: .bare(#require(BareJID.parse(testJIDString))), id: UUID().uuidString)
        message.from = from
        message.body = body
        if let stamper {
            message.element.addChild(DuckoXMPP.XMLElement(name: "delay", namespace: XMPPNamespaces.delay, attributes: ["from": stamper, "stamp": stamp]))
        }
        return message
    }

    private static func roomMessage(_ body: String, stampedBy stamper: String?) throws -> XMPPMessage {
        try message(type: .groupchat, from: .full(#require(FullJID(bareJID: room, resourcePart: "bob"))), body: body, stampedBy: stamper)
    }

    private func roomConversation() async throws -> Conversation {
        try #require(try await store.fetchConversations(for: accountID).first { $0.jid == Self.room && $0.type == .groupchat })
    }

    @Test(arguments: Origin.allCases)
    func `a delay stamped by the account's server is the message's time`(origin: Origin) async throws {
        let occupant = try #require(FullJID(bareJID: Self.room, resourcePart: "bob"))
        let contact = try #require(FullJID.parse("bob@example.org/phone"))

        switch origin {
        case .live:
            try await chatService.handleEvent(.messageReceived(Self.message(type: .chat, from: .full(contact), body: "offline", stampedBy: "example.com")), accountID: accountID)
        case .privateRoom:
            try await chatService.handleEvent(.mucPrivateMessageReceived(Self.message(type: .chat, from: .full(occupant), body: "offline", stampedBy: "example.com")), accountID: accountID)
        case .room:
            try await store.upsertConversation(Conversation(
                id: UUID(), accountID: accountID, jid: Self.room, type: .groupchat, isMuted: false, unreadCount: 0, createdAt: Date()
            ))
            try await chatService.handleEvent(.roomMessageReceived(Self.roomMessage("offline", stampedBy: "example.com")), accountID: accountID)
        case .encrypted:
            var stanza = try Self.message(type: .chat, from: .full(contact), body: "", stampedBy: "example.com")
            stanza.body = nil
            await chatService.receiveEncryptedMessage(
                stanza, content: EncryptedContent(encryptedOutcome(of: stanza, body: "offline")), origin: .live, accountID: accountID
            )
        }

        let stored = try #require(await transcripts.messages.first)
        #expect(stored.timestamp == Self.sentTime)
        let conversation = try #require(try await store.fetchConversations(for: accountID).first)
        #expect(conversation.unreadCount == 1)
    }

    /// A room stamps only the history it replays, so another message stamped by it could claim any time.
    @Test(arguments: [false, true])
    func `a room's delay outside its join history neither dates the message nor keeps it quiet`(isEncrypted: Bool) async throws {
        try await store.upsertConversation(Conversation(
            id: UUID(), accountID: accountID, jid: Self.room, type: .groupchat, isMuted: false, unreadCount: 0,
            roomNickname: "me", createdAt: Date()
        ))
        let receivedAfter = Date()
        var stanza = try Self.roomMessage("late", stampedBy: Self.room.description)

        if isEncrypted {
            stanza.body = nil
            await chatService.receiveEncryptedMessage(
                stanza, content: EncryptedContent(encryptedOutcome(of: stanza, body: "late")), origin: .live, accountID: accountID
            )
        } else {
            await chatService.handleEvent(.roomMessageReceived(stanza), accountID: accountID)
        }

        let stored = try #require(await transcripts.messages.first)
        #expect(stored.timestamp >= receivedAfter)
        #expect(try await roomConversation().unreadCount == 1)
        #expect(notified.calls == 1)
    }

    @Test func `join history is stored at its sent time without counting as unread or drawing attention, until the subject`() async throws {
        let occupancy = RoomOccupancy(nickname: "me", occupants: [], subject: nil)
        await chatService.handleEvent(.roomJoined(room: Self.room, occupancy: occupancy, isNewlyCreated: false), accountID: accountID)

        try await chatService.handleEvent(.roomMessageReceived(Self.roomMessage("history", stampedBy: Self.room.description)), accountID: accountID)

        let history = try #require(await transcripts.messages.first)
        #expect(history.timestamp == Self.sentTime)
        #expect(try await roomConversation().unreadCount == 0)
        #expect(notified.calls == 0)

        // The subject ends the history, so a message the room stamps after it is new to the user.
        await chatService.handleEvent(.roomSubjectChanged(room: Self.room, subject: "topic", setter: nil), accountID: accountID)
        try await chatService.handleEvent(.roomMessageReceived(Self.roomMessage("late", stampedBy: Self.room.description)), accountID: accountID)

        #expect(try await roomConversation().unreadCount == 1)
        #expect(notified.calls == 1)
    }

    /// The device's trust is looked up before the message is filed, and the subject that ends the history can come first.
    @Test func `encrypted join history keeps its sent time and stays quiet when the subject arrives while its device's trust is looked up`() async throws {
        let occupancy = RoomOccupancy(nickname: "me", occupants: [], subject: nil)
        await chatService.handleEvent(.roomJoined(room: Self.room, occupancy: occupancy, isNewlyCreated: false), accountID: accountID)
        var stanza = try Self.roomMessage("history", stampedBy: Self.room.description)
        stanza.body = nil
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        await omemoStore.setBeforeDeviceLoad {
            await entered.signal()
            await release.wait()
        }

        let accountID = accountID
        let receiving = Task { await chatService.handleEvent(encryptedMessageEvent(stanza, body: "history"), accountID: accountID) }
        await entered.wait()
        await chatService.handleEvent(.roomSubjectChanged(room: Self.room, subject: "topic", setter: nil), accountID: accountID)
        await release.signal()
        await receiving.value

        let stored = try #require(await transcripts.messages.first)
        #expect(stored.timestamp == Self.sentTime)
        #expect(try await roomConversation().unreadCount == 0)
        #expect(notified.calls == 0)
    }

    // MARK: - Missed Join History

    enum Join: CaseIterable {
        case onConnect, duringSession, first
    }

    /// Has an account added a day ago join the room, up to where its history would come. The room's last stored message
    /// came an hour ago. On a first join, no room is stored.
    private func joinWithHistory(_ join: Join) async throws -> (harness: ActionHarness, lastMessage: Date) {
        let harness = await ActionHarness()
        // Only what came after the account was added can be missed.
        var account = try #require(try await harness.store.fetchAccounts().first)
        account.createdAt = Date().addingTimeInterval(-86400)
        try await harness.store.saveAccount(account)
        try await harness.environment.accountService.loadAccounts()
        let lastMessage = Date().addingTimeInterval(-3600)
        if join != .first {
            await harness.store.addConversation(Conversation(
                id: UUID(), accountID: harness.accountID, jid: Self.room, type: .groupchat, isMuted: false, lastMessageDate: lastMessage,
                unreadCount: 0, roomNickname: "alice", rejoinsOnConnect: join == .onConnect, createdAt: Date()
            ))
        }
        try await harness.connect()
        if join == .onConnect {
            try await harness.completeJoin(of: Self.room)
        } else {
            try await harness.joinLeavingBookmark(Self.room)
        }
        return (harness, lastMessage)
    }

    /// The room is stored but not published when the account connects, as at launch. A room in view counts them too, until
    /// its window has shown them.
    @Test(arguments: Join.allCases, [false, true])
    func `join history counts from the room's last stored message on, quietly, and none does on a first join`(join: Join, isInView: Bool) async throws {
        let (harness, lastMessage) = try await joinWithHistory(join)
        var notified = 0
        harness.environment.chatService.onIncomingMessage = { _, _ in notified += 1 }
        if isInView {
            let room = try #require(try await harness.storedRoom(Self.room))
            await harness.environment.chatService.selectConversation(room.id, accountID: harness.accountID)
        }

        for (id, offset) in [("earlier", -60.0), ("missed", 60)] {
            let stamp = lastMessage.addingTimeInterval(offset).formatted(.iso8601)
            await harness.transport.simulateReceive("""
            <message from='\(Self.room)/bob' to='\(testJIDString)/ducko' type='groupchat' id='\(id)'><body>\(id)</body>\
            <delay xmlns='urn:xmpp:delay' from='\(Self.room)' stamp='\(stamp)'/></message>
            """)
        }
        try await eventually { await harness.transcripts.messages.count == 2 }
        await harness.environment.chatService.finishQueuedOperations()

        #expect(try await harness.storedRoom(Self.room)?.unreadCount == (join == .first ? 0 : 1))
        #expect(notified == 0)
        await harness.close()
    }

    @Test func `what the user wrote in the room elsewhere comes with its join history, and only what came after counts`() async throws {
        let (harness, lastMessage) = try await joinWithHistory(.onConnect)

        for (index, nickname) in ["bob", "alice", "bob"].enumerated() {
            let stamp = lastMessage.addingTimeInterval(TimeInterval(index + 1) * 60).formatted(.iso8601)
            var message = try Self.message(type: .groupchat, from: .full(#require(FullJID(bareJID: Self.room, resourcePart: nickname))), body: "history", stampedBy: nil)
            message.element.addChild(DuckoXMPP.XMLElement(
                name: "delay", namespace: XMPPNamespaces.delay, attributes: ["from": Self.room.description, "stamp": stamp]
            ))
            await harness.environment.chatService.handleEvent(
                .roomMessageReceived(message, author: RoomAuthorIdentity(roomSupportsOccupantIDs: false)), accountID: harness.accountID
            )
        }

        #expect(await harness.transcripts.messages.map(\.isOutgoing) == [false, true, false])
        #expect(try await harness.storedRoom(Self.room)?.unreadCount == 1)
        await harness.close()
    }
}
