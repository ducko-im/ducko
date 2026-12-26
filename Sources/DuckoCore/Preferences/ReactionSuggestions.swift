import Foundation

/// The emoji a reaction picker offers first, ranked by how often and how lately the user added each to a message.
@MainActor @Observable
public final class ReactionSuggestions {
    private enum Keys {
        static let counts = "chatReactionUseCounts"
    }

    private static let defaultKeys = ["👍", "❤️", "😂", "😮", "😢", "🎉"].map(ReactionEmoji.key(of:))
    /// What the first six emoji have ahead of the others, by rank. The last is more than one use counts, so an emoji
    /// never enters the six by a single use.
    private static let headStarts = [3, 2.6, 2.2, 1.8, 1.5, 1.2]
    private static let fading = 0.97
    /// The least a count is kept for, and a bound above the 33.3 that an emoji used every time approaches.
    private static let countRange = 0.05 ... 34

    private let defaults: UserDefaults

    /// The uses of each emoji by its key, faded with every later use of any.
    private(set) var counts: [String: Double] {
        didSet { defaults.set(counts, forKey: Keys.counts) }
    }

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        self.counts = Self.loadCounts(from: defaults)
    }

    /// Counts that the user added `emoji` to a message.
    public func countUse(of emoji: String) {
        var faded = counts.mapValues { $0 * Self.fading }
        faded[ReactionEmoji.key(of: emoji), default: 0] += 1
        counts = faded.filter { Self.countRange.contains($0.value) }
    }

    /// The six emoji to offer, best first, or fewer where `allowed`, a room's own list, holds fewer.
    public func suggestions(allowed: [String]? = nil) -> [String] {
        let pool = allowed.map { ReactionEmoji.distinct($0).map(ReactionEmoji.key(of:)) } ?? Self.defaultKeys + counts.keys.sorted()
        let others = pool.filter { !Self.defaultKeys.contains($0) }
        let ranked = (Self.defaultKeys.filter(pool.contains) + others).enumerated().map { rank, key in
            (rank: rank, key: key, score: (counts[key] ?? 0) + (rank < Self.headStarts.count ? Self.headStarts[rank] : 0))
        }
        return ranked
            .sorted { ($1.score, $0.rank) < ($0.score, $1.rank) }
            .prefix(Self.headStarts.count)
            .map { ReactionEmoji.displayForm(of: $0.key) }
    }

    /// The stored counts without anything that cannot be one.
    private static func loadCounts(from defaults: UserDefaults) -> [String: Double] {
        let stored = defaults.dictionary(forKey: Keys.counts) ?? [:]
        return stored.compactMapValues { $0 as? Double }.filter { key, count in
            ReactionEmoji.isEmoji(key) && ReactionEmoji.key(of: key) == key && countRange.contains(count)
        }
    }
}
