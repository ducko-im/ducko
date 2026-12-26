import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore

/// Reactions as both transcript stores keep them: the test store stands in for the file store, so the two apply them alike.
/// The file store is read back by a new instance.
struct FileTranscriptStoreReactionTests {
    private static let lena = Reactor(isOwn: false, address: "Lena", identity: RoomSenderIdentity(occupantID: "occ-lena"))
    private static let jonas = Reactor(isOwn: false, address: "Jonas", identity: RoomSenderIdentity(realJID: "jonas@example.com"))
    private static let user = Reactor(isOwn: true, address: "me@example.com")
    private static let sentAt = Date(timeIntervalSince1970: 1_772_272_800)

    private static func reaction(_ reactor: Reactor, _ emojis: [String], after seconds: TimeInterval, stanzaID: String? = nil) -> MessageReaction {
        MessageReaction(reactor: reactor, emojis: emojis, timestamp: sentAt.addingTimeInterval(seconds), stanzaID: stanzaID)
    }

    private static func react(_ reactor: Reactor, _ emojis: [String], after seconds: TimeInterval) -> TranscriptAmendment {
        TranscriptAmendment(action: .react, reaction: reaction(reactor, emojis, after: seconds))
    }

    /// Stores a message and `amendments` to it, and returns it as read back.
    private static func stored(applying amendments: [TranscriptAmendment], isMock: Bool) async throws -> ChatMessage {
        try await withTemporaryDirectory { directory in
            let store: any TranscriptStore = isMock ? MockTranscriptStore() : FileTranscriptStore(baseDirectory: directory)
            let message = ChatMessage(
                id: UUID(), conversationID: UUID(), stanzaID: "s1", fromJID: "alice@example.com", body: "Lunch?", timestamp: sentAt,
                isOutgoing: false, isDelivered: true, isEdited: false, type: "chat"
            )
            try await store.appendMessage(message)
            for var amendment in amendments {
                amendment.targetMessageID = message.id
                try await store.appendAmendment(amendment, conversationID: message.conversationID)
            }
            let reader: any TranscriptStore = isMock ? store : FileTranscriptStore(baseDirectory: directory)
            return try #require(try await reader.fetchMessages(for: message.conversationID, before: nil, limit: 50).first)
        }
    }

    @Test(arguments: [false, true])
    func `Reactions read back with who sent them, when and in which stanza`(isMock: Bool) async throws {
        let reactions = [
            Self.reaction(Self.lena, ["👍", "❤️"], after: 1, stanzaID: "r1"), Self.reaction(Self.jonas, ["😂"], after: 2),
            Self.reaction(Self.user, ["👍"], after: 3, stanzaID: "r3")
        ]
        let message = try await Self.stored(applying: reactions.map { TranscriptAmendment(action: .react, reaction: $0) }, isMock: isMock)
        #expect(message.reactions == reactions)
        #expect(message.reactionOrder.keys.count == 3)
        #expect(message.body == "Lunch?")
    }

    @Test(arguments: [false, true])
    func `A new set replaces the person's old one and nobody else's`(isMock: Bool) async throws {
        let message = try await Self.stored(
            applying: [Self.react(Self.lena, ["👍"], after: 1), Self.react(Self.jonas, ["👍"], after: 2), Self.react(Self.lena, ["😂"], after: 3)],
            isMock: isMock
        )
        #expect(message.shownReactions.map(\.emoji) == ["👍", "😂"])
        #expect(message.shownReactions.map(\.people) == [[Self.jonas], [Self.lena]])
    }

    @Test(arguments: [false, true])
    func `A removal stays stored, so an older reaction written later does not come back`(isMock: Bool) async throws {
        let message = try await Self.stored(
            applying: [Self.react(Self.lena, ["👍"], after: 1), Self.react(Self.lena, [], after: 20), Self.react(Self.lena, ["😂"], after: 10)],
            isMock: isMock
        )
        #expect(message.reactions == [Self.reaction(Self.lena, [], after: 20)])
        #expect(message.shownReactions.isEmpty)
    }

    @Test(arguments: [false, true])
    func `A retraction clears the reactions, and none is added after it`(isMock: Bool) async throws {
        let message = try await Self.stored(
            applying: [
                Self.react(Self.lena, ["👍"], after: 1), TranscriptAmendment(action: .retract, timestamp: Self.sentAt.addingTimeInterval(2)),
                Self.react(Self.jonas, ["😂"], after: 3)
            ],
            isMock: isMock
        )
        #expect(message.isRetracted)
        #expect(message.reactions.isEmpty)
        #expect(message.reactionOrder.keys.isEmpty)
    }

    @Test(arguments: [false, true])
    func `Emoji keep the order they first arrived in, and one everyone removed comes back last`(isMock: Bool) async throws {
        let arrivals = [
            Self.react(Self.lena, ["👍"], after: 1), Self.react(Self.jonas, ["❤️"], after: 2), Self.react(Self.lena, ["👍", "😂"], after: 3)
        ]
        let returns = [Self.react(Self.lena, ["😂"], after: 4), Self.react(Self.jonas, ["👍", "❤️"], after: 5)]

        let arrived = try await Self.stored(applying: arrivals, isMock: isMock)
        let returned = try await Self.stored(applying: arrivals + returns, isMock: isMock)

        #expect(arrived.shownReactions.map(\.emoji) == ["👍", "❤️", "😂"])
        #expect(returned.shownReactions.map(\.emoji) == ["❤️", "😂", "👍"])
    }
}
