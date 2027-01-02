import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

let sendContact = BareJID(localPart: "bob", domainPart: "example.com")!
let sendRoom = BareJID(localPart: "room", domainPart: "conference.example.com")!

/// The ways a message goes out that are followed until the server acknowledges them.
enum SendRoute: CaseIterable {
    case direct, encrypted, privateChat, room, encryptedRoom

    var isEncrypted: Bool {
        self == .encrypted || self == .encryptedRoom
    }

    var isInRoom: Bool {
        self == .room || self == .encryptedRoom
    }
}

/// How a server takes a sign-in.
enum SessionStart {
    /// It starts a session. With `isResumable` false, the session cannot be resumed once its connection is lost.
    case fresh(isResumable: Bool = true)
    case withoutStreamManagement
    /// It resumes the session it was asked for, having received the first `received` of its unacknowledged messages.
    case resumed(received: Int)
    /// It refuses the resume and starts a session. It tells how many of the lost session's messages it received, or
    /// nothing when `received` is nil.
    case refusedResume(received: Int?)
}

/// An account in a real `AppEnvironment`, signing in on `transports` in turn. Nothing reconnects it by itself. A server
/// acknowledges only what a test has it acknowledge.
@MainActor
final class SendSessionHarness {
    let environment: AppEnvironment
    let store = MockPersistenceStore()
    let transports: [MockTransport]
    let accountID: UUID
    /// The messages handed to `ChatService.onSendUnconfirmed`, by body.
    private(set) var unconfirmed: [String] = []
    private let transcripts: any TranscriptStore
    private let factory: SendSessionFactory

    var chat: ChatService {
        environment.chatService
    }

    var accounts: AccountService {
        environment.accountService
    }

    /// With `callEngine`, the account can take calls, and the server has the contact in its roster.
    init(transcripts: any TranscriptStore, sessions: Int = 1, encrypts: Bool = false, callEngine: (any CallMediaEngine)? = nil) async throws {
        self.transcripts = transcripts
        self.transports = (0 ..< sessions).map { _ in MockTransport() }
        self.factory = try SendSessionFactory(transports: transports, encrypts: encrypts)
        let omemoStore = MockOMEMOStore()
        self.environment = AppEnvironment(
            store: store, transcripts: transcripts, credentialStore: MockCredentialStore(), omemoStore: omemoStore,
            trustOnFirstUse: { true }, clientFactory: factory, callEngine: callEngine
        )
        self.accountID = try await environment.accountService.createAccount(jidString: testJIDString, host: "example.com", port: 5222, requireTLS: false)
        accounts.reconnectDelay = { _ in .seconds(600) }
        chat.featureSource = FixedFeatureSource.archiving(roomFeatures: [XMPPNamespaces.mucNonAnonymous])
        try await omemoStore.saveTrust(OMEMOTrust(
            accountJID: testJIDString, peerJID: sendContact.description, deviceID: 200, fingerprint: "", trustLevel: .trusted
        ))
        for (jid, type) in [(sendContact, Conversation.ConversationType.chat), (sendRoom, .groupchat)] {
            await store.addConversation(Conversation(
                id: UUID(), accountID: accountID, jid: jid, type: type, isMuted: false, unreadCount: 0,
                roomNickname: type == .groupchat ? "alice" : nil, encryptionEnabled: encrypts, createdAt: Date()
            ))
        }
        chat.onSendUnconfirmed = { [weak self] message, _ in self?.unconfirmed.append(message.body) }
    }

    // MARK: - Sessions

    /// Signs in on the transport `index`, whose server takes it as `start` says, and waits until the account counts as
    /// connected.
    func signIn(on index: Int = 0, _ start: SessionStart = .fresh()) async throws {
        let transport = transports[index]
        let connecting = Task { try await self.accounts.connect(accountID: self.accountID, password: "secret") }
        let features = if case .withoutStreamManagement = start { testFeaturesBind } else { testFeaturesBindWithSM }
        await authenticate(on: transport, postAuthFeatures: features)
        switch start {
        case let .fresh(isResumable):
            await bindAwaitingEnable(on: transport, sentBefore: 3)
            let resumption = isResumable ? " id='session-\(index)' max='300'" : ""
            await transport.simulateReceive("<enabled xmlns='urn:xmpp:sm:3'\(resumption)/>")
        case .withoutStreamManagement:
            await transport.waitForSent(count: 4)
            await transport.simulateReceive(testBindResult)
        case let .resumed(received):
            let carried = try await resumeRequest(on: transport)
            await transport.simulateReceive("<resumed xmlns='urn:xmpp:sm:3' previd='\(carried.resumptionId)' h='\(Self.h(receiving: received, of: carried))'/>")
        case let .refusedResume(received):
            let carried = try await resumeRequest(on: transport)
            let h = received.map { " h='\(Self.h(receiving: $0, of: carried))'" } ?? ""
            await transport.simulateReceive(refusal(h: h))
            await bindAwaitingEnable(on: transport, sentBefore: 4)
            await transport.simulateReceive("<enabled xmlns='urn:xmpp:sm:3' id='session-\(index)' max='300'/>")
        }
        try #require(try await boundedOutcome(timeout: arrivalTimeout) { try await connecting.value } != nil)
        try await awaitConnected(accountID, on: accounts)
    }

    /// Signs in on the transport `index`, whose server refuses the resume and then drops the connection.
    func failSignIn(on index: Int) async throws {
        let transport = transports[index]
        let connecting = Task { try await self.accounts.connect(accountID: self.accountID, password: "secret") }
        await authenticate(on: transport, postAuthFeatures: testFeaturesBindWithSM)
        _ = try await resumeRequest(on: transport)
        await transport.simulateReceive(refusal(h: ""))
        await transport.waitForSent(count: 5) // bind IQ
        await transport.simulateDisconnect()
        try #require(await boundedFailure(of: connecting, timeout: arrivalTimeout) != nil)
    }

    /// Cuts the connection on the transport `index` and waits until the account has lost its client.
    func drop(_ index: Int = 0) async throws {
        await transports[index].simulateDisconnect()
        try await eventually { self.accounts.client(for: self.accountID) == nil }
    }

    /// Disconnects as the user does. The server on the transport `index` acknowledges everything as the session closes, or
    /// closes the stream without an answer.
    func disconnect(from index: Int = 0, acknowledging: Bool) async throws {
        await answerClose(on: index, acknowledging: acknowledging)
        try #require(try await boundedOutcome(timeout: arrivalTimeout) { await self.accounts.disconnect(accountID: self.accountID) } != nil)
    }

    /// Has the server on the transport `index` answer the request for a last acknowledgement a closing session sends.
    func answerClose(on index: Int = 0, acknowledging: Bool) async {
        if acknowledging {
            await transports[index].ackSyncRequests(from: factory.streamManagement(index))
        } else {
            await transports[index].autoReply { $0.hasPrefix("<r ") ? "</stream:stream>" : nil }
        }
    }

    /// Parks the closing of the session on the transport `index` before it sends anything, while its client still takes
    /// messages.
    func holdClose(of index: Int = 0) async -> CloseHold {
        await factory.closeHold(index)
    }

    func close() async {
        for index in transports.indices {
            await answerClose(on: index, acknowledging: false)
        }
        await accounts.disconnect(accountID: accountID)
        await environment.shutdown(within: .seconds(2))
    }

    /// The `h` of a server that received the first `count` of the content messages `state` still holds.
    private static func h(receiving count: Int, of state: SMResumeState) -> UInt32 {
        let base = state.outgoingCounter - UInt32(state.outgoingQueue.count)
        guard count > 0 else { return base }
        let messages = state.outgoingQueue.indices.filter { index in
            let stanza = state.outgoingQueue[index]
            return stanza.name == "message" && (stanza.child(named: "body") != nil || stanza.child(named: "encrypted") != nil)
        }
        return base + UInt32(messages[count - 1] + 1)
    }

    private func refusal(h: String) -> String {
        "<failed xmlns='urn:xmpp:sm:3'\(h)><item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></failed>"
    }

    /// Waits for the client's `<resume/>` and returns what it asked to resume.
    private func resumeRequest(on transport: MockTransport) async throws -> SMResumeState {
        _ = try await sentStanza(on: transport, containing: "<resume ")
        return try #require(await factory.lastResuming?.streamManagement)
    }

    // MARK: - Messages

    /// Joins the room on the transport `index`, in which the user is `alice`.
    func joinRoom(on index: Int = 0) async throws {
        try await chat.joinRoom(jid: sendRoom, nickname: "alice", accountID: accountID)
        await transports[index].simulateReceive(
            "<presence from='\(sendRoom)/alice'><x xmlns='http://jabber.org/protocol/muc#user'>"
                + "<item affiliation='member' role='participant'/><status code='110'/></x></presence>"
        )
        try await eventually { self.chat.roomMembership(forRoomJIDString: sendRoom.description, accountID: self.accountID) == .joined }
    }

    func send(_ body: String, by route: SendRoute = .direct) async throws {
        switch route {
        case .direct, .encrypted:
            try await chat.sendMessage(to: sendContact, body: body, accountID: accountID)
        case .privateChat:
            let conversation = try await chat.openMUCPMConversation(roomJIDString: sendRoom.description, nickname: "carol", accountID: accountID)
            try await chat.sendMessage(body, in: conversation, accountID: accountID)
        case .room, .encryptedRoom:
            try await chat.sendGroupMessage(to: sendRoom, body: body, accountID: accountID)
        }
    }

    /// Has the server on the transport `index` acknowledge the first `count` messages it has not acknowledged yet.
    func acknowledge(_ count: Int, on index: Int = 0) async throws {
        let state = try #require(await factory.streamManagement(index).resumeState)
        await transports[index].simulateReceive("<a xmlns='urn:xmpp:sm:3' h='\(Self.h(receiving: count, of: state))'/>")
    }

    /// The stanza that carried a message out on the transport `index`, without the request for its acknowledgement.
    func sentMessage(on index: Int = 0) async throws -> String {
        let written = try await sentStanza(on: transports[index], containing: "<message")
        return try String(written[..<#require(written.range(of: "</message>")).upperBound])
    }

    func hasSentMessage(on index: Int) async -> Bool {
        await transports[index].sentBytes.contains { String(decoding: $0, as: UTF8.self).hasPrefix("<message") }
    }

    /// Waits until everything known about how sends ended is stored and reported.
    func awaitSettlements() async throws {
        try await eventually { self.chat.pendingSendSettlements.isEmpty }
    }

    /// Runs a catch-up on the transport `index`, whose archives hold `entries`. Returns where it starts reading the
    /// account's own archive and the room's.
    func catchUp(on index: Int, returning entries: [ArchivedSend]) async throws -> (chats: Date?, room: Date?) {
        let catchUp = Task { await self.chat.syncRecentHistory(accountID: self.accountID) }
        var answered: Set<String> = []
        var starts: (chats: Date?, room: Date?) = (nil, nil)
        for _ in 0 ..< 2 {
            let query = try await nextArchiveQuery(on: transports[index], answered: &answered)
            let isRoom = query.iq.contains("to=\"\(sendRoom)\"")
            let start = try query.iq.firstMatch(of: /\d{4}-\d\d-\d\dT[\d:]+Z/).map { try Date($0.output, strategy: .iso8601) }
            if isRoom { starts.room = start } else { starts.chats = start }
            for entry in entries where entry.isInRoom == isRoom {
                await transports[index].simulateReceive(entry.result(queryID: query.queryID))
            }
            let from = isRoom ? " from='\(sendRoom)'" : ""
            await transports[index].simulateReceive("<iq type='result' id='\(query.iqID)'\(from)><fin xmlns='urn:xmpp:mam:2' complete='true'/></iq>")
        }
        try #require(await boundedResult(of: catchUp, timeout: arrivalTimeout) != nil)
        return starts
    }

    /// The message stored with `body`, as `transcripts` or the harness's own store has it.
    func stored(_ body: String, in transcripts: (any TranscriptStore)? = nil) async throws -> ChatMessage? {
        for conversation in try await store.fetchConversations(for: accountID) {
            let messages = try await (transcripts ?? self.transcripts).fetchMessages(for: conversation.id, before: nil, limit: 50)
            if let match = messages.first(where: { $0.body == body }) { return match }
        }
        return nil
    }

    /// What a chat shows of the message stored with `body`.
    func shownState(of body: String) async throws -> ChatMessage.SendState? {
        let message = try #require(try await stored(body))
        return message.sendState(live: chat.liveSendState(messageID: message.id))
    }
}

/// One of the user's own messages as an archive returns it, known to it as `archive-<id>`.
struct ArchivedSend {
    let id: String
    let body: String
    let isInRoom: Bool
    let sentAt: Date

    init(_ message: ChatMessage) throws {
        self.id = try #require(message.stanzaID)
        self.body = message.body
        self.isInRoom = message.type == "groupchat"
        self.sentAt = message.timestamp
    }

    func result(queryID: String) -> String {
        let archive = isInRoom ? " from='\(sendRoom)'" : ""
        let message = isInRoom
            ? "<message xmlns='jabber:client' type='groupchat' from='\(sendRoom)/alice' id='\(id)'><body>\(body)</body></message>"
            : "<message xmlns='jabber:client' type='chat' from='\(testJIDString)/ducko' to='\(sendContact)' id='\(id)'><body>\(body)</body></message>"
        return "<message\(archive)><result xmlns='urn:xmpp:mam:2' queryid='\(queryID)' id='archive-\(id)'><forwarded xmlns='urn:xmpp:forward:0'>"
            + "<delay xmlns='urn:xmpp:delay' stamp='\(sentAt.formatted(.iso8601))'/>\(message)</forwarded></result></message>"
    }
}

/// Holds an outgoing message while its body is filtered, so before it is stored.
struct OutgoingHold: MessageFilter {
    let priority = 1000
    let entered = AsyncSemaphore()
    let release = AsyncSemaphore()

    func filter(_ content: MessageContent, direction: FilterDirection, context _: FilterContext) async -> MessageContent {
        guard direction == .outgoing else { return content }
        await entered.signal()
        await release.wait()
        return content
    }
}

/// Once armed, parks a requested disconnect before it sends anything.
actor CloseHold: XMPPModule {
    let entered = AsyncSemaphore()
    let release = AsyncSemaphore()
    private var isArmed = false

    func arm() {
        isArmed = true
    }

    nonisolated func setUp(_: ModuleContext) {}

    func prepareForDisconnect() async {
        guard isArmed else { return }
        await entered.signal()
        await release.wait()
    }
}

/// Builds each client on the next transport, with fresh modules seeded from what the lost client left behind. With
/// `encrypts`, the account is device 100 and the contact, who is also the room's member, has device 200.
private actor SendSessionFactory: XMPPClientFactory {
    private let transports: [MockTransport]
    private let ownKeys: OMEMOModule.OMEMOIdentityData?
    private let server: EncryptedSendHarness.ServerFixture?
    private var modules: [(streamManagement: StreamManagementModule, closeHold: CloseHold)] = []
    private(set) var lastResuming: StreamResumeContext?

    @MainActor
    init(transports: [MockTransport], encrypts: Bool) throws {
        self.transports = transports
        guard encrypts else {
            self.ownKeys = nil
            self.server = nil
            return
        }
        self.ownKeys = try EncryptedSendHarness.device(100, preKeyID: 1).keys
        self.server = try EncryptedSendHarness.ServerFixture(
            bundles: ["200": EncryptedSendHarness.device(200, preKeyID: 7).bundle.xmlString], legacyBundles: [:], ownDevices: nil, contactDevices: [200],
            roomMembers: [sendContact.description], deviceLists: [:], legacyDeviceLists: [:], failingContactList: nil
        )
    }

    func streamManagement(_ index: Int) -> StreamManagementModule {
        modules[index].streamManagement
    }

    func closeHold(_ index: Int) async -> CloseHold {
        await modules[index].closeHold.arm()
        return modules[index].closeHold
    }

    func makeClient(
        account: Account, secret: SignInSecret, resuming: StreamResumeContext?, requireTLSOverride _: Bool?, services: ClientServices
    ) async -> (XMPPClient, StreamManagementModule) {
        let transport = transports[modules.count]
        lastResuming = resuming
        var builder = XMPPClientBuilder(domain: account.jid.domainPart, username: account.jid.localPart ?? "", secret: secret)
        builder.withTransport(transport)
        builder.withRequireTLS(false)
        builder.withAllowsPLAIN(true)
        let sm = StreamManagementModule(previousState: resuming?.streamManagement)
        builder.withModule(sm)
        builder.withInterceptor(sm)
        let muc = MUCModule(resuming: resuming?.rooms)
        builder.withModule(ChatModule(mucModule: muc))
        builder.withModule(muc)
        builder.withModule(ReceiptsModule())
        builder.withModule(MAMModule())
        if let ownKeys, let server {
            let pep = PEPModule()
            let omemo = OMEMOModule(pepModule: pep, mucModule: muc)
            omemo.configureIdentity(ownKeys)
            builder.withModule(pep)
            builder.withModule(omemo)
            await transport.autoReply { EncryptedSendHarness.reply(to: $0, server: server) }
        }
        if let callSessions = services.callSessions {
            let calls = JingleCallModule(sessions: callSessions)
            builder.withModule(calls)
            builder.withModule(JingleModule(callModule: calls))
            builder.withModule(RosterModule())
            await transport.autoReply { stanza in
                guard stanza.contains("jabber:iq:roster"), stanza.contains("type=\"get\""), let id = extractIQID(from: stanza) else { return nil }
                return "<iq type='result' id='\(id)'><query xmlns='jabber:iq:roster'><item jid='\(sendContact)' subscription='both'/></query></iq>"
            }
        }
        // A join waits for the room's features.
        await transport.answerDiscoInfo(of: sendRoom.description, features: [XMPPNamespaces.mucNonAnonymous])
        let hold = CloseHold()
        builder.withModule(hold)
        modules.append((sm, hold))
        return await (builder.build(), sm)
    }
}
