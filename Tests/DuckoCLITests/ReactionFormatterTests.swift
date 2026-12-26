import DuckoCore
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCLI

/// The reactions a message has as history prints them.
struct ReactionFormatterTests {
    private static let sentAt = Date(timeIntervalSince1970: 1_772_272_800)

    /// bob, who has two emoji, the user, who shares one of them, and carol, who removed hers.
    private static let reactions = [
        MessageReaction(reactor: Reactor(isOwn: false, address: "bob@example.com"), emojis: ["👍", "❤"], timestamp: sentAt),
        MessageReaction(reactor: Reactor(isOwn: true, address: "alice@example.com"), emojis: ["👍"], timestamp: sentAt),
        MessageReaction(reactor: Reactor(isOwn: false, address: "carol", identity: RoomSenderIdentity(occupantID: "c")), emojis: [], timestamp: sentAt)
    ]

    private static func message(reactions: [MessageReaction]) -> ChatMessage {
        ChatMessage(
            id: UUID(), conversationID: UUID(), fromJID: "bob@example.com", body: "Lunch?", timestamp: sentAt, isOutgoing: false, isDelivered: false,
            isEdited: true, type: "chat", reactions: reactions
        )
    }

    @Test func `plain and ansi list each emoji with the addresses of its people after the text`() {
        let message = Self.message(reactions: Self.reactions)
        let shown = "[reactions: 👍 bob@example.com, alice@example.com; ❤\u{FE0F} bob@example.com]"

        #expect(PlainFormatter().formatMessage(message).hasSuffix("<- bob@example.com: Lunch? [edited] \(shown)"))
        #expect(ANSIFormatter().formatMessage(message).hasSuffix(" \u{001B}[2m\(shown)\u{001B}[0m"))
    }

    @Test func `json lists who has which emoji`() throws {
        let output = JSONFormatter().formatMessage(Self.message(reactions: Self.reactions))

        expectSnakeCaseKeys(output)
        let json = try #require(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any])
        #expect(json["body"] as? String == "Lunch?")
        #expect(json["reactions"] as? [[String: String]] == [
            ["from": "bob@example.com", "emojis": "👍 ❤"], ["from": "alice@example.com", "emojis": "👍"]
        ])
    }

    @Test(arguments: [
        (["\u{2764}", "yes", "\u{2764}\u{FE0F}", "👍👍", "👍"], "\u{2764} 👍"), (["nice one"], "")
    ])
    func `a live reaction shows what counts as an emoji, as history does`(emojis: [String], shown: String) throws {
        var message = XMPPMessage(type: .chat, to: JID.parse("alice@example.com"), id: "x1")
        message.from = JID.parse("bob@example.com/desktop")
        let event = XMPPEvent.messageReacted(targetID: "m1", emojis: emojis, message: message, roomAuthor: nil)

        let json = try #require(JSONFormatter().formatEvent(event, isFromUntrustedDevice: false, accountID: UUID()))
        #expect(try JSONDecoder().decode([String: String].self, from: Data(json.utf8))["emojis"] == shown)
        for formatter in [PlainFormatter(), ANSIFormatter()] as [any CLIFormatter] {
            let line = try #require(formatter.formatEvent(event, isFromUntrustedDevice: false, accountID: UUID()))
            #expect(line.contains(shown.isEmpty ? "reactions removed by bob@example.com" : "reaction by bob@example.com (id: m1): \(shown)"))
            #expect(!line.contains("nice") && !line.contains("yes"))
        }
    }

    @Test(arguments: OutputFormat.allCases)
    func `a message whose reactions were all removed shows none`(format: OutputFormat) {
        let removed = Self.message(reactions: Self.reactions.suffix(1))

        #expect(!format.makeFormatter().formatMessage(removed, accountJID: nil, liveSendState: nil).contains("reactions"))
    }
}
