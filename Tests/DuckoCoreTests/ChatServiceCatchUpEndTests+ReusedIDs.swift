import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let contactJID = BareJID(localPart: "contact", domainPart: "example.com")!
private let roomJID = BareJID(localPart: "room", domainPart: "conference.example.com")!

/// Which messages with one id are copies of each other.
extension ChatServiceCatchUpEndTests {
    /// A client that starts its ids over gives `m1` out again. Openfire archives a message under another id than its live
    /// copy carries, so two copies sent in one second can differ in it.
    @Test(arguments: [("2026-03-01T10:05:00Z", 2), ("2026-03-01T10:00:00Z", 1)])
    func `a room message with a used id and another archive id is a new one, unless both were sent in one second`(
        replay: (stamp: String, count: Int)
    ) async throws {
        let harness = try await connect(with: [roomJID]) { transcripts, conversation in
            try await transcripts.addMessage(Self.stored("m1", in: conversation, serverID: "R1", at: "2026-03-01T10:00:00Z"))
        }

        await confirmJoin(in: harness)
        await harness.chatService.handleEvent(
            .roomMessageReceived(roomMessage("m1", delayed: replay.stamp, serverID: "R2")), accountID: harness.accountID
        )

        #expect(await harness.transcripts.messages.count == replay.count)
        await harness.disconnect()
    }

    /// The user's other client starts its ids over too.
    @Test func `a message sent from another device with a used id and another archive id is a new one`() async throws {
        let harness = try await connect(with: [contactJID]) { transcripts, conversation in
            try await transcripts.addMessage(Self.stored("m1", in: conversation, serverID: "arch-m1", at: "2026-03-01T10:00:00Z", isOutgoing: true))
        }
        let message = sentMessage("m1", to: contactJID, serverID: "arch-m2")

        await harness.chatService.handleEvent(.messageCarbonSent(ForwardedMessage(message: message, timestamp: nil)), accountID: harness.accountID)

        #expect(await harness.transcripts.messages.map(\.body) == ["m1", "on my way"])
        await harness.disconnect()
    }

    /// What the user wrote on their phone.
    private func sentMessage(_ id: String, to jid: BareJID, serverID: String? = nil) -> XMPPMessage {
        var message = XMPPMessage(type: .chat, to: .bare(jid), id: id)
        message.from = JID.parse("alice@example.com/phone")
        message.body = "on my way"
        if let serverID {
            message.element.addChild(DuckoXMPP.XMLElement(
                name: "stanza-id", namespace: XMPPNamespaces.stanzaID, attributes: ["id": serverID, "by": "alice@example.com"]
            ))
        }
        return message
    }

    /// Without archive ids, only the direction tells them apart.
    @Test func `a message sent from another device is no copy of a received one with its id`() async throws {
        let harness = try await connect(with: [contactJID]) { transcripts, conversation in
            try await transcripts.addMessage(Self.stored("m1", in: conversation, at: "2026-03-01T10:00:00Z"))
        }

        for _ in 0 ..< 2 {
            let sent = ForwardedMessage(message: sentMessage("m1", to: contactJID), timestamp: nil)
            await harness.chatService.handleEvent(.messageCarbonSent(sent), accountID: harness.accountID)
        }

        #expect(await harness.transcripts.messages.map(\.isOutgoing) == [false, true])
        await harness.disconnect()
    }

    /// An occupant can take any nickname.
    @Test func `an occupant named like the user's address does not pass for the user`() async throws {
        let harness = try await connect(with: [roomJID])
        let nickname = "alice@example.com"
        let conversation = try await harness.chatService.openMUCPMConversation(
            roomJIDString: roomJID.description, nickname: nickname, accountID: harness.accountID
        )
        await harness.transcripts.addMessage(ChatMessage(
            id: UUID(), conversationID: conversation.id, stanzaID: "m1", fromJID: nickname, body: "hi", timestamp: Date(), isOutgoing: false,
            isDelivered: false, isEdited: false, type: "chat"
        ))
        var message = sentMessage("m1", to: roomJID)
        message.to = JID.parse("\(roomJID)/\(nickname)")

        await harness.chatService.handleEvent(.messageCarbonSent(ForwardedMessage(message: message, timestamp: nil)), accountID: harness.accountID)

        #expect(await harness.transcripts.messages.map(\.isOutgoing) == [false, true])
        await harness.disconnect()
    }

    /// The server sends such a message back, and its carbon.
    @Test func `the carbon of a message to the user's own address is a copy of the one received`() async throws {
        let ownJID = try #require(BareJID(localPart: "alice", domainPart: "example.com"))
        let harness = try await connect(with: [])
        let message = sentMessage("m1", to: ownJID)
        await harness.chatService.handleEvent(.messageReceived(message), accountID: harness.accountID)
        try #require(await harness.transcripts.messages.map(\.isOutgoing) == [false])

        await harness.chatService.handleEvent(.messageCarbonSent(ForwardedMessage(message: message, timestamp: nil)), accountID: harness.accountID)

        #expect(await harness.transcripts.messages.count == 1)
        await harness.disconnect()
    }
}
