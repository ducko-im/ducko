import DuckoXMPP
import Foundation

/// Who may correct or retract a message in a room or a room's private chat (XEP-0308, XEP-0424): its author, told
/// apart by identity rather than by a nickname someone else can take.
extension ChatService {
    /// Whether the correction, or the retraction when `isRetraction`, that `sender` sent may change `original` in
    /// `conversation`, a room or a private chat with one of its occupants.
    func isAuthorizedRoomAmendment(
        of original: ChatMessage, by sender: AmendmentSender, isRetraction: Bool, in conversation: Conversation, facts: SessionFacts
    ) async -> Bool {
        original.isOutgoing
            ? await isOwnRoomAmendment(by: sender, isRetraction: isRetraction, in: conversation, facts: facts)
            : isOccupantAmendment(of: original, by: sender, isRetraction: isRetraction, facts: facts)
    }

    /// Whether another occupant's amendment comes from who sent `original`: under its nickname, and by identity as
    /// `isSameRoomAuthor` compares it.
    private func isOccupantAmendment(of original: ChatMessage, by sender: AmendmentSender, isRetraction: Bool, facts: SessionFacts) -> Bool {
        guard case let .full(occupant) = sender.from, occupant.bareJID == facts.peer, original.fromJID == occupant.resourcePart else { return false }
        return isSameRoomAuthor(sender.roomAuthor, as: original.roomSender, isRetraction: isRetraction, facts: facts)
    }

    /// Whether the user's own amendment comes from the user. A private chat's copy sent from the account is, since the
    /// server authenticates that address. Otherwise its author must be the user as `isSameRoomAuthor` compares it,
    /// against the user's occupant id, the account's real JID, and the user's current presence session in the room.
    private func isOwnRoomAmendment(
        by sender: AmendmentSender, isRetraction: Bool, in conversation: Conversation, facts: SessionFacts
    ) async -> Bool {
        let accountJID = resolvedAccountJID(for: facts.accountID)
        if conversation.type == .chat, sender.from.bareJID == accountJID { return true }
        guard let supportsOccupantIDs = sender.roomAuthor?.roomSupportsOccupantIDs else { return false }
        let user = await RoomSenderIdentity(
            occupantID: supportsOccupantIDs ? ownOccupantID(facts: facts) : nil,
            realJID: accountJID?.description,
            presenceSession: facts.ownPresenceSession
        )
        return isSameRoomAuthor(sender.roomAuthor, as: user, isRetraction: isRetraction, facts: facts)
    }

    /// Whether `author`, who sent an amendment in the room of `facts` or its private chat, is `expected`. Where the room
    /// advertises occupant ids, only the occupant id counts. Without them, a matching real JID counts, though a retraction
    /// trusts it only in a non-anonymous room. A correction also counts an unbroken presence in the room. Unknown support
    /// refuses.
    private func isSameRoomAuthor(
        _ author: RoomAuthorIdentity?, as expected: RoomSenderIdentity?, isRetraction: Bool, facts: SessionFacts
    ) -> Bool {
        guard let author, let supportsOccupantIDs = author.roomSupportsOccupantIDs else { return false }
        if supportsOccupantIDs {
            return author.occupantID != nil && author.occupantID == expected?.occupantID
        }
        if let realJID = author.realJID, realJID.description == expected?.realJID,
           !isRetraction || facts.roomAdvertises(XMPPNamespaces.mucNonAnonymous) {
            return true
        }
        return !isRetraction && author.presenceSession != nil && author.presenceSession == expected?.presenceSession
    }
}
