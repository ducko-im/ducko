import Testing
@testable import DuckoCore

struct ReactionEmojiTests {
    /// Every character Unicode lists as an emoji, except the bases of keycaps and the halves of flags.
    private static let standaloneEmoji = scalars(in: 0 ... 0x1FFFF).filter {
        $0.properties.isEmoji && !$0.isASCII && !regionalIndicators.contains($0)
    }

    private static let regionalIndicators: ClosedRange<Unicode.Scalar> = "\u{1F1E6}" ... "\u{1F1FF}"
    private static let skinTones = scalars(in: 0x1F3FB ... 0x1F3FF)

    private static func scalars(in range: ClosedRange<UInt32>) -> [Unicode.Scalar] {
        range.compactMap(Unicode.Scalar.init)
    }

    @Test
    func `Every emoji character counts with and without its variation selector`() {
        #expect(Self.standaloneEmoji.count > 1300)
        let refused = Self.standaloneEmoji.filter { !ReactionEmoji.isEmoji("\($0)") || !ReactionEmoji.isEmoji("\($0)\u{FE0F}") }
        #expect(refused.isEmpty)
    }

    @Test
    func `Every skin tone counts on every emoji that takes one`() {
        let bases = Self.standaloneEmoji.filter(\.properties.isEmojiModifierBase)
        #expect(bases.count > 100)
        let refused = bases.flatMap { base in Self.skinTones.map { "\(base)\($0)" } }.filter { !ReactionEmoji.isEmoji($0) }
        #expect(refused.isEmpty)
    }

    /// Private use and the unassigned planes hold no emoji.
    @Test
    func `No other character counts, not even with a variation selector`() {
        let others = (Self.scalars(in: 0 ... 0xD7FF) + Self.scalars(in: 0x1F000 ... 0x1FFFF) + Self.scalars(in: 0xE0000 ... 0xE01EF))
            .filter { !$0.properties.isEmoji || $0.isASCII || Self.regionalIndicators.contains($0) }
        let accepted = others.filter { ReactionEmoji.isEmoji("\($0)") || ReactionEmoji.isEmoji("\($0)\u{FE0F}") }
        #expect(accepted.isEmpty)
    }

    @Test
    func `Every keycap and every pair of regional indicators counts`() {
        let keycaps = "0123456789#*".flatMap { ["\($0)\u{FE0F}\u{20E3}", "\($0)\u{20E3}"] }
        let indicators = Self.scalars(in: 0x1F1E6 ... 0x1F1FF)
        let flags = indicators.flatMap { first in indicators.map { "\(first)\($0)" } }
        let refused = (keycaps + flags).filter { !ReactionEmoji.isEmoji($0) }
        #expect(refused.isEmpty)
    }

    @Test(arguments: [
        "👨‍👩‍👧‍👦", "👩🏽‍❤️‍💋‍👨🏿", "🏳️‍🌈", "🏴‍☠️", "🕵🏻‍♂️", "👁️‍🗨️", "❤️‍🔥",
        "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}"
    ])
    func `A joined or tagged sequence counts as one emoji`(sequence: String) {
        #expect(ReactionEmoji.isEmoji(sequence))
    }

    @Test(arguments: [
        "", " ", "a", "ok", "1", "1\u{FE0F}", "#", "👍👍", "👍 ", " 👍", "a👍", "🇩", "🇩🇪🇫🇷", "🇩🇪🇫", "👍\u{301}", "👍\u{FE0E}", "❤\u{FE0E}",
        "e\u{20E3}", "\u{200D}", "\u{FE0F}", "\u{20E3}"
    ])
    func `Anything but exactly one emoji is refused`(string: String) {
        #expect(!ReactionEmoji.isEmoji(string))
    }

    @Test
    func `An emoji joined past sixteen scalars is refused`() {
        let sixteen = Array(repeating: "👩", count: 8).joined(separator: "\u{200D}") + "\u{FE0F}"
        #expect(sixteen.unicodeScalars.count == 16)
        #expect(ReactionEmoji.isEmoji(sixteen))
        let seventeen = Array(repeating: "👩", count: 9).joined(separator: "\u{200D}")
        #expect(seventeen.count == 1)
        #expect(!ReactionEmoji.isEmoji(seventeen))
    }

    @Test
    func `Of a set that names more emoji than one person may have, the first ones count`() {
        let emojis = Self.standaloneEmoji.map { "\($0)" }

        let counted = ReactionEmoji.receivedSet(["no emoji"] + emojis)

        #expect(counted == Array(emojis.prefix(ReactionEmoji.maximumPerPerson)))
    }

    @Test
    func `Spellings that differ only in the variation selector share a key`() {
        #expect(ReactionEmoji.key(of: "❤\u{FE0F}") == ReactionEmoji.key(of: "❤"))
        #expect(ReactionEmoji.key(of: "👁\u{FE0F}\u{200D}🗨\u{FE0F}") == ReactionEmoji.key(of: "👁\u{200D}🗨"))
        #expect(ReactionEmoji.key(of: "👍🏽") != ReactionEmoji.key(of: "👍"))
        #expect(ReactionEmoji.key(of: "❤\u{FE0F}\u{200D}🔥") != ReactionEmoji.key(of: "❤\u{FE0F}"))
    }

    @Test
    func `Only a character drawn as text by default gets a variation selector`() {
        let wrong = Self.standaloneEmoji.filter {
            ReactionEmoji.displayForm(of: "\($0)") != ($0.properties.isEmojiPresentation ? "\($0)" : "\($0)\u{FE0F}")
        }
        #expect(wrong.isEmpty)
        #expect(ReactionEmoji.displayForm(of: "❤") == "❤\u{FE0F}")
        #expect(ReactionEmoji.displayForm(of: "👍") == "👍")
        #expect(ReactionEmoji.displayForm(of: "❤\u{FE0F}") == "❤\u{FE0F}")
        #expect(ReactionEmoji.displayForm(of: "☝🏽") == "☝🏽")
    }

    @Test(arguments: [
        "1\u{FE0F}\u{20E3}", "⛹\u{FE0F}\u{200D}♀\u{FE0F}", "🕵🏻\u{200D}♂\u{FE0F}", "❤\u{FE0F}\u{200D}🔥", "👁\u{FE0F}\u{200D}🗨\u{FE0F}",
        "🏴\u{200D}☠\u{FE0F}", "👩🏽\u{200D}❤\u{FE0F}\u{200D}💋\u{200D}👨🏿", "👨\u{200D}👩\u{200D}👧", "🇩🇪"
    ])
    func `A sequence without its variation selectors gets them back`(sequence: String) {
        #expect(ReactionEmoji.displayForm(of: ReactionEmoji.key(of: sequence)) == sequence)
        #expect(ReactionEmoji.displayForm(of: sequence) == sequence)
    }
}
