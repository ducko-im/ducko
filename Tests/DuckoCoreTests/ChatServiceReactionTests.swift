import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let account = BareJID.parse(testJIDString)!
private let contact = BareJID(localPart: "bob", domainPart: "example.org")!
private let room = BareJID(localPart: "room", domainPart: "conference.example.com")!
private let carolAuthor = RoomAuthorIdentity(roomSupportsOccupantIDs: true, occupantID: "occupant-carol")
/// What `delayElement` stamps.
private let delayedTime = Date(timeIntervalSince1970: 1_772_359_200)

/// A message with the reaction `emojis` to the message `targetID`, and `besides` next to it.
func reactionMessage(
    _ emojis: [String], to targetID: String, from sender: String, at recipient: String = testJIDString, type: XMPPMessage.MessageType = .chat,
    id: String? = "x1", besides: [DuckoXMPP.XMLElement] = []
) -> XMPPMessage {
    var message = XMPPMessage(type: type, to: JID.parse(recipient), id: id)
    message.from = JID.parse(sender)
    message.element.addChild(MessageReactions(to: targetID, emojis: emojis).element)
    for element in besides {
        message.element.addChild(element)
    }
    return message
}

/// The event a live `message` that carries only reactions comes in.
func reactionEvent(_ message: XMPPMessage, from author: RoomAuthorIdentity? = nil) -> XMPPEvent {
    .messageReacted(targetID: message.reactions?.targetID ?? "", emojis: message.reactions?.emojis ?? [], message: message, roomAuthor: author)
}

private func delayElement(stampedBy stamper: String) -> DuckoXMPP.XMLElement {
    DuckoXMPP.XMLElement(name: "delay", namespace: XMPPNamespaces.delay, attributes: ["from": stamper, "stamp": "2026-03-01T10:00:00Z"])
}

/// A body with a fallback for reactions, over the whole body or its first four characters.
private func fallbackElements(isWhole: Bool) -> [DuckoXMPP.XMLElement] {
    var body = DuckoXMPP.XMLElement(name: "body")
    body.addText("👍 to that")
    return [body, FallbackIndication(for: XMPPNamespaces.reactions, bodyRange: isWhole ? nil : 0 ..< 4).element]
}

/// Reactions received live, by carbon and encrypted, in the 1:1 chat with `bob`, in a room where the user is `me`, and in
/// the private chat with its occupant `carol`. The room advertises occupant ids.
@MainActor
struct ChatServiceReactionTests {
    private let store = MockPersistenceStore()
    private let transcripts = MockTranscriptStore()
    /// Held here, since the chat service holds it weakly.
    private let accountService: AccountService
    private let chatService: ChatService
    private let accountID: UUID
    private let chat: Conversation
    private let roomChat: Conversation
    private let privateChat: Conversation

    init() async throws {
        let account = Account(id: UUID(), jid: account, isEnabled: true, connectOnLaunch: false, createdAt: Date())
        self.accountID = account.id
        await store.addAccount(account)
        func conversation(_ jid: BareJID, _ type: Conversation.ConversationType, occupant: String? = nil) -> Conversation {
            Conversation(
                id: UUID(), accountID: account.id, jid: jid, type: type, isMuted: false, lastMessageDate: Date(timeIntervalSince1970: 1_772_272_800),
                lastMessagePreview: "Lunch?", unreadCount: 2, roomNickname: type == .groupchat ? "me" : nil,
                roomOccupantID: type == .groupchat ? "occupant-me" : nil, occupantNickname: occupant, createdAt: Date(timeIntervalSince1970: 1_772_000_000)
            )
        }
        self.chat = conversation(contact, .chat)
        self.roomChat = conversation(room, .groupchat)
        self.privateChat = conversation(room, .chat, occupant: "carol")
        for conversation in [chat, roomChat, privateChat] {
            await store.addConversation(conversation)
        }
        self.accountService = makeAccountService(store: store)
        try await accountService.loadAccounts()
        self.chatService = ChatService(store: store, transcripts: transcripts, filterPipeline: MessageFilterPipeline())
        chatService.featureSource = FixedFeatureSource.archiving(roomFeatures: [XMPPNamespaces.occupantID])
        chatService.setAccountService(accountService)
        try await chatService.loadConversations(for: accountID)
    }

    enum Place: CaseIterable {
        case direct, room, privateChat

        /// Who the other person in it writes as.
        var sender: String {
            switch self {
            case .direct: "\(contact)/desktop"
            case .room, .privateChat: "\(DuckoCoreTests.room)/carol"
            }
        }

        var author: RoomAuthorIdentity? {
            self == .direct ? nil : carolAuthor
        }

        var messageType: XMPPMessage.MessageType {
            self == .room ? .groupchat : .chat
        }

        var reactor: Reactor {
            self == .direct
                ? Reactor(isOwn: false, address: contact.description)
                : Reactor(isOwn: false, address: "carol", identity: RoomSenderIdentity(occupantID: "occupant-carol"))
        }
    }

    private func conversation(_ place: Place) -> Conversation {
        switch place {
        case .direct: chat
        case .room: roomChat
        case .privateChat: privateChat
        }
    }

    /// Stores a message that reactions name `m1`: its own id, or in the room the stanza-id the room assigned to it.
    @discardableResult
    private func addMessage(
        in place: Place, isOutgoing: Bool = false, isEncrypted: Bool = false, sentAt: Date = Date(timeIntervalSince1970: 1_772_272_800)
    ) async -> UUID {
        let message = ChatMessage(
            id: UUID(), conversationID: conversation(place).id, stanzaID: place == .room ? "own-id" : "m1", serverID: place == .room ? "m1" : nil,
            fromJID: place == .direct ? contact.description : "carol", body: "Lunch?", timestamp: sentAt, isOutgoing: isOutgoing, isDelivered: false,
            isEdited: false, type: place.messageType.rawValue, isEncrypted: isEncrypted
        )
        await transcripts.addMessage(message)
        return message.id
    }

    /// The newest message stored in `place`.
    private func storedMessage(in place: Place) async throws -> ChatMessage {
        try #require(try await transcripts.fetchMessages(for: conversation(place).id, before: nil, limit: 10).first)
    }

    private func reactions(in place: Place) async throws -> [MessageReaction] {
        try await storedMessage(in: place).reactions
    }

    private func receive(
        _ emojis: [String], in place: Place, from sender: String? = nil, author: RoomAuthorIdentity? = nil, id: String? = "x1",
        besides: [DuckoXMPP.XMLElement] = []
    ) async {
        let message = reactionMessage(emojis, to: "m1", from: sender ?? place.sender, type: place.messageType, id: id, besides: besides)
        await chatService.handleEvent(reactionEvent(message, from: author ?? place.author), accountID: accountID)
    }

    /// Receives an encrypted message that holds the reaction `emojis` and nothing else.
    private func receiveEncrypted(
        _ emojis: [String], in place: Place, origin: EncryptedMessageOrigin = .live, untrustedDevice: OMEMOSenderDevice? = nil,
        besides: [DuckoXMPP.XMLElement] = []
    ) async throws {
        var stanza = try makeEncryptedStanza(from: #require(JID.parse(place.sender)), id: "x1", type: place.messageType)
        stanza.to = .bare(account)
        for element in besides {
            stanza.element.addChild(element)
        }
        let decrypted = reactionMessage(emojis, to: "m1", from: place.sender, type: place.messageType)
        await chatService.receiveEncryptedMessage(
            stanza, content: .decrypted(decrypted, sentTime: nil, untrustedDevice: untrustedDevice), origin: origin, roomAuthor: place.author,
            accountID: accountID
        )
    }

    /// Files `entry` of the account's archive in the 1:1 chat, where an encrypted one decrypted to `decrypted`.
    private func readArchive(_ entry: ArchivedMessage, decryptedAs decrypted: XMPPMessage? = nil) async throws {
        var read = ArchiveRead(roomSupportsOccupantIDs: nil, isCatchUp: true)
        read.decrypted[entry.messageID] = decrypted.map { .decrypted($0, sentTime: nil, untrustedDevice: nil) }
        let converted = try await chatService.convertAndDedup(archived: [entry], conversation: chat, read: read, accountJID: account, accountID: accountID)
        await chatService.applyArchivedAmendments(converted.amendments, in: chat, accountID: accountID)
    }

    // MARK: - Applying

    @Test(arguments: Place.allCases, [false, true])
    func `a live reaction to anyone's message shows, a new set replaces it and an empty one removes it`(place: Place, isOutgoing: Bool) async throws {
        await addMessage(in: place, isOutgoing: isOutgoing)

        await receive(["👍"], in: place)
        let first = try #require(try await reactions(in: place).first)
        #expect(first.reactor == place.reactor)
        #expect(first.emojis == ["👍"])
        #expect(first.stanzaID == "x1")

        await receive(["❤️", "😂"], in: place)
        #expect(try await storedMessage(in: place).shownReactions.map(\.emoji) == ["❤️", "😂"])

        await receive([], in: place)
        #expect(try await storedMessage(in: place).shownReactions.isEmpty)
        #expect(try await reactions(in: place).count == 1)
    }

    /// A client that starts its ids over gives one out again.
    @Test func `of two messages with the id a reaction names, the newer one takes it`() async throws {
        let older = await addMessage(in: .direct)
        let newer = await addMessage(in: .direct, isOutgoing: true, sentAt: Date(timeIntervalSince1970: 1_772_272_900))

        await receive(["👍"], in: .direct)

        #expect(try await transcripts.findMessage(id: newer, conversationID: chat.id)?.reactions.count == 1)
        #expect(try await transcripts.findMessage(id: older, conversationID: chat.id)?.reactions.isEmpty == true)
    }

    @Test func `only what is one emoji counts, and two spellings of one count once`() async throws {
        await addMessage(in: .direct)

        await receive(["\u{2764}", "yes", "\u{2764}\u{FE0F}", "👍👍", "👍"], in: .direct)

        #expect(try await reactions(in: .direct).map(\.emojis) == [["\u{2764}", "👍"]])
    }

    @Test func `a reaction to a retracted message changes nothing`() async throws {
        let id = await addMessage(in: .direct)
        try await transcripts.appendAmendment(TranscriptAmendment(action: .retract, targetMessageID: id), conversationID: chat.id)

        await receive(["👍"], in: .direct)

        #expect(await transcripts.amendments.count == 1)
    }

    @Test(arguments: [Place.direct, .privateChat], [false, true])
    func `a carbon's reaction is the user's when sent, and the other person's when received`(place: Place, isSent: Bool) async throws {
        await addMessage(in: place)
        let occupant = DuckoXMPP.XMLElement(name: "occupant-id", namespace: XMPPNamespaces.occupantID, attributes: ["id": "occupant-carol"])
        let message = isSent
            ? reactionMessage(["👍"], to: "m1", from: "\(account)/phone", at: place.sender)
            : reactionMessage(["👍"], to: "m1", from: place.sender, besides: place == .direct ? [] : [occupant])
        let forwarded = ForwardedMessage(message: message, timestamp: "2026-03-01T10:00:00Z")

        await chatService.handleEvent(isSent ? .messageCarbonSent(forwarded) : .messageCarbonReceived(forwarded), accountID: accountID)

        let reaction = try #require(try await reactions(in: place).first)
        #expect(reaction.reactor == (isSent ? Reactor(isOwn: true, address: account.description) : place.reactor))
        #expect(reaction.timestamp == delayedTime)
    }

    /// Each change of the message is written before the next one looks at it.
    @Test func `two live reactions of one person end with the second, also when the first is held while it is written`() async throws {
        await addMessage(in: .direct)
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await transcripts.installAmendmentGate(entered: entered, release: release)

        let first = Task { await receive(["👍"], in: .direct, id: "x1") }
        await entered.wait()
        let second = Task { await receive(["😂"], in: .direct, id: "x2") }
        // The second one waits behind the first, or without a queue is written before it.
        try await eventually {
            let isQueued = chatService.pendingArrivals(from: contact, accountID: accountID) == 2
            let isWritten = await !transcripts.amendments.isEmpty
            return isQueued || isWritten
        }
        await release.signal()
        await first.value
        await second.value

        #expect(try await reactions(in: .direct).map(\.emojis) == [["😂"]])
    }

    // MARK: - Who Reacted

    @Test(arguments: [Place.room, .privateChat])
    func `an occupant under someone else's nickname leaves their reaction`(place: Place) async throws {
        await addMessage(in: place)
        await receive(["👍"], in: place)

        await receive(["😂"], in: place, author: RoomAuthorIdentity(roomSupportsOccupantIDs: true, occupantID: "occupant-eve"))
        await receive([], in: place, author: RoomAuthorIdentity(roomSupportsOccupantIDs: true, realJID: contact, presenceSession: "s1"))

        let stored = try await reactions(in: place)
        #expect(stored.map(\.reactor.identity?.occupantID) == ["occupant-carol", "occupant-eve"])
        #expect(stored.map(\.emojis) == [["👍"], ["😂"]])
    }

    @Test func `in a room, the user's reaction is told by the occupant id and never by the nickname`() async throws {
        await addMessage(in: .room)

        await receive(["👍"], in: .room, from: "\(room)/me", author: RoomAuthorIdentity(roomSupportsOccupantIDs: true, occupantID: "occupant-eve"))
        await receive(["❤️"], in: .room, from: "\(room)/me", author: RoomAuthorIdentity(roomSupportsOccupantIDs: true))
        #expect(try await reactions(in: .room).map(\.reactor.isOwn) == [false])

        await receive(["😂"], in: .room, from: "\(room)/elsewhere", author: RoomAuthorIdentity(roomSupportsOccupantIDs: true, occupantID: "occupant-me"))
        #expect(try await reactions(in: .room).map(\.reactor.isOwn) == [false, true])
    }

    /// Without it, the room's copy of the user's own reaction would show as another person's.
    @Test func `in a room whose occupant id for the user is unknown, nobody's reaction counts`() async throws {
        try await store.updateConversation(roomChat.id) { $0.roomOccupantID = nil }
        await addMessage(in: .room)

        await receive(["👍"], in: .room)

        #expect(try await reactions(in: .room).isEmpty)
    }

    @Test(arguments: [Place.room, .privateChat], [contact, account])
    func `in a non-anonymous room without occupant ids, the real JID tells who reacted`(place: Place, realJID: BareJID) async throws {
        chatService.featureSource = FixedFeatureSource.archiving(roomFeatures: [XMPPNamespaces.mucNonAnonymous])
        await addMessage(in: place)

        await receive(["👍"], in: place, author: RoomAuthorIdentity(roomSupportsOccupantIDs: false, realJID: realJID))

        let identity = RoomSenderIdentity(realJID: realJID.description)
        #expect(try await reactions(in: place).map(\.reactor) == [Reactor(isOwn: realJID == account, address: "carol", identity: identity)])
    }

    /// A room in which nothing but a nickname, or something that does not count there, names the sender.
    struct UnidentifyingRoom: Sendable, CustomTestStringConvertible {
        let testDescription: String
        var features: Set<String> = [XMPPNamespaces.mucNonAnonymous]
        let author: RoomAuthorIdentity?
    }

    private nonisolated static let unidentifyingRooms = [
        UnidentifyingRoom(testDescription: "no author", author: nil),
        UnidentifyingRoom(testDescription: "unknown features", author: RoomAuthorIdentity(roomSupportsOccupantIDs: nil, realJID: contact)),
        UnidentifyingRoom(testDescription: "real JID beside occupant ids", author: RoomAuthorIdentity(roomSupportsOccupantIDs: true, realJID: contact)),
        UnidentifyingRoom(testDescription: "real JID in an anonymous room", features: [], author: RoomAuthorIdentity(roomSupportsOccupantIDs: false, realJID: contact)),
        UnidentifyingRoom(testDescription: "only a presence", author: RoomAuthorIdentity(roomSupportsOccupantIDs: false, presenceSession: "s1"))
    ]

    @Test(arguments: [Place.room, .privateChat], unidentifyingRooms)
    func `a room that does not tell who sent a reaction has it ignored`(place: Place, unidentifying: UnidentifyingRoom) async throws {
        chatService.featureSource = FixedFeatureSource.archiving(roomFeatures: unidentifying.features)
        await addMessage(in: place)

        let message = reactionMessage(["👍"], to: "m1", from: place.sender, type: place.messageType)
        await chatService.handleEvent(reactionEvent(message, from: unidentifying.author), accountID: accountID)

        #expect(try await reactions(in: place).isEmpty)
    }

    /// The server forwards what it calls the user's, but the message inside names who sent it.
    @Test func `in a 1:1 chat, a reaction from a third address is ignored`() async throws {
        await addMessage(in: .direct)
        let message = reactionMessage(["👍"], to: "m1", from: "eve@example.net/desktop", at: contact.description)

        await chatService.handleEvent(.messageCarbonSent(ForwardedMessage(message: message, timestamp: nil)), accountID: accountID)

        #expect(try await reactions(in: .direct).isEmpty)
    }

    // MARK: - Order

    enum Delay: CaseIterable {
        /// The account's server held it.
        case server
        case joinHistory
        /// The room stamped it after its join history had ended.
        case lateFromRoom

        var place: Place {
            self == .server ? .direct : .room
        }

        var stamper: String {
            self == .server ? "example.com" : room.description
        }
    }

    /// Receives a reaction stamped at `delayedTime`.
    private func receiveDelayed(_ emojis: [String], by delay: Delay, isEncrypted: Bool) async throws {
        if delay == .joinHistory {
            let occupancy = RoomOccupancy(nickname: "me", occupants: [], subject: nil, ownOccupantID: "occupant-me")
            await chatService.handleEvent(.roomJoined(room: room, occupancy: occupancy, isNewlyCreated: false), accountID: accountID)
        }
        let stamp = delayElement(stampedBy: delay.stamper)
        if isEncrypted {
            try await receiveEncrypted(emojis, in: delay.place, besides: [stamp])
        } else {
            await receive(emojis, in: delay.place, id: "delayed", besides: [stamp])
        }
    }

    @Test(arguments: Delay.allCases, [false, true])
    func `a delayed reaction is stored at the time its delay names`(delay: Delay, isEncrypted: Bool) async throws {
        await addMessage(in: delay.place)

        try await receiveDelayed(["👍"], by: delay, isEncrypted: isEncrypted)

        #expect(try await reactions(in: delay.place).map(\.timestamp) == [delayedTime])
    }

    @Test(arguments: Delay.allCases, [false, true])
    func `a delayed reaction older than its sender's newest is stale`(delay: Delay, isEncrypted: Bool) async throws {
        await addMessage(in: delay.place)
        await receive(["👍"], in: delay.place, id: "newest")

        try await receiveDelayed(["😂"], by: delay, isEncrypted: isEncrypted)

        #expect(try await reactions(in: delay.place).map(\.emojis) == [["👍"]])
    }

    @Test(arguments: Delay.allCases)
    func `a delayed reaction does not come back once its sender removed it`(delay: Delay) async throws {
        await addMessage(in: delay.place)
        await receive([], in: delay.place, id: "newest")

        try await receiveDelayed(["😂"], by: delay, isEncrypted: false)

        #expect(try await storedMessage(in: delay.place).shownReactions.isEmpty)
    }

    @Test(arguments: [false, true])
    func `an archived reaction older than its sender's newest is stale`(isEncrypted: Bool) async throws {
        await addMessage(in: .direct)
        await receive(["👍"], in: .direct, id: "newest")
        let reaction = reactionMessage(["😂"], to: "m1", from: Place.direct.sender)
        let stanza = try isEncrypted ? makeEncryptedStanza(from: #require(JID.parse(Place.direct.sender)), id: "x1") : reaction
        let archived = ArchivedMessage(messageID: "a1", forwarded: ForwardedMessage(message: stanza, timestamp: "2026-03-01T10:00:00Z"))

        try await readArchive(archived, decryptedAs: isEncrypted ? reaction : nil)

        #expect(try await reactions(in: .direct).map(\.emojis) == [["👍"]])
        #expect(await transcripts.messages.count == 1)
    }

    /// Dropped for good, it would only come back with the sender's next change.
    @Test func `an archived reaction that cannot be stored waits to be tried again`() async throws {
        struct WriteError: Error {}
        await addMessage(in: .direct)
        let release = AsyncSemaphore()
        await release.signal()
        await transcripts.installAmendmentGate(entered: AsyncSemaphore(), release: release, error: WriteError())
        let reaction = reactionMessage(["👍"], to: "m1", from: Place.direct.sender)
        let amendment = try #require(MessageAmendment(
            reaction, timestamp: delayedTime, delayedTime: delayedTime, roomAuthor: nil, in: chat, isDecrypted: false
        ))

        let waiting = await chatService.applyArchivedAmendments([amendment], in: chat, accountID: accountID).waiting
        #expect(waiting.count == 1)
        #expect(await chatService.applyArchivedAmendments(waiting, in: chat, accountID: accountID).waiting.isEmpty)

        #expect(try await reactions(in: .direct).map(\.emojis) == [["👍"]])
    }

    enum Arrival: CaseIterable {
        case live, encrypted, carbon, encryptedCarbon
    }

    /// The clock of the Mac, or of whoever stamped the stored one, can be off.
    @Test(arguments: Arrival.allCases)
    func `a reaction that arrives just now wins over a stored one with a later time`(arrival: Arrival) async throws {
        let id = await addMessage(in: .direct)
        let later = Date(timeIntervalSinceNow: 3600)
        let stored = MessageReaction(reactor: Place.direct.reactor, emojis: ["👍"], timestamp: later, stanzaID: "x0")
        try await transcripts.appendAmendment(TranscriptAmendment(action: .react, targetMessageID: id, reaction: stored), conversationID: chat.id)

        switch arrival {
        case .live: await receive(["😂"], in: .direct)
        case .encrypted: try await receiveEncrypted(["😂"], in: .direct)
        case .carbon:
            let message = reactionMessage(["😂"], to: "m1", from: Place.direct.sender)
            await chatService.handleEvent(.messageCarbonReceived(ForwardedMessage(message: message, timestamp: "2026-03-01T10:00:00Z")), accountID: accountID)
        case .encryptedCarbon: try await receiveEncrypted(["😂"], in: .direct, origin: .carbon(isOutgoing: false, sentTime: delayedTime))
        }

        let reaction = try #require(try await reactions(in: .direct).first)
        #expect(reaction.emojis == ["😂"])
        #expect(reaction.timestamp == later)
    }

    // MARK: - Encryption

    enum ClearOrigin: CaseIterable {
        case live, carbon, archive
    }

    /// Other clients send reactions to encrypted messages in the clear. Corrections and retractions sent so stay refused,
    /// as `ChatServiceEncryptedRoutingTests` pins.
    @Test(arguments: ClearOrigin.allCases)
    func `a reaction in the clear shows on an encrypted message`(origin: ClearOrigin) async throws {
        await addMessage(in: .direct, isEncrypted: true)
        let message = reactionMessage(["👍"], to: "m1", from: Place.direct.sender)
        let forwarded = ForwardedMessage(message: message, timestamp: "2026-03-01T10:00:00Z")

        switch origin {
        case .live: await chatService.handleEvent(reactionEvent(message), accountID: accountID)
        case .carbon: await chatService.handleEvent(.messageCarbonReceived(forwarded), accountID: accountID)
        case .archive: try await readArchive(ArchivedMessage(messageID: "a1", forwarded: forwarded))
        }

        #expect(try await reactions(in: .direct).map(\.emojis) == [["👍"]])
    }

    @Test(arguments: Place.allCases)
    func `an encrypted reaction applies, is reported once, and leaves the message's device mark alone`(place: Place) async throws {
        await addMessage(in: place, isEncrypted: true)
        var reported: [XMPPEvent] = []
        var untrusted: [Bool] = []
        chatService.onDecryptedAmendment = { event, isFromUntrustedDevice, _ in
            reported.append(event)
            untrusted.append(isFromUntrustedDevice)
        }

        try await receiveEncrypted(["👍"], in: place, untrustedDevice: OMEMOSenderDevice(jid: account, deviceID: 300, fingerprint: ""))

        #expect(try await reactions(in: place).map(\.reactor) == [place.reactor])
        #expect(try await !storedMessage(in: place).isFromUntrustedDevice)
        guard case let .messageReacted(targetID, emojis, _, _)? = reported.first else {
            Issue.record("Reported \(reported)")
            return
        }
        #expect(targetID == "m1")
        #expect(emojis == ["👍"])
        #expect(untrusted == [true])
    }

    /// A carbon names the contact's device, as a private chat's names the occupant.
    @Test(arguments: [Place.direct, .privateChat])
    func `an encrypted carbon's reaction is reported with an occupant only in a room's private chat`(place: Place) async throws {
        await addMessage(in: place, isEncrypted: true)
        var authors: [RoomAuthorIdentity?] = []
        chatService.onDecryptedAmendment = { event, _, _ in
            if case let .messageReacted(_, _, _, roomAuthor) = event { authors.append(roomAuthor) }
        }
        let occupant = DuckoXMPP.XMLElement(name: "occupant-id", namespace: XMPPNamespaces.occupantID, attributes: ["id": "occupant-carol"])

        try await receiveEncrypted(
            ["👍"], in: place, origin: .carbon(isOutgoing: false, sentTime: Date()), besides: place == .privateChat ? [occupant] : []
        )

        #expect(authors.map { $0 == nil } == [place == .direct])
    }

    @Test func `an encrypted reaction that is ignored is not reported`() async throws {
        await addMessage(in: .direct)
        await receive(["👍"], in: .direct)
        var reports = 0
        chatService.onDecryptedAmendment = { _, _, _ in reports += 1 }

        try await receiveDelayed(["😂"], by: .server, isEncrypted: true)

        #expect(reports == 0)
    }

    // MARK: - Fallback

    /// The module reports a live message whose body is the reactions' fallback as a whole both raw and as a reaction, and
    /// any other one only raw.
    @Test(arguments: ClearOrigin.allCases, [false, true])
    func `reactions beside text of the sender's own are a message, and beside their fallback alone a reaction`(origin: ClearOrigin, isWhole: Bool) async throws {
        await addMessage(in: .direct)
        let message = reactionMessage(["👍"], to: "m1", from: Place.direct.sender, besides: fallbackElements(isWhole: isWhole))
        let forwarded = ForwardedMessage(message: message, timestamp: "2026-03-01T10:00:00Z")

        switch origin {
        case .live:
            await chatService.handleEvent(.messageReceived(message), accountID: accountID)
            if isWhole { await chatService.handleEvent(reactionEvent(message), accountID: accountID) }
        case .carbon: await chatService.handleEvent(.messageCarbonReceived(forwarded), accountID: accountID)
        case .archive: try await readArchive(ArchivedMessage(messageID: "a1", forwarded: forwarded))
        }

        let stored = try await transcripts.fetchMessages(for: chat.id, before: nil, limit: 10).reversed().map(\.self)
        #expect(stored.map(\.body) == (isWhole ? ["Lunch?"] : ["Lunch?", "👍 to that"]))
        #expect(stored.map(\.reactions.count) == (isWhole ? [1] : [0, 0]))
    }

    /// The live path reports such a stanza as a reaction, so the others read it as one too.
    @Test func `a correction without a text beside reactions is a reaction`() async throws {
        await addMessage(in: .direct)
        let replace = DuckoXMPP.XMLElement(name: "replace", namespace: XMPPNamespaces.messageCorrect, attributes: ["id": "m1"])
        let message = reactionMessage(["👍"], to: "m1", from: Place.direct.sender, besides: [replace])

        await chatService.handleEvent(.messageCarbonReceived(ForwardedMessage(message: message, timestamp: nil)), accountID: accountID)

        #expect(try await reactions(in: .direct).map(\.emojis) == [["👍"]])
        #expect(try await !storedMessage(in: .direct).isEdited)
    }

    // MARK: - Quiet

    @Test(arguments: Place.allCases, [false, true])
    func `a reaction draws no attention and leaves the chat's count, preview and place`(place: Place, isEncrypted: Bool) async throws {
        await addMessage(in: place)
        var notified = 0
        chatService.onIncomingMessage = { _, _ in notified += 1 }
        let chatsBefore = try await store.fetchConversations(for: accountID)

        if isEncrypted {
            try await receiveEncrypted(["👍"], in: place)
        } else {
            await receive(["👍"], in: place)
        }

        try #require(try await reactions(in: place).count == 1)
        #expect(notified == 0)
        let chatsAfter = try await store.fetchConversations(for: accountID)
        #expect(chatsAfter.map(\.id) == chatsBefore.map(\.id))
        #expect(chatsAfter.map(\.unreadCount) == chatsBefore.map(\.unreadCount))
        #expect(chatsAfter.map(\.lastMessageDate) == chatsBefore.map(\.lastMessageDate))
        #expect(chatsAfter.map(\.lastMessagePreview) == chatsBefore.map(\.lastMessagePreview))
    }

    @Test(arguments: Arrival.allCases)
    func `a reaction from someone without a chat makes none`(arrival: Arrival) async throws {
        try await store.deleteConversation(chat.id)
        try await chatService.loadConversations(for: accountID)

        switch arrival {
        case .live:
            let message = reactionMessage(["👍"], to: "m1", from: Place.direct.sender)
            await chatService.handleEvent(.messageReceived(message), accountID: accountID)
            await chatService.handleEvent(reactionEvent(message), accountID: accountID)
        case .encrypted: try await receiveEncrypted(["👍"], in: .direct)
        case .carbon:
            let message = reactionMessage(["👍"], to: "m1", from: Place.direct.sender)
            await chatService.handleEvent(.messageCarbonReceived(ForwardedMessage(message: message, timestamp: nil)), accountID: accountID)
        case .encryptedCarbon: try await receiveEncrypted(["👍"], in: .direct, origin: .carbon(isOutgoing: false, sentTime: Date()))
        }

        #expect(try await store.fetchConversations(for: accountID).allSatisfy { $0.jid == room })
    }
}
