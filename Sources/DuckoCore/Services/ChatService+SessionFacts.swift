import DuckoXMPP
import Foundation

/// What the account's session tells about one contact or room at one moment. It decides how a message is stored and
/// whether a change applies. Read as a message arrives, since a disconnect takes the session's modules away at once, and a
/// rejoin clears a room's features while it asks for them again.
struct SessionFacts {
    let peer: BareJID
    let accountID: UUID
    /// The account and the room, each as an authority whose stanza-ids are trusted.
    let accountStanzaIDAuthority: BareJID?
    let roomStanzaIDAuthority: BareJID?
    /// The features of the room, as far as they are known.
    let roomFeatures: Set<String>?
    /// The nickname the room confirmed as the user's.
    let confirmedNickname: String?
    /// The occupant id the room gave the user's own presence.
    let ownOccupantID: String?
    /// The user's presence session in the room.
    let ownPresenceSession: String?
    let isRoom: Bool

    /// Whether the room's known features list `feature`.
    func roomAdvertises(_ feature: String) -> Bool {
        roomFeatures?.contains(feature) == true
    }
}

extension ChatService {
    /// What the account's session tells about `peer`, a contact or a room, now.
    func sessionFacts(for peer: BareJID, accountID: UUID) -> SessionFacts {
        let roomModule = accountService?.roomModule(for: accountID)
        return SessionFacts(
            peer: peer,
            accountID: accountID,
            accountStanzaIDAuthority: accountStanzaIDAuthority(accountID: accountID),
            roomStanzaIDAuthority: roomStanzaIDAuthority(peer, accountID: accountID),
            roomFeatures: featureSource.knownRoomInfo(peer, accountID: accountID)?.features,
            confirmedNickname: roomModule?.confirmedNickname(in: peer),
            ownOccupantID: roomModule?.ownOccupantID(in: peer),
            ownPresenceSession: roomModule?.ownPresenceSession(in: peer),
            isRoom: isRoom(peer, accountID: accountID)
        )
    }
}
