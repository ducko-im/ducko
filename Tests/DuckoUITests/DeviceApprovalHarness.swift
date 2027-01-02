import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoUI

/// The chat window with encrypted chats of a connected account, whose devices the user has yet to decide about. Trust On
/// First Use is off.
@MainActor
struct DeviceApprovalHarness {
    nonisolated static let alice = "alice@example.com"
    nonisolated static let bob = "bob@example.com"
    nonisolated static let carol = "carol@example.com"
    nonisolated static let room = "room@conference.example.com"

    let server: OMEMOServerFixture
    let chat: ChatWindowFixture
    let container: ChatContainerState

    var environment: AppEnvironment {
        chat.environment
    }

    /// Opens a tab for each of `chats`, the first one selected, with the room joined when it is among them. Bob and Carol
    /// are its members beside the user. `devices` names the listed devices, the account's beside this Mac's, and `approved`
    /// those the user trusts already.
    static func open(
        _ chats: [String] = [bob], devices: [String: [UInt32]], approved: [String: [UInt32]] = [:], encryptionEnabled: Bool = true
    ) async throws -> DeviceApprovalHarness {
        let server = try await OMEMOServerFixture(account: alice, devices: devices, room: room, members: [alice, bob, carol])
        let first = try #require(chats.first)
        let chat = try await ChatWindowFixture.make(
            jidString: first, type: first == room ? .groupchat : .chat, omemoServer: server, trustOnFirstUse: false, loads: false
        )
        for jid in chats.dropFirst() {
            try await chat.store.addConversation(Conversation(
                id: UUID(), accountID: chat.accountID, jid: #require(BareJID.parse(jid)), type: jid == room ? .groupchat : .chat,
                isMuted: false, unreadCount: 0, encryptionEnabled: true, createdAt: Date()
            ))
        }
        try await chat.store.updateConversation(chat.conversationID) { $0.encryptionEnabled = encryptionEnabled }
        try await chat.environment.chatService.loadConversations(for: chat.accountID)
        let container = ChatContainerState(environment: chat.environment, defaults: chat.preferences.defaults)
        let harness = DeviceApprovalHarness(server: server, chat: chat, container: container)
        for (jid, deviceIDs) in approved {
            for deviceID in deviceIDs {
                try await harness.trust(deviceID, of: jid)
            }
        }
        if chats.contains(room) {
            try await server.joinRoom(in: chat.environment)
        }
        for jid in chats {
            container.openInBackground(jid, accountID: chat.accountID)
        }
        try await eventually { try chats.allSatisfy { try harness.tab($0).conversation != nil && !harness.tab($0).isLoading } }
        return harness
    }

    /// Runs `body` with `tab`'s chat, opened as `open` does, over a server whose uploads go to the given web server, and with
    /// files named `names`.
    static func withFiles(
        _ names: [String], in tab: String = bob, devices: [String: [UInt32]], approved: [String: [UInt32]] = [:],
        _ body: (DeviceApprovalHarness, LoopbackHTTPServer, [URL]) async throws -> Void
    ) async throws {
        let web = try #require(LoopbackHTTPServer(responses: [.init(status: 201, body: [])]))
        defer { web.stop() }
        let harness = try await open([tab], devices: devices, approved: approved)
        await harness.server.transport.grantUploads(to: web.url(path: "file").absoluteString)
        try await withTemporaryDirectory { directory in
            let files = try names.map { name in
                let url = directory.appendingPathComponent(name)
                try Data(name.utf8).write(to: url)
                return url
            }
            try await body(harness, web, files)
        }
        await harness.close()
    }

    func close() async {
        container.closeAll()
        await environment.accountService.disconnect(accountID: chat.accountID)
    }

    func tab(_ jid: String = bob) throws -> ChatWindowState {
        try #require(container.state(for: ConversationKey(accountID: chat.accountID, jid: jid)))
    }

    /// Publishes `deviceIDs` as `jid`'s devices, as when they sign in on a new one, and has the account read that.
    func listDevices(_ deviceIDs: [UInt32], of jid: String) async throws {
        try server.setDevices(deviceIDs, of: jid)
        let module = try #require(await environment.accountService.connectedClient(for: chat.accountID)?.module(ofType: OMEMOModule.self))
        _ = try await module.fetchListedDevices(of: #require(BareJID.parse(jid)), forceRefresh: true)
    }

    // MARK: - Deciding

    /// Decides outside the bars, as the fingerprint sheet does.
    func trust(_ deviceID: UInt32, of jid: String) async throws {
        try await environment.omemoService.trustDevice(
            accountID: chat.accountID, peerJID: jid, deviceID: deviceID, fingerprint: server.fingerprint(of: deviceID, ownedBy: jid)
        )
    }

    func refuse(_ deviceID: UInt32, of jid: String) async throws {
        try await environment.omemoService.untrustDevice(accountID: chat.accountID, peerJID: jid, deviceID: deviceID)
    }

    /// Presses the button in the bar of `tab`'s chat.
    func decide(_ isApproved: Bool, about deviceID: UInt32, of owner: String = bob, in tab: String = bob) async throws {
        let state = try self.tab(tab)
        let row = try #require(state.deviceApproval?.rows.first { $0.device.deviceID == deviceID && $0.device.peerJID == owner })
        await state.decide(isApproved, about: [row])
    }

    // MARK: - Room Connection

    /// Has the room rejoin on connect, as one the user joined in the app does.
    func rememberRoom() async throws {
        try await chat.store.updateConversation(#require(tab(Self.room).conversation?.id)) { $0.rejoinsOnConnect = true }
        try await environment.chatService.loadConversations(for: chat.accountID)
        try await eventually { environment.bookmarksService.isBookmarkListSettled(accountID: chat.accountID) }
    }

    /// Ends the connection as the services see it, while the client under them stays.
    func loseConnection() async throws {
        try await eventually { environment.bookmarksService.isBookmarkListSettled(accountID: chat.accountID) }
        environment.accountService.connectionStates[chat.accountID] = .disconnected
        for handleEvent in [environment.chatService.handleEvent, environment.bookmarksService.handleEvent] {
            await handleEvent(.disconnected(.connectionLost("The connection was lost")), chat.accountID)
        }
    }

    /// Connects again after `loseConnection()`, with the room not joined yet.
    func reconnect(readingBookmarks: Bool = true) async throws {
        environment.accountService.connectionStates[chat.accountID] = try .connected(Self.session())
        if readingBookmarks { try await readBookmarks() }
    }

    private static func session() throws -> FullJID {
        try #require(FullJID.parse("\(alice)/fixture"))
    }

    func readBookmarks() async throws {
        try await environment.bookmarksService.handleEvent(.streamResumed(Self.session()), accountID: chat.accountID)
        try #require(environment.bookmarksService.isBookmarkListSettled(accountID: chat.accountID))
    }

    /// Asks the room to take the user in again after a reconnect.
    func joinAgain() async throws {
        try await environment.chatService.roomService.joinRoom(
            jid: #require(BareJID.parse(Self.room)), nickname: "me", accountID: chat.accountID, afresh: true
        )
    }

    /// The room takes the user in again after a reconnect.
    func admitAgain() async throws {
        let occupancy = RoomOccupancy(nickname: "me", occupants: [], subject: nil)
        try await environment.chatService.handleEvent(
            .roomJoined(room: #require(BareJID.parse(Self.room)), occupancy: occupancy, isNewlyCreated: false), accountID: chat.accountID
        )
    }

    // MARK: - Messages

    /// A message of the user's that is stored and loaded in `tab`'s chat.
    func ownMessage(_ body: String = "Lunch?", id: String = "m1", isEncrypted: Bool = true, in tab: String = bob) async throws -> ChatMessage {
        let state = try self.tab(tab)
        let message = try ChatMessage(
            id: UUID(), conversationID: #require(state.conversation?.id), stanzaID: id, serverID: tab == Self.room ? "s-\(id)" : nil,
            fromJID: Self.alice, body: body, timestamp: Date(), isOutgoing: true, isDelivered: false, isEdited: false,
            type: tab == Self.room ? "groupchat" : "chat", isEncrypted: isEncrypted
        )
        await chat.transcripts.addMessage(message)
        await state.refreshMessages()
        return message
    }

    /// A failed upload of `file` in `tab`'s chat, which Retry sends again.
    func failedUpload(of file: URL, in tab: String = bob) async throws -> UUID {
        let service = environment.fileTransferService
        let id = try service.queueUpload(url: file, in: #require(self.tab(tab).conversation), accountID: chat.accountID)
        _ = await service.cancelTransfer(id: id)
        return id
    }

    /// Has `store` run as something that arrives from Bob, such as from another of the user's devices. What waits for
    /// arrivals waits for it.
    func queueArrival(_ store: @escaping @MainActor () async throws -> Void) throws {
        let peer = try ArrivalPeer(accountID: chat.accountID, jid: #require(BareJID.parse(Self.bob)))
        _ = environment.chatService.enqueueOperation(on: .arrivals(peer), accountID: chat.accountID, store)
    }

    /// The messages that went out, each as the devices it was encrypted for, or as "in the clear".
    func sent() async -> [String] {
        await server.sentRecipients().map { recipients in
            recipients?.values.joined().sorted().map(String.init).joined(separator: " ") ?? "in the clear"
        }
    }

    /// The texts that were sent and stored, without those of `ownMessage`.
    func storedBodies() async -> [String] {
        await chat.transcripts.messages.map(\.body).filter { $0 != "Lunch?" }
    }

    /// Gives a repeat that should not come the time to come.
    func settle() async throws {
        try await Task.sleep(for: .milliseconds(200))
    }
}
