import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// Proof that a message arrived settles it whichever came first, the proof or the loss of its session, and the next
/// catch-up starts early enough to find that proof.
@MainActor
struct ChatServiceSendProofTests {
    /// What proves that a message arrived, other than the server's acknowledgement.
    enum Proof: CaseIterable {
        case receipt, displayedMarker, roomEcho, directArchive, roomArchive

        var route: SendRoute {
            switch self {
            case .receipt, .displayedMarker, .directArchive: .direct
            case .roomEcho, .roomArchive: .room
            }
        }

        var shownState: ChatMessage.SendState {
            switch self {
            case .receipt: .delivered
            case .displayedMarker: .read
            case .roomEcho, .directArchive, .roomArchive: .sent
            }
        }

        /// Has the proof of `message` arrive on the transport `index`.
        @MainActor
        func deliver(for message: ChatMessage, on index: Int, of harness: SendSessionHarness) async throws {
            let id = try #require(message.stanzaID)
            switch self {
            case .receipt:
                await harness.transports[index].simulateReceive(
                    "<message type='chat' from='\(sendContact)/phone'><received xmlns='urn:xmpp:receipts' id='\(id)'/></message>"
                )
            case .displayedMarker:
                await harness.transports[index].simulateReceive(
                    "<message type='chat' from='\(sendContact)/phone'><displayed xmlns='urn:xmpp:chat-markers:0' id='\(id)'/></message>"
                )
            case .roomEcho:
                try await harness.joinRoom(on: index)
                await harness.transports[index].simulateReceive(
                    "<message type='groupchat' from='\(sendRoom)/alice' id='\(id)'><body>\(message.body)</body></message>"
                )
            case .directArchive, .roomArchive:
                _ = try await harness.catchUp(on: index, returning: [ArchivedSend(message)])
            }
        }
    }

    @Test(arguments: Proof.allCases)
    func `Proof that comes before the session is lost shows at once, and nothing is reported`(proof: Proof) async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory), sessions: 2)
            try await harness.signIn()
            try await harness.joinRoom()
            try await harness.send("Hello", by: proof.route)
            let message = try #require(await harness.stored("Hello"))

            try await proof.deliver(for: message, on: 0, of: harness)

            try await eventually { try await harness.stored("Hello")?.deliveryState != nil }
            #expect(harness.chat.liveSendState(messageID: message.id) == .sending)
            #expect(try await harness.shownState(of: "Hello") == proof.shownState)
            try await harness.drop()
            try await harness.signIn(on: 1, .refusedResume(received: nil))
            try await harness.awaitSettlements()
            #expect(harness.chat.liveSendState(messageID: message.id) == nil)
            #expect(try await harness.shownState(of: "Hello") == proof.shownState)
            #expect(harness.unconfirmed.isEmpty)
            await harness.close()
        }
    }

    @Test(arguments: Proof.allCases)
    func `Proof that comes after the message was reported clears the doubt`(proof: Proof) async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory), sessions: 2)
            try await harness.signIn()
            try await harness.joinRoom()
            try await harness.send("Hello", by: proof.route)
            let message = try #require(await harness.stored("Hello"))
            try await harness.drop()
            try await harness.signIn(on: 1, .refusedResume(received: nil))
            try await eventually { harness.unconfirmed == ["Hello"] }
            #expect(try await harness.shownState(of: "Hello") == .unconfirmed)

            try await proof.deliver(for: message, on: 1, of: harness)

            try await eventually { try await harness.stored("Hello")?.deliveryState != nil }
            #expect(try await harness.shownState(of: "Hello") == proof.shownState)
            await harness.close()
        }
    }

    /// The error came before the session was lost and says what became of the message, so nothing else is reported. A
    /// displayed marker is left out, since a failed message takes none.
    @Test(arguments: Proof.allCases.filter { $0 != .displayedMarker })
    func `A message's error outlasts the loss of its session and later proof`(proof: Proof) async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory), sessions: 2)
            try await harness.signIn()
            try await harness.joinRoom()
            try await harness.send("Hello", by: proof.route)
            let message = try #require(await harness.stored("Hello"))
            let sender = proof.route.isInRoom ? sendRoom : sendContact
            await harness.transports[0].simulateReceive(
                "<message type='error' from='\(sender)' id='\(message.stanzaID ?? "")'><error type='cancel'>"
                    + "<service-unavailable xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></message>"
            )
            try await eventually { try await harness.stored("Hello")?.errorText != nil }

            try await harness.drop()
            try await harness.signIn(on: 1, .refusedResume(received: nil))
            try await harness.awaitSettlements()
            #expect(harness.unconfirmed.isEmpty)
            try await proof.deliver(for: message, on: 1, of: harness)

            try await eventually { try await harness.stored("Hello")?.deliveryState != nil }
            #expect(try await harness.stored("Hello")?.errorText != nil)
            await harness.close()
        }
    }

    /// The echo carries no stanza-id the room stamped.
    @Test(arguments: [SendRoute.room, .encryptedRoom], [true, false])
    func `The room's own echo counts as proof`(route: SendRoute, withStreamManagement: Bool) async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory), encrypts: route.isEncrypted)
            try await harness.signIn(withStreamManagement ? .fresh() : .withoutStreamManagement)
            try await harness.joinRoom()
            try await harness.send("Hello", by: route)
            #expect(try await harness.shownState(of: "Hello") == (withStreamManagement ? .sending : nil))
            let sent = try await harness.sentMessage()
            #expect(sent.contains("to=\"\(sendRoom)\""))

            await harness.transports[0].simulateReceive(sent.replacing("to=\"\(sendRoom)\"", with: "from=\"\(sendRoom)/alice\""))

            try await eventually { try await harness.stored("Hello")?.deliveryState == .sent }
            #expect(try await harness.shownState(of: "Hello") == .sent)
            await harness.close()
        }
    }

    // MARK: - Catch-Up

    /// The session of the older of two messages, sent a minute apart, ends without an acknowledgement. The server has it,
    /// possibly under a time up to a minute earlier, since its clock may be behind.
    @Test(arguments: [SendRoute.direct, .room], [true, false])
    func `The next catch-up reaches back to a message that may be lost`(route: SendRoute, isRequested: Bool) async throws {
        try await withTemporaryDirectory { directory in
            let transcripts = FileTranscriptStore(baseDirectory: directory)
            let harness = try await SendSessionHarness(transcripts: transcripts, sessions: 2)
            try await harness.signIn()
            try await harness.joinRoom()
            try await harness.send("Older", by: route)
            let older = try #require(await harness.stored("Older"))
            let newer = ChatMessage(
                id: UUID(), conversationID: older.conversationID, stanzaID: "newer", fromJID: older.fromJID, body: "Newer",
                timestamp: older.timestamp.addingTimeInterval(60), isOutgoing: true, isDelivered: true, isEdited: false, type: older.type
            )
            try await transcripts.appendMessage(newer)
            try await harness.store.updateConversation(older.conversationID) { $0.recordLastMessage(newer, winsTies: true) }

            if isRequested {
                try await harness.disconnect(acknowledging: false)
                try await harness.signIn(on: 1)
            } else {
                try await harness.drop()
                try await harness.signIn(on: 1, .refusedResume(received: nil))
            }
            let starts = try await harness.catchUp(on: 1, returning: [ArchivedSend(older)])

            let start = try #require(route.isInRoom ? starts.room : starts.chats)
            #expect(start <= older.timestamp.addingTimeInterval(-60))
            let messages = try await transcripts.fetchMessages(for: older.conversationID, before: nil, limit: 50)
            #expect(messages.map(\.body) == ["Newer", "Older"])
            #expect(try await harness.shownState(of: "Older") == .sent)
            await harness.close()
        }
    }
}
