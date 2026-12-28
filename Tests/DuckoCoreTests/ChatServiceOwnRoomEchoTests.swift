import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let testAccountID = UUID()
private let testAccountJID = BareJID(localPart: "user", domainPart: "example.com")!
private let testRoomJID = BareJID(localPart: "room", domainPart: "conference.example.com")!

/// The room the user joined as `me`, holding the user's own message `m1` as it was stored when sent: without a server ID.
@MainActor
private struct RoomWithOwnMessage {
    let store = MockPersistenceStore()
    let conversation = Conversation(
        id: UUID(), accountID: testAccountID, jid: testRoomJID, type: .groupchat,
        isMuted: false, unreadCount: 0, roomNickname: "me", createdAt: Date()
    )

    var ownMessage: ChatMessage {
        ChatMessage(
            id: UUID(), conversationID: conversation.id, stanzaID: "m1", fromJID: testRoomJID.description,
            body: "Hello room", timestamp: Date(), isOutgoing: true, isDelivered: false, isEdited: false, type: "groupchat"
        )
    }

    func makeChatService(transcripts: any TranscriptStore) -> ChatService {
        let chatService = ChatService(store: store, transcripts: transcripts, filterPipeline: MessageFilterPipeline())
        chatService.featureSource = FixedFeatureSource.archiving()
        return chatService
    }
}

/// The room's echo of `m1` under a message id the room chose, stamped with the stanza-id `srv-1` by `stampedBy`, or with
/// none when that is nil.
private func ownEcho(stampedBy: String?) -> XMPPMessage {
    var message = XMPPMessage(type: .groupchat, to: .bare(testAccountJID), id: "restamped")
    message.from = .full(FullJID(bareJID: testRoomJID, resourcePart: "me")!)
    message.body = "Hello room"
    message.element.addChild(DuckoXMPP.XMLElement(name: "origin-id", namespace: XMPPNamespaces.stanzaID, attributes: ["id": "m1"]))
    if let stampedBy {
        message.element.addChild(DuckoXMPP.XMLElement(
            name: "stanza-id", namespace: XMPPNamespaces.stanzaID, attributes: ["id": "srv-1", "by": stampedBy]
        ))
    }
    return message
}

struct ChatServiceOwnRoomEchoTests {
    @Test(arguments: [(testRoomJID.description, "srv-1"), ("other@example.com", nil)])
    @MainActor
    func `The room's echo records the room's stanza-id on the user's own message`(stampedBy: String, recorded: String?) async throws {
        let room = RoomWithOwnMessage()
        await room.store.addConversation(room.conversation)
        let transcripts = MockTranscriptStore()
        await transcripts.addMessage(room.ownMessage)
        let service = room.makeChatService(transcripts: transcripts)

        await service.handleEvent(.roomMessageReceived(ownEcho(stampedBy: stampedBy)), accountID: testAccountID)

        let messages = try await transcripts.fetchMessages(for: room.conversation.id, before: nil, limit: 50)
        #expect(messages.map(\.serverID) == [recorded])
    }

    /// The echo proves that the room has the message, also where the session reports no acknowledgements.
    @Test(arguments: [nil, "other@example.com"], [false, true])
    @MainActor
    func `The room's echo without a trusted stanza-id marks the user's own message as sent, once`(
        stampedBy: String?, awaitsAcknowledgement: Bool
    ) async throws {
        let room = RoomWithOwnMessage()
        await room.store.addConversation(room.conversation)
        let transcripts = MockTranscriptStore()
        var ownMessage = room.ownMessage
        ownMessage.awaitsAcknowledgement = awaitsAcknowledgement
        await transcripts.addMessage(ownMessage)
        let service = room.makeChatService(transcripts: transcripts)
        let revision = service.messagesRevisions[room.conversation.id]

        await service.handleEvent(.roomMessageReceived(ownEcho(stampedBy: stampedBy)), accountID: testAccountID)
        await service.handleEvent(.roomMessageReceived(ownEcho(stampedBy: stampedBy)), accountID: testAccountID)

        let stored = try await transcripts.fetchMessages(for: room.conversation.id, before: nil, limit: 50)
        #expect(stored.map(\.id) == [ownMessage.id])
        #expect(stored.first?.deliveryState == .sent)
        #expect(stored.first?.mayNotHaveBeenSent == false)
        #expect(await transcripts.amendments.count == 1)
        #expect(service.messagesRevisions[room.conversation.id] != revision)
    }

    /// Another of the user's own messages that waits for its echo, in each form that matches by its id alone or by a body
    /// they share.
    enum OtherMessage: CaseIterable {
        case sameText, edited, retracted
    }

    @Test(arguments: OtherMessage.allCases)
    @MainActor
    func `The room's echo settles only the message it names, not a newer one the user sent`(other: OtherMessage) async throws {
        let room = RoomWithOwnMessage()
        await room.store.addConversation(room.conversation)
        let transcripts = MockTranscriptStore()
        let ownMessage = room.ownMessage
        var newer = ChatMessage(
            id: UUID(), conversationID: room.conversation.id, stanzaID: "m2", fromJID: ownMessage.fromJID, body: ownMessage.body,
            timestamp: ownMessage.timestamp.addingTimeInterval(1), isOutgoing: true, isDelivered: false, isEdited: false, type: "groupchat"
        )
        switch other {
        case .sameText: break
        case .edited:
            newer.body = "Hello everyone"
            newer.isEdited = true
        case .retracted:
            newer.body = ""
            newer.isRetracted = true
        }
        try await transcripts.appendMessages([ownMessage, newer])

        await room.makeChatService(transcripts: transcripts)
            .handleEvent(.roomMessageReceived(ownEcho(stampedBy: testRoomJID.description)), accountID: testAccountID)

        let stored = try await transcripts.fetchMessages(for: room.conversation.id, before: nil, limit: 50)
        #expect(stored.map(\.id) == [newer.id, ownMessage.id])
        #expect(stored.map(\.serverID) == [nil, "srv-1"])
    }

    /// The whole transcript is searched only when the newest messages do not hold the row. One from another device can have
    /// another message id there.
    @Test(arguments: [199, 200], [false, true])
    @MainActor
    func `The room's echo finds the user's own message behind newer ones`(newerMessages: Int, isKnownByOriginID: Bool) async throws {
        let room = RoomWithOwnMessage()
        await room.store.addConversation(room.conversation)
        let transcripts = MockTranscriptStore()
        var ownMessage = room.ownMessage
        if isKnownByOriginID {
            ownMessage.originID = ownMessage.stanzaID
            ownMessage.stanzaID = "restamped"
        }
        await transcripts.addMessage(ownMessage)
        for index in 0 ..< newerMessages {
            await transcripts.addMessage(ChatMessage(
                id: UUID(), conversationID: room.conversation.id, stanzaID: "newer-\(index)", fromJID: "bob", body: "Newer",
                timestamp: ownMessage.timestamp.addingTimeInterval(Double(index + 1)), isOutgoing: false, isDelivered: false, isEdited: false,
                type: "groupchat"
            ))
        }

        await room.makeChatService(transcripts: transcripts)
            .handleEvent(.roomMessageReceived(ownEcho(stampedBy: nil)), accountID: testAccountID)

        #expect(try await transcripts.findMessage(id: ownMessage.id, conversationID: room.conversation.id)?.deliveryState == .sent)
        #expect(await transcripts.messages.count == newerMessages + 1)
        #expect(await transcripts.searchedStanzaIDs.isEmpty == (newerMessages < ChatService.sentLookback))
    }

    /// With the room's features unknown, a delayed copy under the user's nickname, such as join history, may be another
    /// occupant's who held the nickname then. Only a stored message of the user's that it matches makes it theirs.
    @Test(arguments: [false, true])
    @MainActor
    func `Join history under the user's nickname is theirs only when it matches a message they sent`(matchesSentMessage: Bool) async throws {
        let room = RoomWithOwnMessage()
        await room.store.addConversation(room.conversation)
        let transcripts = MockTranscriptStore()
        await transcripts.addMessage(room.ownMessage)
        let service = room.makeChatService(transcripts: transcripts)
        var history = ownEcho(stampedBy: testRoomJID.description)
        if !matchesSentMessage {
            history.body = "Not mine"
        }
        history.element.addChild(DuckoXMPP.XMLElement(
            name: "delay", namespace: XMPPNamespaces.delay, attributes: ["from": testRoomJID.description, "stamp": "2026-02-28T10:00:00Z"]
        ))

        await service.handleEvent(.roomMessageReceived(history, author: RoomAuthorIdentity(roomSupportsOccupantIDs: nil)), accountID: testAccountID)

        let messages = try await transcripts.fetchMessages(for: room.conversation.id, before: nil, limit: 50)
        let rows = messages.map { "\($0.body), outgoing \($0.isOutgoing), server id \($0.serverID ?? "none")" }.sorted()
        #expect(rows == (matchesSentMessage
                ? ["Hello room, outgoing true, server id srv-1"]
                : ["Hello room, outgoing true, server id none", "Not mine, outgoing false, server id srv-1"]))
    }

    @Test(arguments: [false, true])
    @MainActor
    func `Moderation by the recorded stanza-id retracts the user's own message`(coldIndex: Bool) async throws {
        try await withTemporaryDirectory { directory in
            let room = RoomWithOwnMessage()
            await room.store.addConversation(room.conversation)
            let ownMessage = room.ownMessage
            let echoTranscripts = FileTranscriptStore(baseDirectory: directory)
            try await echoTranscripts.appendMessage(ownMessage)
            await room.makeChatService(transcripts: echoTranscripts)
                .handleEvent(.roomMessageReceived(ownEcho(stampedBy: testRoomJID.description)), accountID: testAccountID)

            // A fresh store knows the recorded stanza-id only from the files.
            let transcripts = coldIndex ? FileTranscriptStore(baseDirectory: directory) : echoTranscripts
            await room.makeChatService(transcripts: transcripts).handleEvent(
                .messageModerated(originalID: "srv-1", moderator: "admin", room: testRoomJID, reason: nil),
                accountID: testAccountID
            )

            let moderated = try await transcripts.findMessage(serverID: "srv-1", conversationID: room.conversation.id)
            #expect(moderated?.id == ownMessage.id)
            #expect(moderated?.isRetracted == true)
        }
    }
}
