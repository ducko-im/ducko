import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private typealias Harness = ReactionSendHarness

/// Sending the user's reactions in a chat that is not encrypted.
@MainActor
struct ChatServiceReactionSendTests {
    // MARK: - On the Wire

    @Test(arguments: ReactionSendHarness.Place.allCases)
    func `a reaction goes to its chat with the whole set, a store hint and nothing else`(place: ReactionSendHarness.Place) async throws {
        try await Harness.run { harness in
            #expect(try await harness.toggle("👍", in: place) == ChatService.ReactionToggle(isOn: true, encryption: .notNeeded))
            try await harness.toggle("😂", in: place)
            #expect(try await harness.toggle("👍", in: place).isOn == false)
            try await harness.toggle("😂", in: place)

            let sent = try await harness.sent()
            #expect(sent.map(\.reactions?.emojis) == [["👍"], ["👍", "😂"], ["😂"], []])
            for stanza in sent {
                #expect(stanza.to == place.address)
                #expect(stanza.messageType == (place == .room ? .groupchat : .chat))
                #expect(stanza.reactions?.targetID == "m1")
                #expect(stanza.element.child(named: "origin-id", namespace: XMPPNamespaces.stanzaID)?.attribute("id") == stanza.id)
                let names = stanza.element.children.compactMap { if case let .element(element) = $0 { element.name } else { nil } }
                #expect(names == ["origin-id"] + (place == .privateChat ? ["x"] : []) + ["reactions", "store"])
            }
            let stored = try #require(try await harness.ownReaction(in: place))
            #expect(stored.emojis.isEmpty)
            #expect(stored.stanzaID == sent.last?.id)
            #expect(stored.reactor == Reactor(isOwn: true, address: place == .room ? "me" : testJIDString))
        }
    }

    @Test func `a reaction leaves the chat's count, preview and place`() async throws {
        try await Harness.run { harness in
            let before = try await harness.store.fetchConversations(for: harness.accountID)

            try await harness.toggle("👍")

            let after = try await harness.store.fetchConversations(for: harness.accountID)
            #expect(after.map(\.lastMessagePreview) == before.map(\.lastMessagePreview))
            #expect(after.map(\.lastMessageDate) == before.map(\.lastMessageDate))
            #expect(after.map(\.unreadCount) == before.map(\.unreadCount))
        }
    }

    // MARK: - One After Another

    @Test func `clicks during a send go out one after another, each with the choices before it`() async throws {
        try await Harness.run { harness in
            await harness.holdSends()
            let first = try harness.click("👍")
            let second = try harness.click("😂")
            #expect(try await harness.heldSend().reactions?.emojis == ["👍"])
            await harness.transport.releaseBlockedSends()
            #expect(try await first.value.isOn)
            #expect(try await second.value.isOn)

            #expect(try await harness.sent().map(\.reactions?.emojis) == [["👍"], ["👍", "😂"]])
            try await harness.expectOwn(["👍", "😂"])
            #expect(harness.chatService.reactionToggles.isEmpty)
        }
    }

    @Test func `a failed send throws to its own click alone, and stores nothing`() async throws {
        try await Harness.run { harness in
            await harness.holdSends()
            let first = try harness.click("👍")
            let second = try harness.click("😂")
            _ = try await harness.heldSend()
            await harness.transport.failBlockedSends(with: ReactionSendHarness.SendFailure())

            await #expect(throws: (any Error).self) { try await first.value }
            #expect(try await second.value.isOn)
            try await harness.expectOwn(["😂"])
            #expect(harness.chatService.sentReactions[harness.accountID]?.count == 1)
        }
    }

    /// The client still takes messages while its closing is held.
    @Test func `a click that waits its turn until the session is closing is refused, and nothing is sent or stored`() async throws {
        try await Harness.run { harness in
            let chat = try #require(harness.conversations[.direct])
            let turn = AsyncSemaphore()
            let blocker = harness.chatService.enqueueOperation(in: chat.id, accountID: harness.accountID) { await turn.wait() }
            let click = try harness.click("👍")
            try await eventually { harness.chatService.chatQueues[.conversation(chat.id)]?.pending == 2 }
            let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
            await harness.transport.installDisconnectGate(entered: entered, release: release)
            let closing = Task { await harness.accountService.disconnect(accountID: harness.accountID) }
            try #require(try await boundedOutcome(timeout: arrivalTimeout) { await entered.wait() } != nil)

            await turn.signal()
            _ = try await blocker.value

            let error = await #expect(throws: ChatService.ChatServiceError.self) { try await click.value }
            #expect(error?.errorDescription == ChatService.ChatServiceError.notConnected(harness.accountID).errorDescription)
            await release.signal()
            await closing.value
            #expect(try await harness.sent().isEmpty)
            #expect(try await harness.ownReaction() == nil)
        }
    }

    // MARK: - Refusals

    @Test(arguments: ReactionSendHarness.Place.allCases)
    func `a refusal from where the reaction went brings the set before it back, and marks nothing as failed`(place: ReactionSendHarness.Place) async throws {
        try await Harness.run { harness in
            try await harness.toggle("👍", in: place)
            try await harness.toggle("😂", in: place)
            let sent = try await harness.sent()

            await harness.refuse(sent[1], in: place)

            let restored = try #require(try await harness.ownReaction(in: place))
            #expect(restored.emojis == ["👍"])
            #expect(restored.stanzaID == sent[0].id)

            await harness.refuse(sent[0], in: place)
            #expect(try await harness.ownReaction(in: place)?.emojis == [])
            let message = try #require(harness.messages[place])
            #expect(try await harness.transcripts.findMessage(id: message.id, conversationID: message.conversationID)?.errorText == nil)
        }
    }

    /// A contact's server names the address the reaction went to, which can be one of the contact's devices.
    @Test func `a refusal can come from a contact's full address`() async throws {
        try await Harness.run { harness in
            try await harness.toggle("👍")
            try await harness.refuse(harness.sent()[0], from: JID.parse("\(ReactionSendHarness.contact)/desktop"))
            try await harness.expectOwn([])
        }
    }

    private nonisolated static let thirdParties: [(ReactionSendHarness.Place, String)] = [
        (.direct, "eve@example.net/desktop"), (.direct, "example.org"),
        (.room, "room@conference.example.com/eve"), (.room, "other@conference.example.com"),
        (.privateChat, "room@conference.example.com/eve"), (.privateChat, "room@conference.example.com")
    ]

    @Test(arguments: thirdParties)
    func `an error from an address the reaction did not go to undoes nothing`(place: ReactionSendHarness.Place, sender: String) async throws {
        try await Harness.run { harness in
            try await harness.toggle("👍", in: place)

            try await harness.refuse(harness.sent()[0], in: place, from: JID.parse(sender))

            #expect(try await harness.ownReaction(in: place)?.emojis == ["👍"])
        }
    }

    @Test func `the refusal of an older set leaves the newest, whose own refusal then goes back past it`() async throws {
        try await Harness.run { harness in
            for emoji in ["👍", "😂", "🎉"] {
                try await harness.toggle(emoji)
            }
            let sent = try await harness.sent()

            await harness.refuse(sent[1])
            #expect(try await harness.ownReaction()?.emojis == ["👍", "😂", "🎉"])

            await harness.refuse(sent[2])
            try await harness.expectOwn(["👍"])
        }
    }

    @Test func `a set that a refusal brought back goes when it is refused itself`() async throws {
        try await Harness.run { harness in
            for emoji in ["👍", "😂", "🎉"] {
                try await harness.toggle(emoji)
            }
            let sent = try await harness.sent()

            await harness.refuse(sent[2])
            #expect(try await harness.ownReaction()?.emojis == ["👍", "😂"])
            await harness.refuse(sent[1])

            try await harness.expectOwn(["👍"])
        }
    }

    /// Whether it adds an emoji or removes one, the click did not take effect.
    @Test(arguments: ["😂", "👍"])
    func `a reaction refused before its send ends fails and is not stored, nor is a late copy of it`(emoji: String) async throws {
        try await Harness.run { harness in
            try await harness.toggle("👍")
            await harness.holdSends()
            let click = try harness.click(emoji)
            let held = try await harness.heldSend()
            await harness.refuse(held)
            await harness.transport.releaseBlockedSends()

            let error = await #expect(throws: ChatService.ChatServiceError.self) { try await click.value }
            #expect(error?.errorDescription == "The reaction was refused")
            var copy = held
            copy.from = JID.parse("\(testJIDString)/ducko")
            await harness.chatService.handleEvent(.messageCarbonSent(ForwardedMessage(message: copy, timestamp: nil)), accountID: harness.accountID)
            #expect(try await harness.sent().count == 2)
            try await harness.expectOwn(["👍"])
        }
    }

    @Test func `a reaction to a message retracted during its send fails and is not stored`() async throws {
        try await Harness.run { harness in
            await harness.holdSends()
            let click = try harness.click("👍")
            _ = try await harness.heldSend()
            let message = try #require(harness.messages[.direct])
            try await harness.transcripts.appendAmendment(TranscriptAmendment(action: .retract, targetMessageID: message.id), conversationID: message.conversationID)
            await harness.transport.releaseBlockedSends()

            let error = await #expect(throws: ChatService.ChatServiceError.self) { try await click.value }
            #expect(error?.errorDescription == "The message has been retracted")
            #expect(harness.chatService.sentReactions[harness.accountID]?.isEmpty == true)
            #expect(try await harness.ownReaction() == nil)
        }
    }

    @Test func `a refusal during another send that then fails goes back to the set before`() async throws {
        try await Harness.run { harness in
            try await harness.toggle("👍")
            try await harness.toggle("😂")
            await harness.holdSends()
            let click = try harness.click("🎉")
            _ = try await harness.heldSend()

            try await harness.refuse(harness.sent()[1])
            await harness.transport.failBlockedSends(with: ReactionSendHarness.SendFailure())

            await #expect(throws: (any Error).self) { try await click.value }
            try await harness.expectOwn(["👍"])
        }
    }

    /// The first and the last set are equal and share their second, so only their stanza ids tell them apart.
    @Test(arguments: [(0, ["👍"]), (2, [])] as [(Int, [String])])
    func `of on, off and on again within a second, the refusal of one undoes that one`(refused: Int, expected: [String]) async throws {
        try await Harness.run { harness in
            for _ in 0 ..< 3 {
                try await harness.toggle("👍")
            }

            try await harness.refuse(harness.sent()[refused])

            try await harness.expectOwn(expected)
        }
    }

    @Test(arguments: [false, true])
    func `25 sets refused in a row, oldest or newest first, leave what was there before`(isNewestFirst: Bool) async throws {
        try await Harness.run { harness in
            try await harness.toggle("🎉")
            for _ in 0 ..< 25 {
                try await harness.toggle("👍")
            }
            let refused = try await harness.sent().dropFirst()

            for stanza in isNewestFirst ? refused.reversed() : Array(refused) {
                await harness.refuse(stanza)
            }

            try await harness.expectOwn(["🎉"])
        }
    }

    // MARK: - Other Writers

    @Test func `a set that ducko stored during a send comes back when what was sent is refused`() async throws {
        try await Harness.run { harness in
            await harness.holdSends()
            let click = try harness.click("👍")
            let held = try await harness.heldSend()
            try await harness.storeElsewhere(["🎉"], stanzaID: "ducko-1")
            await harness.transport.releaseBlockedSends()
            #expect(try await click.value.isOn)
            #expect(try await harness.ownReaction()?.emojis == ["👍"])

            await harness.refuse(held)

            try await harness.expectOwn(["🎉"])
        }
    }

    @Test func `a set that ducko stored during a send outlives the send's failure`() async throws {
        try await Harness.run { harness in
            await harness.holdSends()
            let click = try harness.click("👍")
            _ = try await harness.heldSend()
            try await harness.storeElsewhere(["🎉"], stanzaID: "ducko-1")
            await harness.transport.failBlockedSends(with: ReactionSendHarness.SendFailure())

            await #expect(throws: (any Error).self) { try await click.value }
            try await harness.expectOwn(["🎉"])
        }
    }

    @Test func `a set that ducko stored after a send outlives the refusal of what was sent`() async throws {
        try await Harness.run { harness in
            try await harness.toggle("👍")
            try await harness.storeElsewhere(["🎉"], stanzaID: "ducko-1")

            try await harness.refuse(harness.sent()[0])

            try await harness.expectOwn(["🎉"])
        }
    }

    /// The server sends `ducko`, a client of its own, a copy of what the app sends.
    @Test func `a copy of the reaction itself that ducko stored during the send is not what a refusal brings back`() async throws {
        try await Harness.run { harness in
            try await harness.toggle("🎉")
            await harness.holdSends()
            let click = try harness.click("👍")
            let held = try await harness.heldSend()
            try await harness.storeElsewhere(["🎉", "👍"], stanzaID: #require(held.id))
            await harness.transport.releaseBlockedSends()
            _ = try await click.value

            await harness.refuse(held)

            try await harness.expectOwn(["🎉"])
        }
    }

    // MARK: - Clocks and Copies

    @Test func `a settled message has the reaction that had arrived from another device before, and a plain read does not`() async throws {
        try await Harness.run { harness in
            let (chatService, accountID) = (harness.chatService, harness.accountID)
            let (message, conversation) = try (#require(harness.messages[.direct]), #require(harness.conversations[.direct]))
            let turn = AsyncSemaphore()
            _ = chatService.enqueueOperation(on: .arrivals(ArrivalPeer(accountID: accountID, jid: conversation.jid)), accountID: accountID) {
                await turn.wait()
                try await harness.storeElsewhere(["👍"], stanzaID: "elsewhere")
            }
            let settled = Task { try await chatService.settledMessage(withID: message.id, in: conversation, accountID: accountID) }
            await leaveTimeForUnwantedWork()
            #expect(await chatService.fetchMessages(withIDs: [message.id], in: conversation.id)[message.id]?.hasOwnReaction("👍") == false)

            await turn.signal()

            #expect(try await settled.value?.hasOwnReaction("👍") == true)
        }
    }

    @Test func `with a set stored at a later time, a change and its refusal still take effect`() async throws {
        try await Harness.run { harness in
            let later = Date(timeIntervalSinceNow: 3600)
            try await harness.storeElsewhere(["🎉"], stanzaID: "ducko-1", at: later)

            try await harness.toggle("👍")
            #expect(try await harness.ownReaction()?.emojis == ["🎉", "👍"])
            #expect(try await harness.ownReaction()?.timestamp.wholeSeconds == later.wholeSeconds)

            try await harness.refuse(harness.sent()[0])
            #expect(try await harness.ownReaction()?.emojis == ["🎉"])
            #expect(try await harness.ownReaction()?.timestamp.wholeSeconds == later.wholeSeconds + 1)
        }
    }

    @Test(arguments: [(-3600, ["👍"]), (3600, ["🎉"])] as [(TimeInterval, [String])])
    func `an archived reaction of the user's from another device counts only when it is newer`(offset: TimeInterval, expected: [String]) async throws {
        try await Harness.run { harness in
            try await harness.toggle("👍")
            let date = Date(timeIntervalSinceNow: offset)

            try await harness.readArchive([reactionMessage(["🎉"], to: "m1", from: "\(testJIDString)/phone", id: "phone-1")], sentAt: date)

            let own = try #require(try await harness.ownReaction())
            #expect(own.emojis == expected)
            #expect((own.timestamp.wholeSeconds == date.wholeSeconds) == (offset > 0))
        }
    }

    /// A room can give the copy it returns a message id of its own, and leaves the origin-id.
    @Test func `the room's copy of a reaction sent from here is told by its origin-id`() async throws {
        try await Harness.run { harness in
            try await harness.toggle("👍", in: .room)
            try await harness.toggle("😂", in: .room)
            var echo = try await harness.sent()[0]
            echo.id = "rewritten"
            echo.from = JID.parse("\(ReactionSendHarness.room)/me")
            let author = RoomAuthorIdentity(roomSupportsOccupantIDs: true, occupantID: "occupant-me")

            await harness.chatService.handleEvent(reactionEvent(echo, from: author), accountID: harness.accountID)

            #expect(try await harness.ownReaction(in: .room)?.emojis == ["👍", "😂"])
        }
    }

    @Test func `forgetting the account drops the record of what was sent, also of what is on its way`() async throws {
        try await Harness.run { harness in
            try await harness.toggle("👍")
            await harness.holdSends()
            let click = try harness.click("😂")
            _ = try await harness.heldSend()

            harness.chatService.forgetAccount(harness.accountID)
            await harness.transport.releaseBlockedSends()

            let error = await #expect(throws: ChatService.ChatServiceError.self) { try await click.value }
            #expect(error?.errorDescription == "The message is not in this chat")
            #expect(harness.chatService.sentReactions[harness.accountID]?.isEmpty != false)
            #expect(try await harness.ownReaction()?.emojis == ["👍"])
        }
    }
}
