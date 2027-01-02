import Foundation
import Testing
@testable import DuckoCore

struct ChatMessageReactionsTests {
    private static let lena = Reactor(isOwn: false, address: "Lena", identity: RoomSenderIdentity(occupantID: "occ-lena"))
    private static let jonas = Reactor(isOwn: false, address: "Jonas", identity: RoomSenderIdentity(occupantID: "occ-jonas"))
    private static let user = Reactor(isOwn: true, address: "me@example.com")
    private static let start = Date(timeIntervalSince1970: 1_772_272_800)

    private static func message(reactions: [MessageReaction] = []) -> ChatMessage {
        ChatMessage(
            id: UUID(), conversationID: UUID(), serverID: "srv", fromJID: "Mara", body: "Lunch?", timestamp: start, isOutgoing: false,
            isDelivered: true, isEdited: false, type: "groupchat", reactions: reactions
        )
    }

    private static func react(_ reactor: Reactor, _ emojis: [String], after seconds: TimeInterval = 0) -> TranscriptAmendment {
        let reaction = MessageReaction(reactor: reactor, emojis: emojis, timestamp: start.addingTimeInterval(seconds))
        return TranscriptAmendment(action: .react, reaction: reaction)
    }

    @Test
    func `Shown reactions list each emoji once, with everyone who has it`() {
        let message = Self.message(reactions: [
            MessageReaction(reactor: Self.lena, emojis: ["👍", "😂"], timestamp: Self.start),
            MessageReaction(reactor: Self.jonas, emojis: [], timestamp: Self.start),
            MessageReaction(reactor: Self.user, emojis: ["👍"], timestamp: Self.start)
        ])

        let shown = message.shownReactions

        #expect(shown.map(\.emoji) == ["👍", "😂"])
        #expect(shown.map(\.people) == [[Self.lena, Self.user], [Self.lena]])
        #expect(shown.map(\.isOwn) == [true, false])
    }

    @Test
    func `Two spellings of one emoji are one, also from one person`() {
        let message = Self.message(reactions: [
            MessageReaction(reactor: Self.lena, emojis: ["❤", "❤\u{FE0F}"], timestamp: Self.start),
            MessageReaction(reactor: Self.jonas, emojis: ["❤\u{FE0F}"], timestamp: Self.start)
        ])

        let shown = message.shownReactions

        #expect(shown.map(\.emoji) == ["❤\u{FE0F}"])
        #expect(shown.map(\.people) == [[Self.lena, Self.jonas]])
    }

    @Test
    func `The user has the emoji they reacted with, in any spelling, and not those of others`() {
        let message = Self.message(reactions: [
            MessageReaction(reactor: Self.lena, emojis: ["👍"], timestamp: Self.start),
            MessageReaction(reactor: Self.user, emojis: ["❤\u{FE0F}"], timestamp: Self.start)
        ])

        #expect(message.hasOwnReaction("❤"))
        #expect(!message.hasOwnReaction("👍"))
        #expect(!Self.message().hasOwnReaction("👍"))
    }

    /// Reading a transcript applies every change ever made. With work that grows with everyone's emoji at each of them, this
    /// takes minutes, else less than a second.
    @Test(.timeLimit(.minutes(1)))
    func `Many changes by many people are applied without going through everyone's emoji each time`() {
        let emojis = (0 ..< 50).map { "\(Unicode.Scalar(0x1F400 + $0)!)" }
        let people = (0 ..< 400).map { Reactor(isOwn: false, address: "p\($0)", identity: RoomSenderIdentity(occupantID: "occ-\($0)")) }
        var message = Self.message()
        var shown: [ChatMessage.ShownReaction] = []

        let elapsed = ContinuousClock().measure {
            for count in [50, 1, 50, 25, 50, 1, 50, 25, 50] {
                for person in people {
                    message.apply(MessageReaction(reactor: person, emojis: Array(emojis.prefix(count)), timestamp: Self.start))
                }
            }
            shown = message.shownReactions
        }

        #expect(elapsed < .seconds(15))
        #expect(shown.map(\.id) == emojis)
        #expect(shown.allSatisfy { $0.people == people })
    }

    @Test
    func `An emoji keeps its place until nobody has it anymore`() {
        var message = Self.message()
        let order = { message.shownReactions.map(\.emoji) }
        message.apply(Self.react(Self.lena, ["👍", "😂"]))
        message.apply(Self.react(Self.jonas, ["🎉", "👍"]))
        #expect(order() == ["👍", "😂", "🎉"])

        message.apply(Self.react(Self.lena, ["😂"]))
        #expect(order() == ["👍", "😂", "🎉"])
        message.apply(Self.react(Self.jonas, ["🎉"]))
        message.apply(Self.react(Self.lena, ["😂", "👍"]))
        #expect(order() == ["😂", "🎉", "👍"])
    }

    @Test
    func `A changed reaction makes the message unequal`() {
        let message = Self.message()
        var reacted = message
        reacted.apply(Self.react(Self.lena, ["👍"]))
        #expect(reacted != message)
    }

    /// A transcript keeps no fractions of a second, so the later entry wins within one second whatever its fraction.
    @Test(arguments: [(0.9, 0.1, "😂"), (1.0, 0.9, "👍"), (0.0, 1.0, "😂")])
    func `A person's entry gives way unless it is newer by the second`(stored: Double, applied: Double, expected: String) {
        var message = Self.message()
        message.apply(Self.react(Self.lena, ["👍"], after: stored))
        message.apply(Self.react(Self.lena, ["😂"], after: applied))
        #expect(message.reactions.map(\.emojis) == [[expected]])
        #expect(message.shownReactions.map(\.emoji) == [expected])
    }

    struct SamePersonCase: CustomTestStringConvertible {
        let testDescription: String
        let first: Reactor
        let second: Reactor
        let isSame: Bool

        init(_ testDescription: String, _ first: Reactor, _ second: Reactor, isSame: Bool) {
            self.testDescription = testDescription
            self.first = first
            self.second = second
            self.isSame = isSame
        }
    }

    private static func occupant(_ nickname: String, id: String? = nil, realJID: String? = nil, session: String? = nil) -> Reactor {
        Reactor(isOwn: false, address: nickname, identity: RoomSenderIdentity(occupantID: id, realJID: realJID, presenceSession: session))
    }

    private static let samePersonCases: [SamePersonCase] = [
        SamePersonCase("the user under two addresses", user, Reactor(isOwn: true, address: "Me", identity: RoomSenderIdentity(occupantID: "a")), isSame: true),
        SamePersonCase("the user and an occupant with the user's identity", Reactor(isOwn: true, address: "Me", identity: RoomSenderIdentity(occupantID: "a")), occupant("Me", id: "a"), isSame: false),
        SamePersonCase("the user and a contact", user, Reactor(isOwn: false, address: "me@example.com"), isSame: false),
        SamePersonCase("one occupant id under two nicknames", occupant("Lena", id: "a"), occupant("Lena2", id: "a"), isSame: true),
        SamePersonCase("two occupant ids under one nickname", occupant("Lena", id: "a"), occupant("Lena", id: "b"), isSame: false),
        SamePersonCase("two occupant ids with one real JID", occupant("Lena", id: "a", realJID: "l@example.com"), occupant("Lena", id: "b", realJID: "l@example.com"), isSame: false),
        SamePersonCase("an occupant id on one side alone", occupant("Lena", id: "a", realJID: "l@example.com"), occupant("Lena", realJID: "l@example.com"), isSame: false),
        SamePersonCase("one real JID under two nicknames", occupant("Lena", realJID: "l@example.com"), occupant("Lena2", realJID: "l@example.com"), isSame: true),
        SamePersonCase("two real JIDs under one nickname", occupant("Lena", realJID: "l@example.com"), occupant("Lena", realJID: "x@example.com"), isSame: false),
        SamePersonCase("a real JID on one side alone", occupant("Lena", realJID: "l@example.com"), occupant("Lena"), isSame: false),
        SamePersonCase("identities that name nobody", occupant("Lena", session: "s"), occupant("Lena", session: "s"), isSame: false),
        SamePersonCase("an identity on one side alone", occupant("Lena"), Reactor(isOwn: false, address: "Lena"), isSame: false),
        SamePersonCase("a 1:1 chat's contact", Reactor(isOwn: false, address: "lena@example.com"), Reactor(isOwn: false, address: "lena@example.com"), isSame: true)
    ]

    @Test(arguments: samePersonCases)
    func `Reactors are the same person only by identity`(testCase: SamePersonCase) {
        #expect(testCase.first.isSame(as: testCase.second) == testCase.isSame)
        #expect(testCase.second.isSame(as: testCase.first) == testCase.isSame)
    }
}
