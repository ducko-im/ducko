import Foundation

/// The emoji one person has on a message (XEP-0444).
public struct MessageReaction: Codable, Sendable, Hashable {
    public var reactor: Reactor
    /// The person's whole set, as `ReactionEmoji.receivedSet` counts it unless it was sent from here. Empty once they removed
    /// their reactions, which keeps an older copy read later from bringing them back.
    public var emojis: [String]
    public var timestamp: Date
    /// The origin-id, else the message id, of the stanza the set came in.
    public var stanzaID: String?

    public init(reactor: Reactor, emojis: [String], timestamp: Date, stanzaID: String? = nil) {
        self.reactor = reactor
        self.emojis = emojis
        self.timestamp = timestamp
        self.stanzaID = stanzaID
    }
}

/// Who reacted to a message.
public struct Reactor: Codable, Sendable, Hashable {
    public var isOwn: Bool
    /// The person's bare JID in a 1:1 chat, and the occupant's nickname in a room and its private chats. The user's own is
    /// their bare JID in a private chat too. For showing only: another occupant can take the nickname.
    public var address: String
    /// Who an occupant is beyond the nickname. Nil in a 1:1 chat, and for the user's own reaction when it was sent from
    /// here or came from the account's own address.
    public var identity: RoomSenderIdentity?

    public init(isOwn: Bool, address: String, identity: RoomSenderIdentity? = nil) {
        self.isOwn = isOwn
        self.address = address
        self.identity = identity
    }

    /// Whether both are the same person. Occupants are the same only by an id both carry: the occupant id where either
    /// has one, else the real JID. Two others without an identity are the same, since only a 1:1 chat's contact has none.
    public func isSame(as other: Reactor) -> Bool {
        if isOwn || other.isOwn { return isOwn == other.isOwn }
        guard let identity, let otherIdentity = other.identity else { return identity == nil && other.identity == nil }
        if identity.occupantID != nil || otherIdentity.occupantID != nil {
            return identity.occupantID == otherIdentity.occupantID
        }
        return identity.realJID != nil && identity.realJID == otherIdentity.realJID
    }
}
