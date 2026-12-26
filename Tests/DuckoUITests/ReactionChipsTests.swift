import AppKit
import DuckoCore
import SwiftUI
import Testing
@testable import DuckoUI

private func reactions(_ count: Int, own: Set<Int> = []) -> [TranscriptRow.Reaction] {
    (0 ..< count).map { TranscriptRow.Reaction(id: "\($0)", emoji: "👍", people: ["Lena"], isOwn: own.contains($0)) }
}

struct ListedReactionsTests {
    private static func reaction(_ emoji: String, _ people: String...) -> TranscriptRow.Reaction {
        TranscriptRow.Reaction(id: emoji, emoji: emoji, people: people, isOwn: people.contains("You"))
    }

    @Test func `an emoji nobody has anymore keeps its place, and new ones come last`() {
        var listed = ListedReactions([Self.reaction("👍", "Lena"), Self.reaction("🎉", "You"), Self.reaction("😂", "Lena")])

        listed.update(with: [Self.reaction("👍", "You", "Lena"), Self.reaction("😂", "Lena"), Self.reaction("🦆", "Jonas")])
        #expect(listed.reactions == [Self.reaction("👍", "You", "Lena"), Self.reaction("🎉"), Self.reaction("😂", "Lena"), Self.reaction("🦆", "Jonas")])

        // Put back, it is the last to have arrived on the message.
        listed.update(with: [Self.reaction("👍", "You", "Lena"), Self.reaction("😂", "Lena"), Self.reaction("🦆", "Jonas"), Self.reaction("🎉", "You")])
        #expect(listed.reactions.map(\.emoji) == ["👍", "🎉", "😂", "🦆"])
        #expect(listed.reactions[1].isOwn)
    }
}

@MainActor
struct ReactionChipTests {
    private func width(people: Int, minWidth: CGFloat) -> CGFloat {
        let reaction = TranscriptRow.Reaction(id: "👍", emoji: "👍", people: Array(repeating: "Lena", count: people), isOwn: false)
        let chip = ReactionChip(reaction: reaction, toggle: {}, goesUnencrypted: false, hasRing: false, minWidth: minWidth)
        return NSHostingController(rootView: chip).sizeThatFits(in: CGSize(width: 10, height: 100)).width
    }

    @Test func `a chip is as wide as what it holds, and never narrower than asked for`() {
        #expect(width(people: 1, minWidth: 0) > 25)
        #expect(width(people: 1, minWidth: 0) < width(people: 2, minWidth: 0))
        #expect([0, 1, 2, 88].map { width(people: $0, minWidth: AllReactions.chipWidth) } == Array(repeating: AllReactions.chipWidth, count: 4))
    }
}

struct ReactionSelectionTests {
    struct Choice: Equatable, CustomTestStringConvertible {
        let shown: Int
        let hidden: Int

        var testDescription: String {
            "\(shown) +\(hidden)"
        }
    }

    @Test(arguments: [
        (1, [Choice(shown: 1, hidden: 0)]),
        (2, [Choice(shown: 2, hidden: 0), Choice(shown: 1, hidden: 1), Choice(shown: 0, hidden: 2)]),
        (7, [Choice(shown: 3, hidden: 4), Choice(shown: 2, hidden: 5), Choice(shown: 1, hidden: 6), Choice(shown: 0, hidden: 7)])
    ])
    func `up to the limit show, then as many as fit, and the rest are behind the count`(count: Int, choices: [Choice]) {
        let candidates = ReactionSelection.candidates(for: reactions(count), limit: 3, hidesLone: false)

        #expect(candidates.map { Choice(shown: $0.shown.count, hidden: $0.hidden.count) } == choices)
        // The first ones to arrive are the ones that show.
        #expect(candidates.allSatisfy { ($0.shown + $0.hidden).map(\.id) == reactions(count).map(\.id) })
    }

    @Test func `a lone reaction goes behind the count only where it may`() {
        let shown = { ReactionSelection.candidates(for: reactions(1), limit: 3, hidesLone: $0).map(\.shown.count) }

        #expect(shown(false) == [1])
        #expect(shown(true) == [1, 0])
    }

    @Test func `another's reaction can be joined only where the message takes its emoji, and the user's own always removed`() {
        var toggled: [String] = []
        let others = TranscriptRow.Reaction(id: "👍", emoji: "👍", people: ["Lena"], isOwn: false)
        let own = TranscriptRow.Reaction(id: "👍", emoji: "👍", people: ["You"], isOwn: true)
        let allowing = ReactionActions(canAdd: { $0 == "👍" }, goUnencrypted: false, toggle: { emoji, _ in toggled.append(emoji) }, refreshEncryption: {})
        let refusing = ReactionActions(canAdd: { _ in false }, goUnencrypted: false, toggle: { emoji, _ in toggled.append(emoji) }, refreshEncryption: {})

        #expect(refusing.toggle(others) == nil)
        allowing.toggle(others)?()
        refusing.toggle(own)?()
        #expect(toggled == ["👍", "👍"])
    }

    @Test(arguments: [false, true])
    func `a click counts as knowing that it goes out in the clear only where the reaction says so`(goUnencrypted: Bool) {
        var accepted: [Bool] = []
        let reaction = TranscriptRow.Reaction(id: "👍", emoji: "👍", people: ["Lena"], isOwn: false)
        let actions = ReactionActions(canAdd: { _ in true }, goUnencrypted: goUnencrypted, toggle: { accepted.append($1) }, refreshEncryption: {})

        actions.toggle(reaction)?()

        #expect(accepted == [goUnencrypted])
    }
}

@MainActor
struct ReactionEdgeLayoutTests {
    private final class Frames {
        var bubble = CGRect.zero
        var chips = CGRect.zero
    }

    /// Where a bubble and its chips of the given widths end up, in a layout that takes only the size it asks for.
    /// With `imageWidth`, the bubble is the frame of an image that is narrower.
    private func frames(
        isOutgoing: Bool, bubbleWidth: CGFloat, chipsWidth: CGFloat, place: ReactionChips.Place = .bubbleEdge, imageWidth: CGFloat? = nil
    ) -> Frames {
        let frames = Frames()
        let layout = ReactionEdgeLayout(place: place, isOutgoing: isOutgoing, startsAtImage: imageWidth != nil) {
            Color.clear.frame(width: imageWidth ?? bubbleWidth)
                .alignmentGuide(.imageLeading) { $0[.leading] }
                .frame(width: bubbleWidth, height: 40)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("layout")) }, action: { frames.bubble = $0 })
            Color.clear.frame(width: chipsWidth, height: ReactionChip.height)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("layout")) }, action: { frames.chips = $0 })
        }
        _ = showInWindow(layout.coordinateSpace(.named("layout")).fixedSize())
        return frames
    }

    @Test(arguments: [false, true])
    func `chips hang over the bubble's lower edge, a little in from its leading edge`(isOutgoing: Bool) {
        let frames = frames(isOutgoing: isOutgoing, bubbleWidth: 200, chipsWidth: 60)

        #expect(frames.bubble == CGRect(x: 0, y: 0, width: 200, height: 40))
        #expect(frames.chips == CGRect(x: 8, y: 34, width: 60, height: 22))
    }

    /// The bubble keeps its width and its side.
    @Test func `chips wider than the bubble run on toward the middle of the chat`() {
        let incoming = frames(isOutgoing: false, bubbleWidth: 60, chipsWidth: 200)
        #expect(incoming.bubble.minX == 0 && incoming.bubble.width == 60)
        #expect(incoming.chips.minX == 8)

        let outgoing = frames(isOutgoing: true, bubbleWidth: 60, chipsWidth: 200)
        #expect(outgoing.bubble.maxX == 216 && outgoing.bubble.width == 60)
        #expect(outgoing.chips.maxX == 208)
    }

    @Test func `chips on an image stay inside it`() {
        let frames = frames(isOutgoing: true, bubbleWidth: 200, chipsWidth: 60, place: .image)

        #expect(frames.chips == CGRect(x: 4, y: 14, width: 60, height: 22))
    }

    /// A tall photo is narrower than the frame it is centered in.
    @Test(arguments: [(60.0, 58.0), (180.0, 8.0)])
    func `chips start at a narrow image's own edge while they fit from there`(chipsWidth: CGFloat, chipsX: CGFloat) {
        let frames = frames(isOutgoing: false, bubbleWidth: 200, chipsWidth: chipsWidth, imageWidth: 100)

        #expect(frames.chips.minX == chipsX)
    }
}

@MainActor
struct ImageFooterLayoutTests {
    private final class Frames {
        var chips: CGRect?
        var time: CGRect?
    }

    /// How people reacted to an image: the number of them for each emoji.
    private nonisolated static let someReactions = [[1], [2], [1, 1], [2, 1], [1, 1, 1, 1], [12, 12]]

    /// Where the chips and the time, its margin included, end up on a square tile.
    private func frames(people: [Int], message: ChatMessage?, tileWidth: CGFloat = 118) -> Frames {
        let frames = Frames()
        let reactions = zip(["❤️", "👍", "😂", "🎉"], people).map { emoji, count in
            TranscriptRow.Reaction(id: emoji, emoji: emoji, people: Array(repeating: "Lena", count: count), isOwn: false)
        }
        let layout = ImageFooterLayout(hasTime: message != nil) {
            if !reactions.isEmpty {
                ReactionChips(reactions: reactions, actions: nil, place: .image) { _ in }
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("layout")) }, action: { frames.chips = $0 })
            }
            if let message {
                ImageTimeStrip(message: message, sendState: message.isOutgoing ? .sent : nil)
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("layout")) }, action: { frames.time = $0 })
            }
        }
        _ = showInWindow(
            Color.clear.frame(width: tileWidth, height: tileWidth).overlay(alignment: .bottom) { layout }.coordinateSpace(.named("layout")).fixedSize()
        )
        return frames
    }

    private func image(isOutgoing: Bool, isEncrypted: Bool) -> ChatMessage {
        ChatMessage(
            id: UUID(), conversationID: UUID(), fromJID: "lena@example.com", body: "", timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: isOutgoing, isDelivered: false, isEdited: false, type: "chat", isEncrypted: isEncrypted
        )
    }

    /// The tile beside it has its chips there too, with a time or without.
    @Test(arguments: someReactions, [(false, false), (false, true), (true, false), (true, true)])
    func `chips stay on the lowest line and leave the time beside them free`(people: [Int], sent: (isOutgoing: Bool, isEncrypted: Bool)) throws {
        let alone = try #require(frames(people: people, message: nil).chips)
        let message = image(isOutgoing: sent.isOutgoing, isEncrypted: sent.isEncrypted)
        let both = frames(people: people, message: message)
        let chips = try #require(both.chips)
        let time = try #require(both.time)

        #expect(alone.minX == 4 && alone.maxY == 114)
        #expect(chips.minX == 4)
        #expect(abs(chips.maxY - alone.maxY) < 1)
        // The time keeps a margin of 3 points at least around what it draws.
        #expect(chips.maxX <= time.minX + 2.5)
        // A shrunk time is less high than one line at full size with the smaller margin.
        let fullHeight = NSHostingController(rootView: ImageTimeStrip(message: message, sendState: message.isOutgoing ? .sent : nil))
            .sizeThatFits(in: CGSize(width: 1000, height: 1000)).height
        #expect(time.height > fullHeight - 2 * (ImageTimeStrip.margin - ImageTimeStrip.tightMargin) - 1)
        #expect(time.maxX <= 118.5 && time.maxY <= 118.5)
    }

    /// The narrowest chat window has tiles of about this width. An odd width puts the tile on a half point where a point is
    /// one pixel.
    @Test func `one emoji with a count shares the line with a plain time in the narrowest window too`() throws {
        let both = frames(people: [2], message: image(isOutgoing: false, isEncrypted: false), tileWidth: 101)

        #expect(try abs(#require(both.chips).maxY - 97) < 1)
    }

    @Test func `one emoji with a count too wide for the line goes behind "+1" and stays level with the time`() throws {
        let message = image(isOutgoing: true, isEncrypted: true)
        let counted = try #require(frames(people: [1000], message: nil).chips)
        let both = frames(people: [1000], message: message)
        let chips = try #require(both.chips)

        #expect(chips.maxY == 114)
        #expect(chips.width < counted.width)
        #expect(try chips.maxX <= #require(both.time).minX + 2.5)
    }

    @Test func `chips stand above the time on a tile too narrow for both`() throws {
        let both = frames(people: [2], message: image(isOutgoing: true, isEncrypted: true), tileWidth: 60)

        #expect(try #require(both.chips).maxY <= #require(both.time).minY + 0.5)
    }

    @Test func `a time without chips keeps its corner`() {
        let message = image(isOutgoing: false, isEncrypted: false)
        let time = frames(people: [], message: message).time

        #expect(time?.maxX == 118)
        #expect(time?.maxY == 118)
    }
}
