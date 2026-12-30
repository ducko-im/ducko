import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let accountJID = "alice@example.com"
private let contactJID = BareJID(localPart: "contact", domainPart: "example.com")!
private let roomJID = BareJID(localPart: "room", domainPart: "conference.example.com")!

/// How a message the user sent from another device reaches this one.
private enum Answer: CaseIterable {
    case text, file, encrypted, privateMessage, roomMessage

    func conversation(accountID: UUID) -> Conversation {
        let jid = switch self {
        case .text, .file, .encrypted: contactJID
        case .privateMessage, .roomMessage: roomJID
        }
        return Conversation(
            id: UUID(), accountID: accountID, jid: jid, type: self == .roomMessage ? .groupchat : .chat, isMuted: false, unreadCount: 2,
            roomNickname: self == .roomMessage ? "me" : nil, occupantNickname: self == .privateMessage ? "bob" : nil, createdAt: .distantPast
        )
    }

    @MainActor
    func arrive(in conversation: Conversation, at service: ChatService, accountID: UUID) async {
        switch self {
        case .text: await service.handleEvent(.messageCarbonSent(sentCarbon(to: "\(contactJID)", [textElement("body", "Yes")])), accountID: accountID)
        case .file:
            var file = DuckoXMPP.XMLElement(name: "x", namespace: XMPPNamespaces.oob)
            file.addChild(textElement("url", "https://example.com/photo.jpg"))
            await service.handleEvent(.messageCarbonSent(sentCarbon(to: "\(contactJID)", [file])), accountID: accountID)
        case .encrypted:
            let stanza = sentCarbon(to: "\(contactJID)", []).message
            await service.ingestEncryptedMessage(
                EncryptedArrival(
                    stanza: stanza, content: EncryptedContent(encryptedOutcome(of: stanza, body: "Yes")), sender: contactJID.description,
                    isOutgoing: true, sentTime: Date()
                ),
                in: conversation, accountID: accountID
            )
        case .privateMessage:
            await service.handleEvent(.messageCarbonSent(sentCarbon(to: "\(roomJID)/bob", [textElement("body", "Yes")])), accountID: accountID)
        case .roomMessage: await service.handleEvent(roomEcho(id: "own-1"), accountID: accountID)
        }
    }
}

private func textElement(_ name: String, _ text: String) -> DuckoXMPP.XMLElement {
    var element = DuckoXMPP.XMLElement(name: name)
    element.addText(text)
    return element
}

private func marker(_ name: String, naming id: String) -> DuckoXMPP.XMLElement {
    DuckoXMPP.XMLElement(name: name, namespace: XMPPNamespaces.chatMarkers, attributes: ["id": id])
}

private func originID(_ id: String) -> DuckoXMPP.XMLElement {
    DuckoXMPP.XMLElement(name: "origin-id", namespace: XMPPNamespaces.stanzaID, attributes: ["id": id])
}

private func sentCarbon(to recipient: String, id: String = "own-1", _ children: [DuckoXMPP.XMLElement]) -> ForwardedMessage {
    var element = DuckoXMPP.XMLElement(name: "message", attributes: ["type": "chat", "from": "\(accountJID)/phone", "to": recipient, "id": id])
    for child in children {
        element.addChild(child)
    }
    return ForwardedMessage(message: XMPPMessage(element: element), timestamp: nil)
}

/// A message the user wrote in the room as `me`, as the room relays it, stamped with `sentTime` when it is history.
private func roomMessage(
    id: String, originID: String? = nil, serverID: String? = nil, body: String? = "Yes", replayedFrom sentTime: Date? = nil
) -> XMPPMessage {
    var message = XMPPMessage(type: .groupchat, to: JID.parse(accountJID), id: id)
    message.from = JID.parse("\(roomJID)/me")
    message.body = body
    if let id = originID {
        message.element.addChild(DuckoCoreTests.originID(id))
    }
    if let serverID {
        message.element.addChild(DuckoXMPP.XMLElement(
            name: "stanza-id", namespace: XMPPNamespaces.stanzaID, attributes: ["id": serverID, "by": roomJID.description]
        ))
    }
    if let sentTime {
        message.element.addChild(DuckoXMPP.XMLElement(
            name: "delay", namespace: XMPPNamespaces.delay, attributes: ["from": roomJID.description, "stamp": sentTime.formatted(.iso8601)]
        ))
    }
    return message
}

/// In a room without occupant ids, the stored nickname tells which messages are the user's.
private let author = RoomAuthorIdentity(roomSupportsOccupantIDs: false)

private func roomEcho(id: String, originID: String? = nil, serverID: String? = nil, body: String = "Yes") -> XMPPEvent {
    .roomMessageReceived(roomMessage(id: id, originID: originID, serverID: serverID, body: body), author: author)
}

/// A chat with two unread messages, received a minute ago.
@MainActor
private struct UnreadChat {
    let store = MockPersistenceStore()
    let transcripts = MockTranscriptStore()
    let accountService: AccountService
    let service: ChatService
    let accountID: UUID
    let conversation: Conversation

    init(_ answer: Answer = .text) async throws {
        self.accountService = makeAccountService(store: store)
        self.service = ChatService(store: store, transcripts: transcripts, filterPipeline: MessageFilterPipeline())
        service.featureSource = FixedFeatureSource.archiving()
        service.setAccountService(accountService)
        self.accountID = try await accountService.createAccount(jidString: accountJID)
        self.conversation = answer.conversation(accountID: accountID)
        await store.addConversation(conversation)
        if answer == .privateMessage {
            // Only a room the user has makes the address an occupant's.
            await store.addConversation(Answer.roomMessage.conversation(accountID: accountID))
        }
        for index in 1 ... 2 {
            await transcripts.addMessage(received("in-\(index)", at: Date().addingTimeInterval(TimeInterval(index - 60))))
        }
        try await service.loadConversations(for: accountID)
    }

    func received(_ id: String, at date: Date) -> ChatMessage {
        ChatMessage(
            id: UUID(), conversationID: conversation.id, stanzaID: id, fromJID: conversation.occupantNickname ?? contactJID.description, body: id,
            timestamp: date, isOutgoing: false, isDelivered: false, isEdited: false, type: conversation.type.rawValue
        )
    }

    var unreadCount: Int? {
        service.openConversations.first { $0.id == conversation.id }?.unreadCount
    }

    func messages() async throws -> [ChatMessage] {
        try await transcripts.fetchMessages(for: conversation.id, before: nil, limit: 50).reversed()
    }

    /// A message the contact sends as `id`.
    func incoming(_ id: String) -> XMPPMessage {
        var message = XMPPMessage(type: .chat, to: JID.parse(accountJID), id: id)
        message.from = JID.parse("\(contactJID)/desktop")
        message.body = id
        return message
    }

    /// Has another device mark the contact's message `id` as displayed.
    func markElsewhere(_ id: String, in chat: BareJID = contactJID) async {
        await service.handleEvent(.messageCarbonSent(sentCarbon(to: "\(chat)", [marker("displayed", naming: id)])), accountID: accountID)
    }

    /// The count as stored, since what an archive returns shows only once its catch-up ends.
    func storedUnreadCount() async throws -> Int? {
        try await store.fetchConversations(for: accountID).first { $0.id == conversation.id }?.unreadCount
    }

    /// Reads `message` from the chat's archive, which has it under `archiveID`, as a catch-up does. It was sent `delay`
    /// seconds from now.
    func readArchive(
        _ message: XMPPMessage, archiveID: String, sentIn delay: TimeInterval = 60, decryptedAs content: EncryptedContent? = nil
    ) async throws {
        let sentAt = Date().addingTimeInterval(delay)
        var read = await service.archiveRead(
            of: conversation, roomSupportsOccupantIDs: false, isCatchUp: true, countsSince: .distantPast, accountID: accountID
        )
        read.decrypted[archiveID] = content
        _ = try await service.storeArchivedEntry(
            ArchivedMessage(messageID: archiveID, forwarded: ForwardedMessage(message: message, timestamp: sentAt.formatted(.iso8601))),
            in: conversation, read: read, accountJID: #require(BareJID.parse(accountJID)), accountID: accountID
        )
    }
}

/// A chat the user answered on another device counts as read up to the answer.
@MainActor
struct ChatServiceAnsweredElsewhereTests {
    @Test(arguments: Answer.allCases)
    private func `an answer from another device reads the chat up to it, and what comes after is new`(answer: Answer) async throws {
        let chat = try await UnreadChat(answer)
        var settled: [SettledMessages] = []
        var notified = 0
        chat.service.onMessagesSettled = { settled.append($0) }

        await answer.arrive(in: chat.conversation, at: chat.service, accountID: chat.accountID)

        #expect(try await chat.messages().map(\.isOutgoing) == [false, false, true])
        #expect(chat.unreadCount == 0)
        #expect(settled == [.read(conversationID: chat.conversation.id, later: [])])

        chat.service.onIncomingMessage = { _, _ in notified += 1 }
        let later = chat.received("in-3", at: Date().addingTimeInterval(60))
        await chat.service.receiveMessage(later, in: chat.conversation, accountID: chat.accountID)

        #expect(chat.unreadCount == 1)
        #expect(await chat.service.unreadStart(in: chat.conversation.id)?.messageID == later.id)
        #expect(notified == 1)
    }

    /// The user can fix a message without having read what came after it.
    @Test func `a correction from another device leaves the count`() async throws {
        let chat = try await UnreadChat()
        await Answer.text.arrive(in: chat.conversation, at: chat.service, accountID: chat.accountID)
        await chat.service.receiveMessage(chat.received("in-3", at: Date().addingTimeInterval(60)), in: chat.conversation, accountID: chat.accountID)
        let correction = DuckoXMPP.XMLElement(name: "replace", namespace: XMPPNamespaces.messageCorrect, attributes: ["id": "own-1"])

        await chat.service.handleEvent(
            .messageCarbonSent(sentCarbon(to: "\(contactJID)", id: "own-2", [textElement("body", "No"), correction])), accountID: chat.accountID
        )

        #expect(try await chat.messages().map(\.body) == ["in-1", "in-2", "No", "in-3"])
        #expect(chat.unreadCount == 1)
    }

    /// `ducko send` stores its message in the transcripts it shares with the app, whose copy then comes as a carbon.
    @Test func `a message a command on this Mac sent leaves the count`() async throws {
        let chat = try await UnreadChat()
        var sent = chat.received("own-1", at: Date())
        sent.isOutgoing = true
        await chat.transcripts.addMessage(sent)

        await Answer.text.arrive(in: chat.conversation, at: chat.service, accountID: chat.accountID)

        #expect(try await chat.messages().count == 3)
        #expect(chat.unreadCount == 2)
    }

    // MARK: - Rooms

    /// A stream that resumes delivers the room's message again. The room can give it an id of its own.
    @Test(arguments: [("own-1", nil), ("own-1", "srv-1"), ("restamped", nil)])
    func `a room message from another device is stored once, however often the room relays it`(id: String, serverID: String?) async throws {
        let chat = try await UnreadChat(.roomMessage)
        let echo = roomEcho(id: id, originID: id == "own-1" ? nil : "own-1", serverID: serverID)

        for _ in 0 ..< 2 {
            await chat.service.handleEvent(echo, accountID: chat.accountID)
        }

        let own = try await chat.messages().filter(\.isOutgoing)
        #expect(own.map(\.body) == ["Yes"])
        #expect(own.map(\.serverID) == [serverID])
    }

    /// Openfire archives a room message under another id than its live copy carries. A gateway to IRC relays each line of a
    /// message as one of its own, all under the origin-id of the whole.
    @Test(arguments: [nil, "live-1"])
    func `the archive's copy of the phone's room message is not stored beside it, and another line of it is`(liveID: String?) async throws {
        let chat = try await UnreadChat(.roomMessage)
        await chat.service.handleEvent(roomEcho(id: "restamped", originID: "own-1", serverID: liveID), accountID: chat.accountID)

        for (archiveID, line) in [("arch-1", "Yes"), ("arch-2", "Tomorrow")] {
            try await chat.readArchive(roomMessage(id: "restamped", originID: "own-1", body: line), archiveID: archiveID)
        }

        let own = try await chat.messages().filter(\.isOutgoing)
        #expect(own.map(\.body) == ["Yes", "Tomorrow"])
        #expect(own.map(\.serverID) == [liveID ?? "arch-1", "arch-2"])
    }

    /// Only the first line keeps the message's id, whether or not the gateway gives out archive ids.
    @Test(arguments: [nil, "live"])
    func `every line of the phone's message that a gateway relays is stored`(liveID: String?) async throws {
        let chat = try await UnreadChat(.roomMessage)

        for (index, (id, line)) in [("own-1", "Yes"), ("restamped", "Tomorrow")].enumerated() {
            await chat.service.handleEvent(
                roomEcho(id: id, originID: "own-1", serverID: liveID.map { "\($0)-\(index)" }, body: line), accountID: chat.accountID
            )
        }

        #expect(try await chat.messages().filter(\.isOutgoing).map(\.body) == ["Yes", "Tomorrow"])
    }

    private enum Change: CaseIterable {
        case none, corrected, retracted
    }

    /// Openfire's archive can be read before the room relays its copy, as on a join after a lost connection, and the clocks
    /// of the two can differ.
    @Test(arguments: [true, false], Change.allCases)
    private func `a room message Openfire knows by two ids is stored once, whichever copy comes first`(archiveFirst: Bool, change: Change) async throws {
        let chat = try await UnreadChat(.roomMessage)
        let message = roomMessage(id: "own-1", originID: "own-1")
        let live = roomEcho(id: "own-1", originID: "own-1", serverID: "live-1")
        if archiveFirst {
            try await chat.readArchive(message, archiveID: "arch-1", sentIn: -10)
        } else {
            await chat.service.handleEvent(live, accountID: chat.accountID)
        }
        let row = try #require(await chat.messages().first(where: \.isOutgoing))
        if change != .none {
            try await chat.transcripts.appendAmendment(
                TranscriptAmendment(action: change == .corrected ? .edit : .retract, targetMessageID: row.id, body: change == .corrected ? "No" : nil),
                conversationID: chat.conversation.id
            )
        }

        if archiveFirst {
            await chat.service.handleEvent(live, accountID: chat.accountID)
        } else {
            try await chat.readArchive(message, archiveID: "arch-1")
        }

        let own = try await chat.messages().filter(\.isOutgoing)
        #expect(own.map(\.id) == [row.id])
        #expect(own.map(\.serverID) == [archiveFirst ? "arch-1" : "live-1"])
    }

    /// This device can read the first copy only, since a message decrypts once.
    @Test(arguments: [false, true])
    func `the second, unreadable copy of the phone's encrypted room message adds no notice`(archiveFirst: Bool) async throws {
        let chat = try await UnreadChat(.roomMessage)
        var stanza = roomMessage(id: "own-1", originID: "own-1", serverID: "live-1", body: nil)
        var encrypted = DuckoXMPP.XMLElement(name: "encrypted", namespace: XMPPNamespaces.omemo)
        encrypted.addChild(DuckoXMPP.XMLElement(name: "payload"))
        stanza.element.addChild(encrypted)
        let bodies = ["Yes", nil]

        for (isArchived, body) in zip([archiveFirst, !archiveFirst], bodies) {
            let content = EncryptedContent(encryptedOutcome(of: stanza, body: body))
            if isArchived {
                try await chat.readArchive(stanza, archiveID: "arch-1", decryptedAs: content)
            } else {
                await chat.service.receiveEncryptedMessage(stanza, content: content, origin: .live, roomAuthor: author, accountID: chat.accountID)
            }
        }

        #expect(try await chat.messages().filter(\.isOutgoing).map(\.body) == ["Yes"])
    }

    /// Without an origin-id, only the message id tells two messages with one text apart, and it can come again.
    @Test func `a short answer from a client that starts its ids over is stored beside the older one`() async throws {
        let chat = try await UnreadChat(.roomMessage)
        await chat.service.handleEvent(roomEcho(id: "1", serverID: "live-1"), accountID: chat.accountID)

        try await chat.readArchive(roomMessage(id: "1"), archiveID: "arch-2", sentIn: 3600)

        #expect(try await chat.messages().filter(\.isOutgoing).map(\.serverID) == ["live-1", "arch-2"])
    }

    /// A receipt or a correction names the message id, so that is what every other message goes by.
    @Test func `only the user's own room message keeps an origin-id beside its message id`() async throws {
        let direct = try await UnreadChat()
        await direct.service.handleEvent(
            .messageCarbonSent(sentCarbon(to: "\(contactJID)", [textElement("body", "Yes"), originID("origin-1")])), accountID: direct.accountID
        )
        let room = try await UnreadChat(.roomMessage)
        var other = roomMessage(id: "bob-1", originID: "origin-2")
        other.from = JID.parse("\(roomJID)/bob")
        await room.service.handleEvent(.roomMessageReceived(other, author: author), accountID: room.accountID)
        await room.service.handleEvent(roomEcho(id: "own-1", originID: "origin-1"), accountID: room.accountID)

        let stored = try await direct.messages().suffix(1) + room.messages().suffix(2)
        #expect(stored.map(\.stanzaID) == ["own-1", "bob-1", "own-1"])
        #expect(stored.map(\.originID) == [nil, nil, "origin-1"])
    }

    private enum Route: CaseIterable {
        case live, encrypted, archive
    }

    /// The room can have given the message another id, and some clients use two of their own. Without occupant ids, the
    /// author's real JID lets the correction through.
    @Test(arguments: Route.allCases, [("restamped", "own-1"), ("own-1", "origin-1")])
    private func `a correction finds the phone's room message by its message id or its origin-id`(
        route: Route, ids: (messageID: String, originID: String)
    ) async throws {
        let chat = try await UnreadChat(.roomMessage)
        let author = RoomAuthorIdentity(roomSupportsOccupantIDs: false, realJID: BareJID.parse(accountJID))
        var stanza = roomMessage(id: ids.messageID, originID: ids.originID)
        switch route {
        case .live: await chat.service.handleEvent(.roomMessageReceived(stanza, author: author), accountID: chat.accountID)
        case .archive:
            var user = DuckoXMPP.XMLElement(name: "x", namespace: XMPPNamespaces.mucUser)
            user.addChild(DuckoXMPP.XMLElement(name: "item", attributes: ["jid": accountJID]))
            stanza.element.addChild(user)
            try await chat.readArchive(stanza, archiveID: "arch-1")
        case .encrypted:
            stanza.body = nil
            await chat.service.receiveEncryptedMessage(
                stanza, content: EncryptedContent(encryptedOutcome(of: stanza, body: "Yes")), origin: .live, roomAuthor: author, accountID: chat.accountID
            )
        }
        var correction = roomMessage(id: "own-2", originID: "own-2", body: "No")
        correction.element.addChild(DuckoXMPP.XMLElement(name: "replace", namespace: XMPPNamespaces.messageCorrect, attributes: ["id": "own-1"]))
        let amendment = try #require(MessageAmendment(
            correction, timestamp: Date(), roomAuthor: author, in: chat.conversation, isDecrypted: route == .encrypted
        ))

        let facts = chat.service.sessionFacts(for: chat.conversation.jid, accountID: chat.accountID)
        _ = await chat.service.apply(amendment, in: chat.conversation, facts: facts)

        #expect(try await chat.messages().filter(\.isOutgoing).map(\.body) == ["No"])
        #expect(await chat.transcripts.amendments.last?.amendment.targetStanzaID == ids.messageID)
    }

    @Test func `what the user wrote in a room elsewhere while offline is read from its archive, and only what came after is new`() async throws {
        let chat = try await UnreadChat(.roomMessage)
        var later = roomMessage(id: "in-3", body: "in-3")
        later.from = JID.parse("\(roomJID)/bob")

        try await chat.readArchive(roomMessage(id: "own-1"), archiveID: "arch-1", sentIn: 60)
        try await chat.readArchive(later, archiveID: "arch-2", sentIn: 120)

        #expect(try await chat.messages().map(\.isOutgoing) == [false, false, true, false])
        #expect(try await chat.store.fetchConversations(for: chat.accountID).map(\.unreadCount) == [1])
        #expect(await chat.service.unreadStart(in: chat.conversation.id)?.messageCount == 1)
    }

    /// The room can change a message's id and text on its way, and a gateway to IRC splits it into lines. The archive can
    /// return the copies without this device having seen them live. Either proves that the room has the message.
    @Test(arguments: [([true, false], 0), ([false, true], 0), ([true, true], 0), ([false, true], 7200)])
    func `the room's altered copies of a message this device sent are not stored beside it`(arrivals: [Bool], age: TimeInterval) async throws {
        let chat = try await UnreadChat(.roomMessage)
        var sent = chat.received("own-1", at: Date().addingTimeInterval(-age))
        sent.isOutgoing = true
        await chat.transcripts.addMessage(sent)

        for (index, line) in ["Altered", "Second line"].enumerated() {
            if arrivals[0] {
                await chat.service.handleEvent(
                    roomEcho(id: "line-\(index)", originID: "own-1", serverID: "srv-\(index)", body: line), accountID: chat.accountID
                )
            }
            if arrivals[1] {
                try await chat.readArchive(roomMessage(id: "line-\(index)", originID: "own-1", body: line), archiveID: "srv-\(index)", sentIn: 60 - age)
            }
        }

        let row = try #require(await chat.messages().first { $0.id == sent.id })
        #expect(row.isAcknowledged && row.serverID == nil)
        #expect(try await chat.messages().count == 3)
        #expect(try await chat.storedUnreadCount() == 2)
    }

    /// Everyone in the room can read a message's origin-id.
    @Test(arguments: [false, true], [false, true])
    func `another text under the origin-id of a message the user changed, or the room altered, long ago is shown`(
        isArchived: Bool, wasChanged: Bool
    ) async throws {
        let chat = try await UnreadChat(.roomMessage)
        var old = chat.received("own-1", at: Date().addingTimeInterval(-7200))
        old.isOutgoing = true
        if wasChanged {
            old.serverID = "srv-1"
            old.isEdited = true
        }
        await chat.transcripts.addMessage(old)

        if isArchived {
            try await chat.readArchive(roomMessage(id: "other", originID: "own-1", body: "Forged"), archiveID: "srv-2")
        } else {
            await chat.service.handleEvent(roomEcho(id: "other", originID: "own-1", serverID: "srv-2", body: "Forged"), accountID: chat.accountID)
        }

        #expect(try await chat.messages().last?.body == "Forged")
    }

    /// An interrupted stream ends the join history as far as this device knows, while the room goes on replaying it.
    @Test(arguments: [(nil, true), (false, true), (false, false)])
    func `old history that comes after an interruption adds no copy of a message the user changed or the room altered`(
        roomSupportsOccupantIDs: Bool?, wasChanged: Bool
    ) async throws {
        let chat = try await UnreadChat(.roomMessage)
        let sentTime = Date().addingTimeInterval(-7200)
        var old = chat.received("own-1", at: sentTime)
        old.isOutgoing = true
        if wasChanged {
            old.serverID = "srv-1"
            old.isEdited = true
        }
        await chat.transcripts.addMessage(old)

        await chat.service.handleEvent(
            .roomMessageReceived(
                roomMessage(id: "own-1", originID: "own-1", body: "Before", replayedFrom: sentTime),
                author: RoomAuthorIdentity(roomSupportsOccupantIDs: roomSupportsOccupantIDs)
            ),
            accountID: chat.accountID
        )

        #expect(try await chat.messages().filter { $0.body == "Before" }.isEmpty)
        #expect(try await chat.messages().count == 3)
    }

    @Test(arguments: [nil, false])
    func `old encrypted history that comes after an interruption adds no notice for a message the user changed`(
        roomSupportsOccupantIDs: Bool?
    ) async throws {
        let chat = try await UnreadChat(.roomMessage)
        let sentTime = Date().addingTimeInterval(-7200)
        var old = chat.received("own-1", at: sentTime)
        old.isOutgoing = true
        old.isEncrypted = true
        old.serverID = "srv-1"
        old.isEdited = true
        await chat.transcripts.addMessage(old)
        let stanza = roomMessage(id: "restamped", originID: "own-1", body: nil, replayedFrom: sentTime)

        await chat.service.receiveEncryptedMessage(
            stanza, content: EncryptedContent(encryptedOutcome(of: stanza, body: nil)), origin: .live,
            roomAuthor: RoomAuthorIdentity(roomSupportsOccupantIDs: roomSupportsOccupantIDs), accountID: chat.accountID
        )

        #expect(try await chat.messages().count == 3)
    }

    /// The live copy looked for the archive's before that was stored.
    @Test func `a room message whose live and archived copies arrive together is stored once`() async throws {
        let chat = try await UnreadChat(.roomMessage)
        let (hold, release) = AsyncStream.makeStream(of: Void.self)
        _ = chat.service.enqueueOperation(in: chat.conversation.id, accountID: chat.accountID) {
            for await _ in hold {}
        }

        let archived = Task { try await chat.readArchive(roomMessage(id: "own-1", originID: "own-1"), archiveID: "arch-1", sentIn: -10) }
        try await eventually { chat.service.chatQueues[.conversation(chat.conversation.id)]?.pending == 2 }
        let live = Task { await chat.service.handleEvent(roomEcho(id: "own-1", originID: "own-1", serverID: "live-1"), accountID: chat.accountID) }
        try await eventually { chat.service.chatQueues[.conversation(chat.conversation.id)]?.pending == 3 }
        release.finish()
        try await archived.value
        await live.value

        #expect(try await chat.messages().filter(\.isOutgoing).count == 1)
    }

    /// Some clients leave the origin-id out where the room keeps message ids. Openfire's two ids then count as one
    /// message's only when both copies name the same second. The room's features can be unknown, as after a look-up that
    /// failed.
    @Test(arguments: [nil, "own-1"])
    func `a room message the archive brought first is not stored again when the room replays it`(originID: String?) async throws {
        let chat = try await UnreadChat(.roomMessage)
        let sentAt = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) - 9.5)
        try await chat.readArchive(roomMessage(id: "own-1", originID: originID), archiveID: "arch-1", sentIn: sentAt.timeIntervalSinceNow)
        var replayed = roomMessage(id: "own-1", originID: originID, serverID: "live-1")
        replayed.element.addChild(DuckoXMPP.XMLElement(
            name: "delay", namespace: XMPPNamespaces.delay, attributes: ["from": "example.com", "stamp": sentAt.formatted(.iso8601)]
        ))

        let author = originID == nil ? author : RoomAuthorIdentity(roomSupportsOccupantIDs: nil)
        await chat.service.handleEvent(.roomMessageReceived(replayed, author: author), accountID: chat.accountID)

        #expect(try await chat.messages().map(\.serverID) == [nil, nil, "arch-1"])
    }

    /// The user's correction in Ducko names the first line, and comes back from the room.
    @Test func `a correction changes the line whose message id it names, not another one under the same origin-id`() async throws {
        let chat = try await UnreadChat(.roomMessage)
        let author = RoomAuthorIdentity(roomSupportsOccupantIDs: false, realJID: BareJID.parse(accountJID))
        for (id, line) in [("own-1", "Yes"), ("restamped", "Tomorrow")] {
            await chat.service.handleEvent(
                .roomMessageReceived(roomMessage(id: id, originID: "own-1", body: line), author: author), accountID: chat.accountID
            )
        }
        let sender = try #require(JID.parse("\(roomJID)/me"))

        await chat.service.handleEvent(
            .correction(originalID: "own-1", newBody: "No", from: sender, messageType: .groupchat, roomAuthor: author), accountID: chat.accountID
        )

        #expect(try await chat.messages().filter(\.isOutgoing).map(\.body) == ["No", "Tomorrow"])
    }

    // MARK: - Displayed Markers

    /// One of the user's own messages can carry the same id as the contact's, and so can an old one of the contact's.
    @Test(arguments: [("in-1", 1), ("in-2", 0)])
    func `a displayed marker another device sent reads the chat up to the contact's message it names`(id: String, unread: Int) async throws {
        let chat = try await UnreadChat()
        await chat.transcripts.addMessage(chat.received(id, at: Date().addingTimeInterval(-120)))
        var sent = chat.received(id, at: Date().addingTimeInterval(-30))
        sent.isOutgoing = true
        await chat.transcripts.addMessage(sent)
        let receipt = DuckoXMPP.XMLElement(name: "received", namespace: XMPPNamespaces.receipts, attributes: ["id": id])

        await chat.service.handleEvent(
            .messageCarbonSent(sentCarbon(to: "\(contactJID)/phone", [receipt, marker("displayed", naming: id)])), accountID: chat.accountID
        )

        #expect(chat.unreadCount == unread)
    }

    @Test(arguments: ["received", "acknowledged"])
    func `another marker from another device reads nothing`(name: String) async throws {
        let chat = try await UnreadChat()

        await chat.service.handleEvent(
            .messageCarbonSent(sentCarbon(to: "\(contactJID)", [marker(name, naming: "in-2")])), accountID: chat.accountID
        )

        #expect(chat.unreadCount == 2)
    }

    /// A resumed stream delivers a message and its marker in one go, and the message takes longer to be stored. The first
    /// message of a contact opens their chat only then.
    @Test(arguments: [contactJID, BareJID(localPart: "stranger", domainPart: "example.com")!])
    func `a message whose displayed marker came first is read once it is stored, and the next one is new`(sender: BareJID) async throws {
        let chat = try await UnreadChat()
        await chat.markElsewhere("in-3", in: sender)
        // On its own, it reads nothing.
        #expect(chat.unreadCount == 2)

        for (id, unread) in [("in-3", 0), ("in-4", 1)] {
            var message = chat.incoming(id)
            message.from = JID.parse("\(sender)/desktop")
            await chat.service.handleEvent(.messageReceived(message), accountID: chat.accountID)

            #expect(chat.service.openConversations.first { $0.jid == sender }?.unreadCount == unread)
        }
    }

    /// The first message of a contact has no chat yet. An old marker can be from a chat with them that was deleted.
    @Test func `an old archived marker does not take the place of one for a contact's first message`() async throws {
        let chat = try await UnreadChat()
        let stranger = try #require(BareJID.parse("stranger@example.com"))
        await chat.markElsewhere("in-3", in: stranger)
        await chat.service.applyDisplayedMarkerSentElsewhere(naming: "gone", inChatWith: stranger, accountID: chat.accountID, isArchived: true)
        var message = chat.incoming("in-3")
        message.from = JID.parse("\(stranger)/desktop")

        await chat.service.handleEvent(.messageReceived(message), accountID: chat.accountID)

        #expect(chat.service.openConversations.first { $0.jid == stranger }?.unreadCount == 0)
    }

    /// Encrypted messages and those of a catch-up take longest to be stored.
    @Test(arguments: Route.allCases)
    private func `of several markers that come before their messages, the latest counts, however these arrive`(route: Route) async throws {
        let chat = try await UnreadChat()
        await chat.markElsewhere("in-3")
        await chat.markElsewhere("in-4")

        for (index, unread) in [3, 0, 1].enumerated() {
            let message = chat.incoming("in-\(index + 3)")
            switch route {
            case .live: await chat.service.handleEvent(.messageReceived(message), accountID: chat.accountID)
            case .encrypted:
                let content = EncryptedContent(encryptedOutcome(of: message, body: "in"))
                await chat.service.receiveEncryptedMessage(message, content: content, origin: .live, roomAuthor: nil, accountID: chat.accountID)
            case .archive: try await chat.readArchive(message, archiveID: "arch-\(index)", sentIn: TimeInterval(index + 1))
            }

            #expect(try await chat.storedUnreadCount() == unread)
        }
    }

    /// The phone can tell by a marker and by its read position (XEP-0490). A client that starts its ids over uses one again.
    @Test func `a marker counts for one message only, also when a read position names it too`() async throws {
        let chat = try await UnreadChat()
        await chat.markElsewhere("in-3")
        try chat.service.setReadElsewhere(
            [DisplayedPosition(chat: .bare(contactJID), stanzaID: "srv-3", assignedBy: #require(BareJID.parse(accountJID)))], accountID: chat.accountID
        )

        for (serverID, unread) in [("srv-3", 0), ("srv-4", 1)] {
            var message = chat.received("in-3", at: Date())
            message.serverID = serverID
            await chat.service.receiveMessage(message, in: chat.conversation, accountID: chat.accountID)

            #expect(chat.unreadCount == unread)
        }
    }

    @Test func `a new session forgets a marker whose message never came`() async throws {
        let chat = try await UnreadChat()
        await chat.markElsewhere("in-3")

        chat.service.startSession(accountID: chat.accountID)
        await chat.service.handleEvent(.messageReceived(chat.incoming("in-3")), accountID: chat.accountID)

        #expect(try await chat.storedUnreadCount() == 3)
    }

    @Test func `an answer that carries a marker is stored`() async throws {
        let chat = try await UnreadChat()

        await chat.service.handleEvent(
            .messageCarbonSent(sentCarbon(to: "\(contactJID)", [textElement("body", "Yes"), marker("displayed", naming: "in-1")])),
            accountID: chat.accountID
        )

        #expect(try await chat.messages().map(\.body) == ["in-1", "in-2", "Yes"])
        #expect(chat.unreadCount == 0)
    }

    // MARK: - Catch-up

    private static let accountCreatedAt = Date(timeIntervalSince1970: 1_770_000_000)

    /// An entry of the account's archive, `minute` minutes into the time it was offline.
    private static func entry(_ id: String, minute: Int, isOwn: Bool = false, _ content: String? = nil) -> ArchiveEntry {
        let (from, to) = isOwn ? ("\(accountJID)/phone", contactJID.description) : ("\(contactJID)/phone", accountJID)
        return ArchiveEntry(
            archiveID: "arch-\(id)", message: "<message from='\(from)' to='\(to)' type='chat' id='\(id)'>\(content ?? "<body>\(id)</body>")</message>",
            stamp: "2026-03-01T10:0\(minute):00Z"
        )
    }

    private func connect() async throws -> CatchUpHarness {
        try await CatchUpHarness.connect(accountCreatedAt: Self.accountCreatedAt)
    }

    private func unreadStart(_ harness: CatchUpHarness) async throws -> (body: String?, unread: Int) {
        let chat = try #require(harness.chatService.openConversations.first { $0.jid == contactJID })
        let start = await harness.chatService.unreadStart(in: chat.id)
        let messages = await harness.transcripts.messages
        return (messages.first { $0.id == start?.messageID }?.body, chat.unreadCount)
    }

    private nonisolated static func displayed(naming id: String) -> String {
        "<displayed xmlns='\(XMPPNamespaces.chatMarkers)' id='\(id)'/><store xmlns='urn:xmpp:hints'/>"
    }

    /// A message that carries a marker is a message all the same.
    @Test(arguments: [("<body>own</body>", 3), (displayed(naming: "m1"), 2), ("<body>own</body>" + displayed(naming: "m1"), 3)])
    func `what the user answered or read elsewhere while offline is read, and only what came after is new`(content: String, stored: Int) async throws {
        let harness = try await connect()

        _ = try await harness.catchUp(pages: [[
            Self.entry("m1", minute: 1), Self.entry("own", minute: 2, isOwn: true, content), Self.entry("m2", minute: 3)
        ]])

        let (start, unread) = try await unreadStart(harness)
        #expect(start == "m2")
        #expect(unread == 1)
        #expect(await harness.transcripts.messages.count == stored)
        await harness.disconnect()
    }

    /// The phone read `m2` while the catch-up ran. The archive's marker names a message from before the time it covers.
    @Test func `an older marker from the archive does not take the place of one that waits for its message`() async throws {
        let harness = try await connect()
        harness.chatService.startSession(accountID: harness.accountID)
        let tasks = await harness.startCatchUp()
        await harness.chatService.handleEvent(
            .messageCarbonSent(sentCarbon(to: "\(contactJID)", [marker("displayed", naming: "m2")])), accountID: harness.accountID
        )
        var answered: Set<String> = []

        try await harness.answerNextQuery(with: [
            Self.entry("m1", minute: 1), Self.entry("own", minute: 2, isOwn: true, Self.displayed(naming: "gone")), Self.entry("m2", minute: 3),
            Self.entry("m3", minute: 4)
        ], answered: &answered)
        try await CatchUpHarness.drain(tasks)

        let (start, unread) = try await unreadStart(harness)
        #expect(start == "m3")
        #expect(unread == 1)
        await harness.disconnect()
    }

    /// The encryption does not cover it, as with one a carbon brings.
    @Test func `a marker beside encrypted keys in the archive reads nothing`() async throws {
        let harness = try await connect()
        let keysOnly = "<encrypted xmlns='\(XMPPNamespaces.omemo)'><header sid='1'/></encrypted>"

        _ = try await harness.catchUp(pages: [[
            Self.entry("m1", minute: 1), Self.entry("own", minute: 2, isOwn: true, keysOnly + Self.displayed(naming: "m1"))
        ]])

        #expect(try await unreadStart(harness).unread == 1)
        await harness.disconnect()
    }

    /// `ducko history --server` reads the older messages before catch-up gets to them.
    @Test func `an answer an older-history read stored before catch-up reads the chat too`() async throws {
        let harness = try await connect()
        var answered: Set<String> = []
        let page = [Self.entry("m1", minute: 1), Self.entry("own", minute: 2, isOwn: true)]
        let fetch = Task {
            try await harness.chatService.fetchServerHistory(jid: contactJID, accountID: harness.accountID, before: nil, limit: 50)
        }
        try await harness.answerNextQuery(with: page, answered: &answered)
        _ = try await fetch.value

        _ = try await harness.catchUp(pages: [page])

        #expect(try await unreadStart(harness).unread == 0)
        await harness.disconnect()
    }
}
