/// A sender's emoji reactions to one message (XEP-0444). Each `<reactions>` element carries the sender's whole set, so it
/// replaces the one before it, and an empty one removes them.
public struct MessageReactions: Sendable, Equatable {
    /// The id of the message reacted to: the stanza-id the room assigned to it in a room, its own id elsewhere. Nil only
    /// in a malformed element that names none.
    public let targetID: String?
    /// The emoji in the order they were added, each once.
    public let emojis: [String]

    public init(to targetID: String?, emojis: [String]) {
        self.targetID = targetID
        var seen: Set<String> = []
        self.emojis = emojis.filter { seen.insert($0).inserted }
    }

    init(_ element: XMLElement) {
        self.init(to: element.attribute("id"), emojis: element.children(named: "reaction").compactMap(\.textContent))
    }

    public var element: XMLElement {
        var reactions = XMLElement(name: "reactions", namespace: XMPPNamespaces.reactions, attributes: targetID.map { ["id": $0] } ?? [:])
        for emoji in emojis {
            var reaction = XMLElement(name: "reaction")
            reaction.addText(emoji)
            reactions.addChild(reaction)
        }
        return reactions
    }
}

public extension XMPPMessage {
    /// The reactions the message carries. Nil when it also has a body, in any language, that is not marked as their
    /// fallback (XEP-0428) as a whole, since it is then a message of its own.
    var reactions: MessageReactions? {
        guard let reactions = element.child(named: "reactions", namespace: XMPPNamespaces.reactions) else { return nil }
        let fallback = fallbackIndication(for: XMPPNamespaces.reactions)
        let isBodyFallback = localizedBodies.allSatisfy { body in
            fallback?.bodyRange(in: body.text) == 0 ..< body.text.unicodeScalars.count
        }
        return isBodyFallback ? MessageReactions(reactions) : nil
    }
}
