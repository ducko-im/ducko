public extension ChatMessage {
    /// One emoji on a message, with everyone who has it there.
    struct ShownReaction: Sendable, Equatable, Identifiable {
        /// What all spellings of the emoji share.
        public let id: String
        public let emoji: String
        public let people: [Reactor]

        public var isOwn: Bool {
            people.contains(where: \.isOwn)
        }
    }

    /// The reactions as shown: each emoji once, in the order the emoji first arrived.
    var shownReactions: [ShownReaction] {
        var uses: [String: (emoji: String, people: [Reactor])] = [:]
        for reaction in reactions {
            for emoji in reaction.emojis {
                let key = ReactionEmoji.key(of: emoji)
                // The person is the last one there already when their set holds the emoji in two spellings.
                if uses[key]?.people.last != reaction.reactor {
                    uses[key, default: (emoji, [])].people.append(reaction.reactor)
                }
            }
        }
        return reactionOrder.keys.compactMap { key in
            uses[key].map { ShownReaction(id: key, emoji: ReactionEmoji.displayForm(of: $0.emoji), people: $0.people) }
        }
    }

    /// Whether the user has `emoji`, in any of its spellings, on this message.
    func hasOwnReaction(_ emoji: String) -> Bool {
        ownReaction?.has(emoji) == true
    }
}

extension ChatMessage {
    /// What the user has on this message.
    var ownReaction: MessageReaction? {
        reactions.first(where: \.reactor.isOwn)
    }

    /// Replaces what `reaction`'s reactor has on this message, unless that is newer. Dates compare to the second, the
    /// precision transcripts keep, so a reaction applies alike before and after it is read back.
    mutating func apply(_ reaction: MessageReaction) {
        guard !isRetracted else { return }
        if let index = reactions.firstIndex(where: { $0.reactor.isSame(as: reaction.reactor) }) {
            guard reaction.timestamp.wholeSeconds >= reactions[index].timestamp.wholeSeconds else { return }
            reactionOrder.replace(reactions[index].emojis, with: reaction.emojis)
            reactions[index] = reaction
        } else {
            reactionOrder.replace([], with: reaction.emojis)
            reactions.append(reaction)
        }
    }

    mutating func removeReactions() {
        reactions = []
        reactionOrder = ReactionOrder()
    }
}

extension MessageReaction {
    func has(_ emoji: String) -> Bool {
        emojis.contains { ReactionEmoji.key(of: $0) == ReactionEmoji.key(of: emoji) }
    }
}

/// The emoji on a message in the order they first arrived. The reactions alone cannot tell it, since a new set replaces
/// its person's entry in place. It is kept up with each change instead of worked out from everyone's reactions, because
/// every change ever made is applied again when a transcript is read.
struct ReactionOrder: Equatable {
    private struct Use: Equatable {
        /// How many people have the emoji.
        var people = 0
        let place: Int
    }

    /// By `ReactionEmoji.key(of:)`.
    private var uses: [String: Use] = [:]
    private var nextPlace = 0

    init(_ reactions: [MessageReaction] = []) {
        for reaction in reactions {
            replace([], with: reaction.emojis)
        }
    }

    var keys: [String] {
        uses.sorted { $0.value.place < $1.value.place }.map(\.key)
    }

    /// Takes over that one person's set changed from `old` to `new`. New emoji come last, and one that nobody has anymore
    /// loses its place.
    mutating func replace(_ old: [String], with new: [String]) {
        let oldKeys = Set(old.map(ReactionEmoji.key(of:)))
        var newKeys: Set<String> = []
        for key in new.map(ReactionEmoji.key(of:)) where newKeys.insert(key).inserted && !oldKeys.contains(key) {
            if uses[key] == nil {
                uses[key] = Use(place: nextPlace)
                nextPlace += 1
            }
            uses[key]?.people += 1
        }
        for key in oldKeys.subtracting(newKeys) {
            uses[key]?.people -= 1
            if uses[key]?.people == 0 {
                uses[key] = nil
            }
        }
    }
}
