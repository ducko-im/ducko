import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let account = BareJID.parse(testJIDString)!
private let contact = BareJID(localPart: "bob", domainPart: "example.org")!
private let room = BareJID(localPart: "room", domainPart: "conference.example.com")!
private let bobAuthor = RoomAuthorIdentity(roomSupportsOccupantIDs: true, occupantID: "occupant-bob")

/// Events of one chat take effect in the order they arrive, sent through the account service as a client's are.
@MainActor
struct ChatServiceArrivalOrderTests {
    private let store = MockPersistenceStore()
    private let transcripts = MockTranscriptStore()
    private let omemoStore = MockOMEMOStore()
    private let environment: AppEnvironment
    private let accountID: UUID

    private var chatService: ChatService {
        environment.chatService
    }

    init() async throws {
        self.environment = AppEnvironment(
            store: store, transcripts: transcripts, credentialStore: NullCredentialStore(), omemoStore: omemoStore,
            trustOnFirstUse: { true }
        )
        self.accountID = try await environment.accountService.createAccount(jidString: testJIDString)
        environment.chatService.featureSource = FixedFeatureSource.archiving(roomFeatures: [XMPPNamespaces.occupantID])
    }

    enum Place: CaseIterable {
        case direct, room, privateChat

        var sender: JID {
            self == .direct ? JID.parse("\(contact)/phone")! : JID.parse("\(DuckoCoreTests.room)/bob")!
        }

        var type: XMPPMessage.MessageType {
            self == .room ? .groupchat : .chat
        }

        var author: RoomAuthorIdentity? {
            self == .direct ? nil : bobAuthor
        }
    }

    enum Route: CaseIterable {
        case clear, encrypted, carbon
    }

    enum Change: CaseIterable {
        case correction, retraction, reaction, moderation

        func holds(for message: ChatMessage) -> Bool {
            switch self {
            case .correction: message.body == "fixed"
            case .retraction, .moderation: message.isRetracted
            case .reaction: message.shownReactions.map(\.emoji) == ["👍"]
            }
        }
    }

    // MARK: - Events

    private func stanza(
        _ id: String, in place: Place, from sender: JID? = nil, body: String? = nil, elements: [DuckoXMPP.XMLElement] = []
    ) -> XMPPMessage {
        var message = XMPPMessage(type: place.type, to: .bare(account), id: id)
        message.from = sender ?? place.sender
        message.body = body
        message.element.addChild(DuckoXMPP.XMLElement(
            name: "stanza-id", namespace: XMPPNamespaces.stanzaID,
            attributes: ["id": "s-\(id)", "by": place == .room ? room.description : account.description]
        ))
        if place != .direct {
            message.element.addChild(DuckoXMPP.XMLElement(name: "occupant-id", namespace: XMPPNamespaces.occupantID, attributes: ["id": "occupant-bob"]))
        }
        for element in elements {
            message.element.addChild(element)
        }
        return message
    }

    private func encrypted(_ message: XMPPMessage, author: RoomAuthorIdentity?) -> XMPPEvent {
        var outer = message
        outer.body = nil
        outer.element.addChild(DuckoXMPP.XMLElement(name: "encrypted", namespace: XMPPNamespaces.omemo))
        let decrypted = OMEMODecryptedMessage(message: message, sentTime: nil, senderJID: contact, senderDeviceID: 1)
        return .omemoEncryptedMessageReceived(message: outer, outcome: .decrypted(decrypted), roomAuthor: author)
    }

    private func message(_ id: String, in place: Place = .direct, from sender: JID? = nil, body: String? = nil, by route: Route = .clear) -> XMPPEvent {
        let message = stanza(id, in: place, from: sender, body: body ?? id)
        switch route {
        case .clear:
            return switch place {
            case .direct: .messageReceived(message)
            case .room: .roomMessageReceived(message, author: place.author)
            case .privateChat: .mucPrivateMessageReceived(message, author: place.author)
            }
        case .encrypted: return encrypted(message, author: place.author)
        case .carbon: return .messageCarbonReceived(ForwardedMessage(message: message, timestamp: nil))
        }
    }

    /// The change of the message sent as `id`.
    private func event(_ change: Change, of id: String, in place: Place, by route: Route = .clear) -> XMPPEvent {
        let targetID = place == .room && change != .correction ? "s-\(id)" : id
        let element: DuckoXMPP.XMLElement
        switch change {
        case .correction: element = DuckoXMPP.XMLElement(name: "replace", namespace: XMPPNamespaces.messageCorrect, attributes: ["id": id])
        case .retraction: element = DuckoXMPP.XMLElement(name: "retract", namespace: XMPPNamespaces.messageRetract, attributes: ["id": targetID])
        case .reaction: element = MessageReactions(to: targetID, emojis: ["👍"]).element
        case .moderation: return .moderation(originalID: targetID, moderator: "mod", room: room)
        }
        let message = stanza("change-\(id)", in: place, body: change == .correction ? "fixed" : nil, elements: [element])
        switch route {
        case .clear:
            return switch change {
            case .correction: .correction(originalID: id, newBody: "fixed", from: place.sender, messageType: place.type, roomAuthor: place.author)
            case .retraction, .moderation: .retraction(originalID: targetID, from: place.sender, messageType: place.type, roomAuthor: place.author)
            case .reaction: .messageReacted(targetID: targetID, emojis: ["👍"], message: message, roomAuthor: place.author)
            }
        case .encrypted: return encrypted(message, author: place.author)
        case .carbon: return .messageCarbonReceived(ForwardedMessage(message: message, timestamp: nil))
        }
    }

    // MARK: - Helpers

    private func receive(_ events: XMPPEvent...) {
        for event in events {
            environment.accountService.onEvent?(event, accountID)
        }
    }

    /// Receives `first`, holds it in its first lookup, and lets `rest` get as far as they can before it goes on.
    private func receive(_ first: XMPPEvent, heldIn place: Place, before rest: [XMPPEvent]) async {
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        if place == .room {
            await store.installFetchConversationGate(entered: entered, release: release)
        } else {
            await store.installFetchConversationsGate(entered: entered, release: release)
        }
        receive(first)
        await entered.wait()
        for event in rest {
            receive(event)
        }
        await leaveTimeForUnwantedWork()
        await release.signal()
        await settle()
    }

    /// Waits until what was received before is taken up: its tasks, which start in the order they were received, and then what
    /// they queued.
    private func settle() async {
        await Task { @MainActor in }.value
        await environment.shutdown(within: .seconds(5))
        #expect(chatService.chatQueues.isEmpty)
    }

    @discardableResult
    private func addConversation(_ place: Place, unreadCount: Int = 0) async -> Conversation {
        let conversation = Conversation(
            id: UUID(), accountID: accountID, jid: place == .direct ? contact : room, type: place == .room ? .groupchat : .chat, isMuted: false,
            unreadCount: unreadCount, roomNickname: place == .room ? "me" : nil, roomOccupantID: place == .room ? "occupant-me" : nil,
            occupantNickname: place == .privateChat ? "bob" : nil, createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        await store.addConversation(conversation)
        return conversation
    }

    private func storedMessages() async throws -> [ChatMessage] {
        var stored: [ChatMessage] = []
        for message in await transcripts.messages {
            try await stored.append(#require(transcripts.findMessage(id: message.id, conversationID: message.conversationID)))
        }
        return stored
    }

    // MARK: - Changes

    @Test(arguments: Place.allCases, [Change.correction, .retraction, .reaction])
    func `a change right behind its message applies`(place: Place, change: Change) async throws {
        try await chatService.loadConversations(for: accountID)
        for route in Route.allCases where place != .room || route != .carbon {
            // A private chat is told from a contact's by the room.
            if place != .direct { await addConversation(.room) }
            let id = "\(route)"
            await receive(message(id, in: place, by: route), heldIn: place, before: [event(change, of: id, in: place, by: route)])

            let stored = try #require(try await storedMessages().last)
            #expect(change.holds(for: stored), "\(route)")
        }
        #expect(await transcripts.messages.count == (place == .room ? 2 : 3))
    }

    @Test func `a moderation right behind its message applies`() async throws {
        await addConversation(.room)
        await receive(message("m1", in: .room), heldIn: .room, before: [event(.moderation, of: "m1", in: .room)])

        #expect(try await storedMessages().map(\.isRetracted) == [true])
    }

    // MARK: - Bursts

    @Test(arguments: Place.allCases)
    func `a burst is stored in order when its first message is held in its lookup, plain and encrypted ones mixed`(place: Place) async throws {
        await addConversation(place)
        if place == .privateChat { await addConversation(.room) }
        // The last-but-one ends without storing anything.
        await receive(message("m1", in: place), heldIn: place, before: [
            message("m2", in: place, by: .encrypted), message("m3", in: place), message("m3", in: place), message("m4", in: place, by: .encrypted)
        ])

        #expect(try await storedMessages().map(\.body) == ["m1", "m2", "m3", "m4"])
    }

    @Test func `another contact's message is not held up`() async throws {
        await addConversation(.direct)
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        await store.installConversationWriteGate(entered: entered, release: release)
        receive(message("m1"))
        await entered.wait()
        receive(message("m2"), message("other", from: JID.parse("carol@example.org/phone")))

        try await eventually { await transcripts.messages.contains { $0.body == "other" } }
        #expect(await !transcripts.messages.contains { $0.body == "m2" })
        await release.signal()
        await settle()
    }

    @Test func `a displayed marker on its way holds no later message`() async throws {
        let transport = MockTransport()
        let environment = AppEnvironment(
            store: MockPersistenceStore(), transcripts: transcripts, credentialStore: MockCredentialStore(),
            clientFactory: MockXMPPClientFactory(transport: transport, modules: [ReceiptsModule()])
        )
        let accountID = try await environment.accountService.createAccount(jidString: testJIDString, host: "example.com", port: 5222, requireTLS: false)
        let connection = Task { try await environment.accountService.connect(accountID: accountID, password: "secret") }
        await simulateNoTLSConnect(transport)
        try await connection.value
        let chat = try await environment.chatService.openConversation(for: contact, accountID: accountID)
        await environment.chatService.selectConversation(chat.id, accountID: accountID)
        await transport.blockSends { $0.contains("<displayed") }

        environment.accountService.onEvent?(message("m1"), accountID)
        await transport.waitForBlockedSend()
        environment.accountService.onEvent?(message("m2"), accountID)

        try await eventually { await transcripts.messages.map(\.body) == ["m1", "m2"] }
        await transport.releaseBlockedSends()
        await environment.accountService.disconnect(accountID: accountID)
    }

    @Test func `messages are stored while the bookmarks and the device lists of the account are still asked for`() async throws {
        let transport = MockTransport()
        let pepModule = PEPModule()
        let environment = AppEnvironment(
            store: MockPersistenceStore(), transcripts: transcripts, credentialStore: MockCredentialStore(), omemoStore: omemoStore,
            clientFactory: MockXMPPClientFactory(transport: transport, modules: [PresenceModule(), pepModule, OMEMOModule(pepModule: pepModule)])
        )
        let accountID = try await environment.accountService.createAccount(jidString: testJIDString, host: "example.com", port: 5222, requireTLS: false)
        let connection = Task { try await environment.accountService.connect(accountID: accountID, password: "secret") }
        await simulateNoTLSConnect(transport)
        try await connection.value
        // Neither is ever answered.
        for node in [XMPPNamespaces.bookmarks2, XMPPNamespaces.omemoDevices] {
            _ = try #require(await transport.waitForSent { $0.contains("<items") && $0.contains(node) })
        }

        environment.accountService.onEvent?(message("m1"), accountID)

        try await eventually { await transcripts.messages.map(\.body) == ["m1"] }
        #expect(!environment.bookmarksService.isBookmarkListSettled(accountID: accountID))
        await environment.accountService.disconnect(accountID: accountID)
    }

    // MARK: - What Is Read On Arrival

    /// Another method's message shows only its notice, which takes the arrival time of its stanza like any message.
    @Test func `replayed history that waits when the subject comes stays quiet at its sent time`() async throws {
        await addConversation(.room)
        var notified = 0
        chatService.onIncomingMessage = { _, _ in notified += 1 }
        receive(.roomJoined(room: room, occupancy: RoomOccupancy(nickname: "me", occupants: [], subject: nil), isNewlyCreated: false))
        await settle()
        var notice = stanza("n1", in: .room, body: "fallback", elements: [
            DuckoXMPP.XMLElement(name: "delay", namespace: XMPPNamespaces.delay, attributes: ["from": room.description, "stamp": "2026-03-01T10:00:00Z"]),
            DuckoXMPP.XMLElement(name: "encryption", namespace: XMPPNamespaces.eme, attributes: ["namespace": "urn:xmpp:otr:0"])
        ])
        notice.from = Place.room.sender
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        await store.installFetchConversationGate(entered: entered, release: release)

        receive(.roomMessageReceived(notice, author: bobAuthor))
        await entered.wait()
        receive(.roomSubjectChanged(room: room, subject: "topic", setter: nil))
        await Task { @MainActor in }.value
        await release.signal()
        await settle()

        let stored = try #require(await transcripts.messages.first)
        #expect(stored.isUndecryptable)
        #expect(stored.timestamp == Date(timeIntervalSince1970: 1_772_359_200))
        #expect(notified == 0)
    }

    // MARK: - Resource Lock

    private func unavailable(_ resource: String) -> XMPPEvent {
        .presenceUpdated(from: JID.parse("\(contact)/\(resource)")!, presence: XMPPPresence(type: .unavailable))
    }

    enum LockCase: CaseIterable {
        case newerPlainMessage, resourceWentOffline, resourceCameBack, otherResourceStays, sessionEnded, bareThenFull
    }

    /// The first message is held while the rest happens, so each case is decided by what arrived when.
    @Test(arguments: LockCase.allCases)
    func `the resource lock follows the order of arrival while messages wait`(lockCase: LockCase) async throws {
        await addConversation(.direct)
        let (laptop, bare) = (JID.parse("\(contact)/laptop"), JID.bare(contact))
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        await store.installFetchConversationsGate(entered: entered, release: release)
        receive(message("m1", from: lockCase == .bareThenFull ? bare : nil, by: lockCase == .newerPlainMessage ? .encrypted : .clear))
        await entered.wait()
        switch lockCase {
        case .newerPlainMessage, .bareThenFull: receive(message("m2", from: laptop))
        case .resourceWentOffline: receive(unavailable("phone"))
        case .resourceCameBack: receive(unavailable("phone"), message("m2"))
        case .otherResourceStays: receive(message("m2", from: laptop), unavailable("phone"))
        case .sessionEnded: receive(.disconnected(.connectionLost("gone")))
        }
        await Task { @MainActor in }.value
        await release.signal()
        await settle()

        let expected = switch lockCase {
        case .newerPlainMessage, .otherResourceStays, .bareThenFull: "laptop"
        case .resourceCameBack: "phone"
        case .resourceWentOffline, .sessionEnded: String?.none
        }
        #expect(chatService.lockedResource(for: contact, accountID: accountID) == expected)
        #expect(try await storedMessages().first?.body == "m1")

        receive(message("m9"))
        await settle()
        #expect(chatService.lockedResource(for: contact, accountID: accountID) == "phone")
    }

    // MARK: - Carbons

    @Test func `a received carbon with a marker and a body counts as both`() async throws {
        let chat = await addConversation(.direct)
        await transcripts.addMessage(ChatMessage(
            id: UUID(), conversationID: chat.id, stanzaID: "own", fromJID: contact.description, body: "Hi", timestamp: Date(), isOutgoing: true,
            isDelivered: false, isEdited: false, type: "chat"
        ))
        let marker = DuckoXMPP.XMLElement(name: "displayed", namespace: XMPPNamespaces.chatMarkers, attributes: ["id": "own"])
        receive(.messageCarbonReceived(ForwardedMessage(message: stanza("m1", in: .direct, body: "m1", elements: [marker]), timestamp: nil)))
        await settle()

        try await eventually { try await storedMessages().first?.isDisplayed == true }
        #expect(try await storedMessages().map(\.body) == ["Hi", "m1"])
    }

    // MARK: - Archive

    /// The live one would count as the newest once its turn comes.
    @Test func `a correction read from the archive stays when an older one that came live was still in line`() async throws {
        let conversation = await addConversation(.direct)
        receive(message("m1"))
        await settle()
        let release = AsyncSemaphore()
        chatService.holdArrivals(from: contact, accountID: accountID, until: release)
        receive(event(.correction, of: "m1", in: .direct))
        await Task { @MainActor in }.value
        #expect(chatService.pendingArrivals(from: contact, accountID: accountID) == 2)
        let replace = DuckoXMPP.XMLElement(name: "replace", namespace: XMPPNamespaces.messageCorrect, attributes: ["id": "m1"])
        let later = Date().addingTimeInterval(60)
        let missed = try #require(MessageAmendment(
            stanza("c2", in: .direct, body: "fixed later", elements: [replace]), timestamp: later, delayedTime: later, roomAuthor: nil,
            in: conversation, isDecrypted: false
        ))

        let reading = Task { await chatService.applyArchivedAmendments([missed], in: conversation, accountID: accountID) }
        await leaveTimeForUnwantedWork()
        await release.signal()
        _ = await reading.value
        await settle()

        #expect(try await storedMessages().map(\.body) == ["fixed later"])
    }

    /// The archive's copy comes while the live one, which no trusted server id came with, is in line.
    @Test func `the archive's copy of a waiting encrypted message gives it the archive's id, by which it is then retracted`() async throws {
        let conversation = await addConversation(.room)
        chatService.featureSource = FixedFeatureSource(roomFeatures: [XMPPNamespaces.occupantID])
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        await store.installFetchConversationGate(entered: entered, release: release)
        receive(message("m1", in: .room, by: .encrypted))
        await entered.wait()

        var archived = stanza("m1", in: .room)
        var encryptedElement = DuckoXMPP.XMLElement(name: "encrypted", namespace: XMPPNamespaces.omemo)
        encryptedElement.addChild(DuckoXMPP.XMLElement(name: "payload"))
        archived.element.addChild(encryptedElement)
        let entry = ArchivedMessage(messageID: "s-m1", forwarded: ForwardedMessage(message: archived, timestamp: Date().formatted(.iso8601)))
        var read = ArchiveRead(roomSupportsOccupantIDs: true, isCatchUp: true)
        read.decrypted["s-m1"] = .alreadyRead
        let reading = Task { [read] in
            try await chatService.storeArchivedEntry(entry, in: conversation, read: read, accountJID: account, accountID: accountID)
        }
        await Task { @MainActor in }.value
        await release.signal()
        _ = try await reading.value
        await settle()
        #expect(try await storedMessages().map(\.serverID) == ["s-m1"])

        receive(event(.retraction, of: "m1", in: .room, by: .encrypted))
        await settle()
        #expect(try await storedMessages().map(\.isRetracted) == [true])
    }
}
