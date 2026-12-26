import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private typealias Harness = ReactionSendHarness
private typealias ChatServiceError = ChatService.ChatServiceError

/// What the user can react to, and with which emoji.
@MainActor
struct ChatServiceReactionLimitTests {
    private func advertise(
        allowed: [String]? = nil, maximum: String? = nil, features: Set<String> = [XMPPNamespaces.occupantID], in harness: ReactionSendHarness
    ) {
        var source = FixedFeatureSource.archiving(roomFeatures: features)
        source.roomForms = [
            [DataFormField(variable: "FORM_TYPE", values: [XMPPNamespaces.reactionRestrictions])]
                + (allowed.map { [DataFormField(variable: "allowlist", values: $0)] } ?? [])
                + (maximum.map { [DataFormField(variable: "max_reactions_per_user", values: [$0])] } ?? [])
        ]
        harness.chatService.featureSource = source
    }

    private func isRefused(as expected: String, _ operation: () async throws -> Void, sourceLocation: SourceLocation = #_sourceLocation) async {
        let error = await #expect(throws: ChatServiceError.self, sourceLocation: sourceLocation) { try await operation() }
        #expect(error?.errorDescription == expected, sourceLocation: sourceLocation)
    }

    // MARK: - Messages

    struct Unreactable: Sendable, CustomTestStringConvertible {
        let testDescription: String
        var place = ReactionSendHarness.Place.direct
        let change: @Sendable (inout ChatMessage) -> Void
    }

    private nonisolated static let unreactable = [
        Unreactable(testDescription: "retracted") { $0.isRetracted = true },
        Unreactable(testDescription: "undecryptable") { $0.isUndecryptable = true },
        Unreactable(testDescription: "failed") { $0.errorText = "No" },
        Unreactable(testDescription: "without an id") { $0.stanzaID = nil },
        Unreactable(testDescription: "without the room's id", place: .room) { $0.serverID = nil }
    ]

    @Test(arguments: unreactable)
    func `a message that takes no reaction has none sent`(unreactable: Unreactable) async throws {
        try await Harness.run { harness in
            let chat = try #require(harness.conversations[unreactable.place])
            var message = ReactionSendHarness.message(in: chat, reference: "m2")
            #expect(harness.chatService.canReact(to: message, in: chat, accountID: harness.accountID))
            unreactable.change(&message)
            #expect(!harness.chatService.canReact(to: message, in: chat, accountID: harness.accountID))

            try await harness.transcripts.appendMessage(message)
            // Neither is kept in the message's own record.
            if message.isRetracted || message.errorText != nil {
                let amendment = TranscriptAmendment(action: message.isRetracted ? .retract : .error, targetMessageID: message.id, errorText: message.errorText)
                try await harness.transcripts.appendAmendment(amendment, conversationID: chat.id)
            }
            await #expect(throws: ChatServiceError.self) {
                try await harness.chatService.toggleReaction("👍", on: message, in: chat, acceptsUnencrypted: false, accountID: harness.accountID)
            }
            let sent = try await harness.sent()
            #expect(sent.isEmpty)
        }
    }

    @Test(arguments: [ReactionSendHarness.Place.room, .privateChat])
    func `a room takes reactions only where it tells its occupants apart and takes any at all`(place: ReactionSendHarness.Place) async throws {
        try await Harness.run { harness in
            let (message, chat) = try (#require(harness.messages[place]), #require(harness.conversations[place]))
            @MainActor func canReact() -> Bool {
                harness.chatService.canReact(to: message, in: chat, accountID: harness.accountID)
            }

            advertise(in: harness)
            #expect(canReact())
            advertise(features: [XMPPNamespaces.mucNonAnonymous], in: harness)
            #expect(canReact())
            advertise(maximum: "0", in: harness)
            #expect(!canReact())
            await isRefused(as: "This message does not take reactions") { try await harness.toggle("👍", in: place) }
            advertise(features: [], in: harness)
            #expect(!canReact())
            await isRefused(as: "This message does not take reactions") { try await harness.toggle("👍", in: place) }
            let sent = try await harness.sent()
            #expect(sent.isEmpty)
        }
    }

    // MARK: - Emoji

    @Test(arguments: ["yes", "👍👍", ""])
    func `what is not one emoji is refused`(text: String) async throws {
        try await Harness.run { harness in
            await isRefused(as: "A reaction is a single emoji") { try await harness.toggle(text) }
            let sent = try await harness.sent()
            #expect(sent.isEmpty)
        }
    }

    @Test func `a room's list rules out other emoji and names the spelling to send`() async throws {
        try await Harness.run { harness in
            advertise(allowed: ["\u{2764}", "👍"], in: harness)
            let chat = try #require(harness.conversations[.room])
            #expect(harness.chatService.reactionLimits(in: chat, accountID: harness.accountID).allowed == ["\u{2764}", "👍"])

            await isRefused(as: "The room does not take 😂 as a reaction") { try await harness.toggle("😂", in: .room) }
            try await harness.toggle("\u{2764}\u{FE0F}", in: .room)

            #expect(try await harness.sent().map(\.reactions?.emojis) == [["\u{2764}"]])
        }
    }

    @Test func `an emoji stored in another spelling than the room lists now goes out in the room's`() async throws {
        try await Harness.run { harness in
            try await harness.toggle("\u{2764}\u{FE0F}", in: .room)
            advertise(allowed: ["\u{2764}", "👍"], in: harness)

            try await harness.toggle("👍", in: .room)

            #expect(try await harness.sent().last?.reactions?.emojis == ["\u{2764}", "👍"])
        }
    }

    @Test func `a stored emoji the room no longer takes is left out of the next set, and can be removed`() async throws {
        try await Harness.run { harness in
            try await harness.toggle("😂", in: .room)
            advertise(allowed: ["👍", "🎉"], in: harness)
            try await harness.toggle("👍", in: .room)
            advertise(allowed: ["🎉"], maximum: "0", in: harness)
            #expect(try await harness.toggle("👍", in: .room).isOn == false)

            #expect(try await harness.sent().map(\.reactions?.emojis) == [["😂"], ["👍"], []])
        }
    }

    @Test func `over the room's maximum, the oldest emoji go`() async throws {
        try await Harness.run { harness in
            try await harness.toggle("🎉", in: .room)
            advertise(maximum: "2", in: harness)
            for emoji in ["👍", "😂", "😮"] {
                try await harness.toggle(emoji, in: .room)
            }

            #expect(try await harness.sent().last?.reactions?.emojis == ["😂", "😮"])
        }
    }

    /// As the received set of another person counts, and with the oldest going here too.
    @Test(arguments: [nil, "60"])
    func `over what counts of one person, the oldest emoji go, also where a room allows more`(maximum: String?) async throws {
        let emojis = (0 ... ReactionEmoji.maximumPerPerson).map { "\(Unicode.Scalar(0x1F400 + UInt32($0))!)" }
        try await Harness.run { harness in
            if let maximum { advertise(maximum: maximum, in: harness) }
            let place = maximum == nil ? ReactionSendHarness.Place.direct : .room
            for emoji in emojis {
                try await harness.toggle(emoji, in: place)
            }

            #expect(try await harness.sent().last?.reactions?.emojis == Array(emojis.dropFirst()))
            #expect(try await harness.ownReaction(in: place)?.emojis == Array(emojis.dropFirst()))
        }
    }

    @Test(arguments: [false, true])
    func `of a set that names more, only the first ones are stored, live or from the archive`(isArchived: Bool) async throws {
        let emojis = (0 ... ReactionEmoji.maximumPerPerson).map { "\(Unicode.Scalar(0x1F400 + UInt32($0))!)" }
        let stanza = reactionMessage(emojis, to: "m1", from: "\(ReactionSendHarness.contact)/phone", id: "r1")
        try await Harness.run { harness in
            if isArchived {
                try await harness.readArchive([stanza], sentAt: Date())
            } else {
                await harness.chatService.handleEvent(reactionEvent(stanza), accountID: harness.accountID)
            }

            let message = try #require(harness.messages[.direct])
            let stored = try await harness.transcripts.findMessage(id: message.id, conversationID: message.conversationID)
            #expect(stored?.reactions.map(\.emojis) == [Array(emojis.dropLast())])
        }
    }

    /// It has the key of 👍, since a key leaves out every U+FE0F.
    @Test func `a room's spelling that is no emoji itself does not go out, for a new emoji or one from before`() async throws {
        let padded = "👍" + String(repeating: "\u{FE0F}", count: 30)
        try await Harness.run { harness in
            try await harness.toggle("👍", in: .room)
            advertise(allowed: [padded, "🎉"], in: harness)
            try await harness.toggle("🎉", in: .room)
            await isRefused(as: "The room does not take 👍 as a reaction") { try await harness.toggle("👍", in: .room) }
            advertise(allowed: [padded, "👍", "🎉"], in: harness)
            try await harness.toggle("👍", in: .room)

            #expect(try await harness.sent().map(\.reactions?.emojis) == [["👍"], ["🎉"], ["🎉", "👍"]])
        }
    }

    @Test(arguments: ["-1", "many", ""])
    func `a maximum that is no count limits nothing`(maximum: String) async throws {
        try await Harness.run { harness in
            advertise(allowed: [], maximum: maximum, in: harness)
            let chat = try #require(harness.conversations[.room])
            #expect(harness.chatService.reactionLimits(in: chat, accountID: harness.accountID) == ReactionLimits())
        }
    }

    // MARK: - Connection

    @Test(arguments: [ReactionSendHarness.Place.room, .privateChat])
    func `a reaction in a room the user is not in, or in its private chat, is refused`(place: ReactionSendHarness.Place) async throws {
        try await Harness.run(isJoined: false) { harness in
            await isRefused(as: "You are not in the room, so the message was not sent.") { try await harness.toggle("👍", in: place) }
            let sent = try await harness.sent()
            #expect(sent.isEmpty)
        }
    }

    @Test func `a reaction without a connection is refused`() async throws {
        try await Harness.run { harness in
            await harness.accountService.disconnect(accountID: harness.accountID)
            let expected = try #require(ChatServiceError.notConnected(harness.accountID).errorDescription)
            await isRefused(as: expected) { try await harness.toggle("👍") }
            #expect(try await harness.ownReaction() == nil)
        }
    }
}
