import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// A connected account with a 1:1 chat with `bob`, a room that advertises occupant ids, in which the user is `me`, and the
/// private chat with its occupant `carol`. Each holds a message that reactions name `m1`. The transcripts are files, so a
/// new store instance reads back what is stored.
@MainActor
struct ReactionSendHarness {
    nonisolated static let account = BareJID.parse(testJIDString)!
    nonisolated static let contact = BareJID(localPart: "bob", domainPart: "example.org")!
    nonisolated static let room = BareJID(localPart: "room", domainPart: "conference.example.com")!

    enum Place: CaseIterable {
        case direct, room, privateChat

        /// Where a reaction in it goes, which is where a refusal comes from.
        var address: JID {
            switch self {
            case .direct: .bare(contact)
            case .room: .bare(ReactionSendHarness.room)
            case .privateChat: JID.parse("\(ReactionSendHarness.room)/carol")!
            }
        }
    }

    struct SendFailure: Error {}

    let transport: MockTransport
    let store: MockPersistenceStore
    let transcripts: FileTranscriptStore
    let accountService: AccountService
    let chatService: ChatService
    let accountID: UUID
    let directory: URL
    let conversations: [Place: Conversation]
    let messages: [Place: ChatMessage]

    /// Runs `body` with a connected harness, joined to the room unless `isJoined` is false.
    static func run(isJoined: Bool = true, _ body: (ReactionSendHarness) async throws -> Void) async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await connect(directory: directory)
            if isJoined {
                let occupancy = RoomOccupancy(nickname: "me", occupants: [], subject: nil, ownOccupantID: "occupant-me")
                await harness.chatService.handleEvent(.roomJoined(room: room, occupancy: occupancy, isNewlyCreated: false), accountID: harness.accountID)
            }
            try await body(harness)
            await harness.accountService.disconnect(accountID: harness.accountID)
        }
    }

    private static func connect(directory: URL) async throws -> ReactionSendHarness {
        let store = MockPersistenceStore()
        let transport = MockTransport()
        let transcripts = FileTranscriptStore(baseDirectory: directory)
        let accountService = makeAccountService(store: store, clientFactory: MockXMPPClientFactory(transport: transport, modules: [ChatModule(), MUCModule()]))
        let chatService = ChatService(store: store, transcripts: transcripts, filterPipeline: MessageFilterPipeline())
        chatService.setAccountService(accountService)
        chatService.featureSource = FixedFeatureSource.archiving(roomFeatures: [XMPPNamespaces.occupantID])
        let connectTask = Task { @MainActor in
            try await accountService.createAndConnect(jidString: testJIDString, password: "secret", host: "example.com", port: 5222)
        }
        await simulateNoTLSConnect(transport)
        let accountID = try await connectedAccountID(from: connectTask, on: accountService)

        var conversations: [Place: Conversation] = [:]
        var messages: [Place: ChatMessage] = [:]
        for place in Place.allCases {
            let conversation = Conversation(
                id: UUID(), accountID: accountID, jid: place == .direct ? contact : room, type: place == .room ? .groupchat : .chat, isMuted: false,
                lastMessageDate: Date(timeIntervalSince1970: 1_772_272_800), lastMessagePreview: "Lunch?", unreadCount: 2,
                roomNickname: place == .room ? "me" : nil, roomOccupantID: place == .room ? "occupant-me" : nil,
                occupantNickname: place == .privateChat ? "carol" : nil, createdAt: Date(timeIntervalSince1970: 1_772_000_000)
            )
            await store.addConversation(conversation)
            conversations[place] = conversation
            let message = message(in: conversation)
            try await transcripts.appendMessage(message)
            messages[place] = message
        }
        try await chatService.loadConversations(for: accountID)
        return ReactionSendHarness(
            transport: transport, store: store, transcripts: transcripts, accountService: accountService, chatService: chatService, accountID: accountID,
            directory: directory, conversations: conversations, messages: messages
        )
    }

    /// A message someone else sent in `conversation`, which reactions name `reference`.
    static func message(in conversation: Conversation, reference: String = "m1", sentAt: Date = Date(timeIntervalSince1970: 1_772_272_800)) -> ChatMessage {
        let isInRoom = conversation.type == .groupchat
        return ChatMessage(
            id: UUID(), conversationID: conversation.id, stanzaID: isInRoom ? "own-id" : reference, serverID: isInRoom ? reference : nil,
            fromJID: conversation.isDirectChat ? contact.description : "carol", body: "Lunch?", timestamp: sentAt, isOutgoing: false, isDelivered: false,
            isEdited: false, type: conversation.type.rawValue
        )
    }

    // MARK: - Sending

    @discardableResult
    func toggle(_ emoji: String, in place: Place = .direct) async throws -> ChatService.ReactionToggle {
        try await chatService.toggleReaction(
            emoji, on: #require(messages[place]), in: #require(conversations[place]), acceptsUnencrypted: false, accountID: accountID
        )
    }

    /// Clicks `emoji` on the 1:1 chat's message, without waiting for what comes of it. Clicks take effect in this order.
    func click(_ emoji: String) throws -> Task<ChatService.ReactionToggle, any Error> {
        let (message, conversation) = try (#require(messages[.direct]), #require(conversations[.direct]))
        return Task { try await chatService.toggleReaction(emoji, on: message, in: conversation, acceptsUnencrypted: false, accountID: accountID) }
    }

    func holdSends() async {
        await transport.blockSends { $0.hasPrefix("<message") }
    }

    /// The reaction whose send is held, once it is.
    func heldSend() async throws -> XMPPMessage {
        let outcome = try await boundedOutcome(timeout: arrivalTimeout) { await transport.waitForBlockedSend() }
        try #require(outcome != nil)
        return try await XMPPMessage(element: parsed(#require(transport.lastBlockedStanza)))
    }

    /// The reactions sent so far, oldest first.
    func sent() async throws -> [XMPPMessage] {
        try await transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }.filter { $0.hasPrefix("<message") }.map { try XMPPMessage(element: parsed($0)) }
    }

    /// The error the reaction `stanza` comes back with, from where it went unless `sender` names someone else.
    func refuse(_ stanza: XMPPMessage, in place: Place = .direct, from sender: JID? = nil) async {
        let error = XMPPStanzaError(errorType: .modify, condition: .notAcceptable)
        await chatService.handleEvent(.messageError(messageID: stanza.id, from: sender ?? place.address, error: error), accountID: accountID)
    }

    // MARK: - Other Writers

    /// Stores `emojis` as the user's set on the 1:1 chat's message, as `ducko` does with a store of its own.
    func storeElsewhere(_ emojis: [String], stanzaID: String, at date: Date = Date()) async throws {
        let message = try #require(messages[.direct])
        let reaction = MessageReaction(reactor: Reactor(isOwn: true, address: testJIDString), emojis: emojis, timestamp: date, stanzaID: stanzaID)
        try await FileTranscriptStore(baseDirectory: directory).appendAmendment(
            TranscriptAmendment(action: .react, targetMessageID: message.id, timestamp: date, reaction: reaction), conversationID: message.conversationID
        )
    }

    /// Files `reactions`, which the user sent at `date`, as the account's archive returns them.
    func readArchive(_ reactions: [XMPPMessage], sentAt date: Date) async throws {
        let conversation = try #require(conversations[.direct])
        let archived = reactions.enumerated().map { index, reaction in
            var copy = reaction
            copy.from = JID.parse("\(testJIDString)/ducko")
            return ArchivedMessage(messageID: "a\(index)", forwarded: ForwardedMessage(message: copy, timestamp: date.formatted(.iso8601)))
        }
        let read = ArchiveRead(roomSupportsOccupantIDs: nil, isCatchUp: true)
        let converted = try await chatService.convertAndDedup(
            archived: archived, conversation: conversation, read: read, accountJID: Self.account, accountID: accountID
        )
        #expect(converted.amendments.count == reactions.count)
        await chatService.applyArchivedAmendments(converted.amendments, in: conversation, accountID: accountID)
    }

    // MARK: - Reading

    /// What the user has on the message of `place`, as a new store instance reads it back.
    func ownReaction(in place: Place = .direct) async throws -> MessageReaction? {
        try await ownReaction(on: #require(messages[place]))
    }

    func ownReaction(on message: ChatMessage) async throws -> MessageReaction? {
        let stored = try await FileTranscriptStore(baseDirectory: directory).findMessage(id: message.id, conversationID: message.conversationID)
        return try #require(stored).ownReaction
    }

    /// Checks that the user has `emojis` on the 1:1 chat's message, and still has once the archive returned every reaction
    /// sent, refused ones too, at a time later than any stored.
    func expectOwn(_ emojis: [String], sourceLocation: SourceLocation = #_sourceLocation) async throws {
        #expect(try await ownReaction()?.emojis ?? [] == emojis, sourceLocation: sourceLocation)
        try await readArchive(sent(), sentAt: Date(timeIntervalSinceNow: 7200))
        #expect(try await ownReaction()?.emojis ?? [] == emojis, "After the archive was read", sourceLocation: sourceLocation)
    }
}
