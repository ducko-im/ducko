import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore

@MainActor
struct ReactionSuggestionsTests {
    private static let countsKey = "chatReactionUseCounts"
    private static let initial = ["👍", "❤️", "😂", "😮", "😢", "🎉"]

    private let fixture = PreferencesFixture()
    private let suggestions: ReactionSuggestions

    init() {
        self.suggestions = ReactionSuggestions(defaults: fixture.defaults)
    }

    private func use(_ emoji: String, times: Int = 1) {
        for _ in 0 ..< times {
            suggestions.countUse(of: emoji)
        }
    }

    // MARK: - Ranking

    @Test
    func `The six start in a fixed order`() {
        #expect(suggestions.suggestions() == Self.initial)
    }

    @Test
    func `One use of a new emoji leaves the six as they are`() {
        use("🔥")
        #expect(suggestions.suggestions() == Self.initial)
    }

    @Test
    func `Two uses put a new emoji fourth`() {
        use("🔥", times: 2)
        #expect(suggestions.suggestions() == ["👍", "❤️", "😂", "🔥", "😮", "😢"])
    }

    @Test
    func `A use moves an emoji up`() {
        use("😢")
        #expect(suggestions.suggestions() == ["👍", "❤️", "😢", "😂", "😮", "🎉"])
    }

    @Test
    func `Emoji used alike keep one order`() {
        let counts = Dictionary(uniqueKeysWithValues: ["🐶", "🐱", "🐭", "🐹", "🐰", "🦊", "🐻", "🐼"].map { ($0, 5.0) })
        fixture.defaults.set(counts, forKey: Self.countsKey)
        let orders = (0 ..< 20).map { _ in ReactionSuggestions(defaults: fixture.defaults).suggestions() }
        #expect(orders.allSatisfy { $0 == Array(counts.keys.sorted().prefix(6)) })
    }

    @Test
    func `Two spellings of one emoji count together`() {
        use("☀")
        use("☀\u{FE0F}")
        #expect(suggestions.suggestions()[3] == "☀\u{FE0F}")
    }

    @Test
    func `A displaced default comes back with one use`() {
        use("🔥", times: 2)
        #expect(!suggestions.suggestions().contains("🎉"))
        use("🎉")
        #expect(suggestions.suggestions().contains("🎉"))
    }

    @Test
    func `The emoji used most is among the six after sixty uses`() {
        let others = ["👍", "❤️", "😂", "😮", "😢", "🎉", "👀", "🙏", "👏", "💯", "🚀", "✅"]
        for round in 0 ..< 20 {
            use("🔥")
            use(others[round % others.count])
            use(others[(round * 5 + 3) % others.count])
        }
        #expect(suggestions.suggestions().first == "🔥")
    }

    @Test
    func `An old favourite leaves after sixty-one uses of others`() {
        use("🔥", times: 40)
        #expect(suggestions.suggestions().first == "🔥")
        let others = ["👀", "🙏", "👏", "💯", "🚀", "✅"]
        for index in 0 ..< 61 {
            use(others[index % others.count])
        }
        #expect(Set(suggestions.suggestions()) == Set(others))
    }

    @Test
    func `Against six in heavy use a new emoji needs more than two uses`() {
        for _ in 0 ..< 10 {
            Self.initial.forEach { use($0) }
        }
        use("🔥", times: 2)
        #expect(!suggestions.suggestions().contains("🔥"))
        use("🔥", times: 6)
        #expect(suggestions.suggestions().contains("🔥"))
    }

    // MARK: - Spelling

    @Test(arguments: ["❤\u{FE0F}", "1\u{FE0F}\u{20E3}", "⛹\u{FE0F}\u{200D}♀\u{FE0F}"])
    func `A suggestion is spelled to draw in color`(emoji: String) {
        use(ReactionEmoji.key(of: emoji), times: 5)
        #expect(suggestions.suggestions().first == emoji)
    }

    // MARK: - Room lists

    @Test
    func `A room's list offers its defaults first and then its own order`() {
        let allowed = ["🚀", "🎉", "👀", "😂", "🙏", "💯", "✅"]
        #expect(suggestions.suggestions(allowed: allowed) == ["😂", "🎉", "🚀", "👀", "🙏", "💯"])
    }

    @Test
    func `One use enters no emoji into a room's six and two do`() {
        let allowed = ["🚀", "🎉", "👀", "😂", "🙏", "💯", "✅"]
        let before = suggestions.suggestions(allowed: allowed)
        use("✅")
        #expect(suggestions.suggestions(allowed: allowed) == before)
        use("✅")
        #expect(suggestions.suggestions(allowed: allowed) == ["😂", "🎉", "🚀", "✅", "👀", "🙏"])
    }

    @Test
    func `A room's list keeps out what it does not name`() {
        use("🔥", times: 20)
        #expect(suggestions.suggestions(allowed: ["👀", "👍"]) == ["👍", "👀"])
    }

    @Test
    func `A room's list counts each emoji once and nothing else`() {
        let allowed = ["ok", "", "👀", "👍👍", "👀", "❤", "❤\u{FE0F}", "1"]
        #expect(suggestions.suggestions(allowed: allowed) == ["❤\u{FE0F}", "👀"])
        #expect(suggestions.suggestions(allowed: ["ok"]).isEmpty)
    }

    @Test
    func `A room's list counts to its end, however long it is`() {
        let flags = "ABCDEFGHIJ".unicodeScalars.flatMap { first in "ABCDEFGH".unicodeScalars.map { Self.flag(first, $0) } }
        #expect(flags.count == 80)
        use("🚀", times: 3)
        #expect(suggestions.suggestions(allowed: flags + ["🚀", "👍"]).prefix(2) == ["👍", "🚀"])
    }

    private static func flag(_ letters: Unicode.Scalar...) -> String {
        String(String.UnicodeScalarView(letters.compactMap { Unicode.Scalar(0x1F1E6 + $0.value - 0x41) }))
    }

    // MARK: - Storage

    @Test
    func `Counts survive a new instance`() {
        use("🔥", times: 2)
        use("❤️")
        let reloaded = ReactionSuggestions(defaults: fixture.defaults)
        #expect(reloaded.counts == suggestions.counts)
        #expect(reloaded.suggestions() == ["❤️", "👍", "😂", "🔥", "😮", "😢"])
    }

    @Test
    func `A count goes once it has faded away`() {
        use("🔥")
        use("👍", times: 98)
        #expect(suggestions.counts.keys.contains("🔥"))
        use("👍")
        #expect(suggestions.counts.keys.sorted() == ["👍"])
    }

    @Test
    func `The count of an emoji used every time stays readable`() throws {
        use("🔥", times: 3000)
        let count = try #require(ReactionSuggestions(defaults: fixture.defaults).counts["🔥"])
        #expect(count > 33.3)
    }

    @Test
    func `Malformed counts are left out and the others still rank`() {
        fixture.defaults.set(
            [
                "🔥": 2, "ok": 9, "": 9, "☀\u{FE0F}": 9, "👀": "9", "🙏": -9, "👏": Double.nan, "💯": Double.infinity, "🚀": 1e300,
                "✅": ["9"]
            ] as [String: Any],
            forKey: Self.countsKey
        )
        let reloaded = ReactionSuggestions(defaults: fixture.defaults)
        #expect(reloaded.counts == ["🔥": 2])
        #expect(reloaded.suggestions() == ["👍", "❤️", "😂", "🔥", "😮", "😢"])
    }

    @Test
    func `A stored value that is no dictionary counts as none`() {
        fixture.defaults.set("counts", forKey: Self.countsKey)
        let reloaded = ReactionSuggestions(defaults: fixture.defaults)
        #expect(reloaded.suggestions() == Self.initial)
        reloaded.countUse(of: "🔥")
        #expect(ReactionSuggestions(defaults: fixture.defaults).counts == ["🔥": 1])
    }
}
