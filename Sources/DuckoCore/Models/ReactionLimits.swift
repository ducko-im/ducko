import DuckoXMPP

/// What a room allows its occupants to react with (XEP-0444).
public struct ReactionLimits: Sendable, Equatable {
    /// The emoji the room takes, in its order. Nil where it takes any.
    public let allowed: [String]?
    /// How many emoji one person may have on a message. Nil without a limit.
    public let maximum: Int?

    public init(allowed: [String]? = nil, maximum: Int? = nil) {
        self.allowed = allowed
        self.maximum = maximum
    }

    /// Whether the room takes `emoji`, in whatever spelling it lists it.
    public func allows(_ emoji: String) -> Bool {
        spelling(of: emoji) != nil
    }

    /// How the room spells `emoji`, or nil where it does not take it. The room's spelling goes out in place of the chosen
    /// one, so one that is itself no emoji does not count.
    private func spelling(of emoji: String) -> String? {
        guard let allowed else { return emoji }
        let key = ReactionEmoji.key(of: emoji)
        return allowed.first { ReactionEmoji.key(of: $0) == key && ReactionEmoji.isEmoji($0) }
    }
}

extension ReactionLimits {
    /// The limits in the fields of a room's restrictions form. An empty list, and a maximum that is negative or no number,
    /// limit nothing.
    init(_ form: [DataFormField]) {
        let values = { (name: String) in form.first { $0.variable == name }?.values ?? [] }
        let allowed = values("allowlist")
        self.init(
            allowed: allowed.isEmpty ? nil : allowed,
            maximum: values("max_reactions_per_user").first.flatMap(Int.init).flatMap { $0 >= 0 ? $0 : nil }
        )
    }

    /// `emojis`, the user's own oldest first, with `emoji` removed when it is among them and else added. All are in the
    /// room's own spelling. Those the room no longer takes go, and so do the oldest ones over its maximum, or over what
    /// counts of one person anywhere.
    func toggling(_ emoji: String, in emojis: [String]) throws -> [String] {
        let key = ReactionEmoji.key(of: emoji)
        var toggled = emojis.filter { ReactionEmoji.key(of: $0) != key }.compactMap(spelling(of:))
        if !emojis.contains(where: { ReactionEmoji.key(of: $0) == key }) {
            guard let spelled = spelling(of: emoji) else { throw ChatService.ChatServiceError.emojiNotAllowed(emoji) }
            toggled.append(spelled)
        }
        return toggled.suffix(min(maximum ?? ReactionEmoji.maximumPerPerson, ReactionEmoji.maximumPerPerson))
    }
}
