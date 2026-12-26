import DuckoXMPP

/// Where something the user sends goes: to a contact, a room, or a room's occupant in a private chat.
enum ChatRecipient: Hashable {
    case contact(BareJID)
    case room(BareJID)
    case occupant(FullJID)
}

extension Conversation {
    /// Throws `invalidJID` for a private chat whose nickname makes no address.
    func recipient() throws -> ChatRecipient {
        if type == .groupchat { return .room(jid) }
        guard let occupantNickname else { return .contact(jid) }
        guard let occupant = FullJID(bareJID: jid, resourcePart: occupantNickname) else {
            throw ChatService.ChatServiceError.invalidJID(occupantNickname)
        }
        return .occupant(occupant)
    }
}
