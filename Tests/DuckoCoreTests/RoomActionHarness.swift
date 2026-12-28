import DuckoTestSupport
import Foundation
import struct os.OSAllocatedUnfairLock
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let room = BareJID(localPart: "room", domainPart: "conference.example.com")!
private let otherRoom = BareJID(localPart: "other", domainPart: "conference.example.com")!

let privatePEPInfo = "<identity category='pubsub' type='pep'/><feature var='http://jabber.org/protocol/pubsub#publish-options'/>"

/// A bookmarks node item for `jid`, with `extensions` inside the conference's `<extensions/>` child when given.
func bookmarkItem(_ jid: BareJID, autojoin: Bool, password: String? = nil, extensions: String? = nil) -> String {
    let autojoinAttribute = autojoin ? " autojoin='true'" : ""
    let passwordElement = password.map { "<password>\($0)</password>" } ?? ""
    let extensionsElement = extensions.map { "<extensions>\($0)</extensions>" } ?? ""
    return "<item id='\(jid)'><conference xmlns='urn:xmpp:bookmarks:1'\(autojoinAttribute)>\(passwordElement)\(extensionsElement)</conference></item>"
}

func selfPresence(in room: BareJID, statusCodes: [Int] = [110], type: String? = nil) -> String {
    let typeAttribute = type.map { " type='\($0)'" } ?? ""
    let statuses = statusCodes.map { "<status code='\($0)'/>" }.joined()
    return "<presence from='\(room)/alice'\(typeAttribute)><x xmlns='http://jabber.org/protocol/muc#user'>"
        + "<item affiliation='member' role='participant'/>\(statuses)</x></presence>"
}

func isJoin(of room: BareJID) -> @Sendable (String) -> Bool {
    { $0.hasPrefix("<presence") && $0.contains("to=\"\(room)/alice\"") && !$0.contains("type=\"unavailable\"") }
}

/// A real `AppEnvironment` whose account connects over one `MockTransport` per connection, to a server that keeps its
/// bookmarks as `ScriptedBookmarkServer` does.
@MainActor
final class ActionHarness {
    let transports: [MockTransport]
    let server: ScriptedBookmarkServer
    let store = MockPersistenceStore()
    let transcripts = MockTranscriptStore()
    let environment: AppEnvironment
    private(set) var accountID = UUID()
    private var connections = 0

    init(
        script: ScriptedBookmarkServer.Script = .init(ownInfo: privatePEPInfo), bookmarks: [String] = [],
        connections: Int = 1, answeringDiscoOf rooms: [BareJID] = [room, otherRoom]
    ) async {
        let transports = (0 ..< connections).map { _ in MockTransport() }
        let server = ScriptedBookmarkServer(script, items: bookmarks)
        for transport in transports {
            await server.serve(on: transport)
            for joinable in rooms {
                await transport.answerDiscoInfo(of: joinable.description)
            }
        }
        let next = OSAllocatedUnfairLock(initialState: 0)
        let factory = MockXMPPClientFactory(
            // A retry after the test's own connections gets a transport nobody answers.
            transportForAccount: { _ in
                let index = next.withLock { index in defer { index += 1 }; return index }
                return transports.indices.contains(index) ? transports[index] : MockTransport()
            },
            modulesForAccount: { _ in [ServiceDiscoveryModule(), PEPModule(), MUCModule(), PresenceModule()] }
        )
        self.transports = transports
        self.server = server
        self.environment = AppEnvironment(store: store, transcripts: transcripts, credentialStore: MockCredentialStore(), clientFactory: factory)
        self.accountID = await (try? environment.accountService.createAccount(jidString: testJIDString, host: "example.com", port: 5222, requireTLS: false)) ?? accountID
    }

    var transport: MockTransport {
        transports[connections - 1]
    }

    /// Connects on the next transport, without waiting for the sign-in pass.
    func connect() async throws {
        let transport = transports[connections]
        connections += 1
        let connection = Task { try await self.environment.accountService.connect(accountID: self.accountID, password: "secret") }
        await simulateNoTLSConnect(transport)
        try await connection.value
        try await awaitConnected(accountID, on: environment.accountService)
    }

    func awaitSettled() async throws {
        try await eventually { self.environment.bookmarksService.isBookmarkListSettled(accountID: self.accountID) }
    }

    func awaitSignInPass() async throws {
        try await eventually { self.environment.bookmarksService.completedSignInPass.contains(self.accountID) }
    }

    /// Has the room confirm the join of `room` that went out on the current transport.
    func completeJoin(of room: BareJID) async throws {
        _ = try await sentStanza(on: transport, matching: isJoin(of: room))
        await transport.simulateReceive(selfPresence(in: room))
        try await eventually { self.membership(of: room) == .joined }
    }

    func membership(of room: BareJID) -> RoomMembership? {
        environment.chatService.roomMembership(forRoomJIDString: room.description, accountID: accountID)
    }

    func joins(of room: BareJID, on transport: MockTransport) async -> Int {
        await transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }.count(where: isJoin(of: room))
    }

    func storedRoom(_ room: BareJID) async throws -> Conversation? {
        try await store.fetchConversation(jid: room.description, type: .groupchat, accountID: accountID, importSourceJID: nil)
    }

    func addRoom(_ room: BareJID, rejoinsOnConnect: Bool, nickname: String = "alice", destruction: RoomDestruction? = nil) async {
        await store.addConversation(Conversation(
            id: UUID(), accountID: accountID, jid: room, type: .groupchat, isMuted: false, unreadCount: 0,
            roomNickname: nickname, rejoinsOnConnect: rejoinsOnConnect, roomDestruction: destruction, createdAt: Date()
        ))
    }

    /// Stores one message in the stored room's transcript, and returns the id of the room's conversation.
    @discardableResult
    func addHistory(to room: BareJID) async throws -> UUID {
        let id = try #require(try await storedRoom(room)?.id)
        await transcripts.addMessage(ChatMessage(
            id: UUID(), conversationID: id, fromJID: "bob", body: "history", timestamp: Date(), isOutgoing: false,
            isDelivered: false, isEdited: false, type: "groupchat"
        ))
        return id
    }

    func publishes(on transport: MockTransport) async -> Int {
        await transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }.count { $0.contains("<publish ") }
    }

    /// Hands the account a notification that its bookmark for `room` now reads `autojoin`, and waits until it is handled.
    func deliverBookmarkPush(_ room: BareJID, autojoin: Bool) async throws {
        let attributes = autojoin ? ["autojoin": "true"] : [:]
        let conference = DuckoXMPP.XMLElement(name: "conference", namespace: XMPPNamespaces.bookmarks2, attributes: attributes)
        let push = try XMPPEvent.pepItemsPublished(
            from: #require(BareJID.parse(testJIDString)), node: XMPPNamespaces.bookmarks2, items: [PEPItem(id: room.description, payload: conference)]
        )
        await environment.bookmarksService.handleEvent(push, accountID: accountID)
    }

    /// Hands the account a notification that its bookmark with item id `itemID` was retracted, and waits until it is
    /// handled.
    func deliverBookmarkRetraction(_ itemID: String) async throws {
        let retraction = try XMPPEvent.pepItemsRetracted(from: #require(BareJID.parse(testJIDString)), node: XMPPNamespaces.bookmarks2, itemIDs: [itemID])
        await environment.bookmarksService.handleEvent(retraction, accountID: accountID)
    }

    /// Joins `room` through the Join room action, has the room confirm the join it sends, and returns the outcome.
    func joinThroughAction(_ room: BareJID) async throws -> RoomActionOutcome {
        let earlier = await joins(of: room, on: transport)
        let environment = environment
        let accountID = accountID
        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        try await eventually { await self.joins(of: room, on: self.transport) > earlier }
        await transport.simulateReceive(selfPresence(in: room))
        try await eventually { self.membership(of: room) == .joined }
        return try await join.value
    }

    /// Hands the account the resumption of its stream, and waits until it is handled.
    func deliverStreamResumed() async throws {
        try await environment.bookmarksService.handleEvent(.streamResumed(#require(FullJID.parse(testJIDString + "/ducko"))), accountID: accountID)
    }

    /// Joins `room` without touching its bookmark, as a self-ping rejoin does, and has the room confirm it.
    func joinLeavingBookmark(_ room: BareJID) async throws {
        try await environment.chatService.joinRoom(jid: room, nickname: "alice", accountID: accountID)
        await transport.simulateReceive(selfPresence(in: room))
        try await eventually { self.membership(of: room) == .joined }
    }

    /// Waits for a send that `blockSends(where:)` holds, and fails the test when none comes.
    func awaitBlockedSend() async throws {
        let transport = transport
        try #require(try await boundedOutcome { await transport.waitForBlockedSend() } != nil, "Nothing was held")
    }

    /// How many operations the bookmark queue of `room` holds, the running one included.
    func queuedBookmarkOperations(_ room: BareJID) -> Int {
        environment.bookmarksService.queuedBookmarkOperationsForTesting(room, accountID: accountID)
    }

    /// The kept bookmark's auto-join for `room`, or nil without one.
    func keptAutojoin(_ room: BareJID) -> Bool? {
        environment.bookmarksService.bookmarks(accountID: accountID).first { $0.jidString == room.description }?.autojoin
    }

    /// Whether the server's bookmark for `room` asks for auto-join, or nil without one.
    func serverAutojoin(_ room: BareJID) -> Bool? {
        server.item(room.description).map { $0.contains("autojoin='true'") || $0.contains("autojoin=\"true\"") }
    }

    func close() async {
        await environment.accountService.disconnect(accountID: accountID)
        await environment.shutdown(within: .seconds(2))
    }
}

/// The account's request for its server's copy of one bookmark.
func isBookmarkReadBack(_ stanza: String) -> Bool {
    stanza.contains("<items ") && stanza.contains("<item ") && stanza.contains(XMPPNamespaces.bookmarks2)
}
