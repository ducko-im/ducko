import DuckoCore
import DuckoXMPP
import Foundation

extension JSONFormatter {
    func formatRoomInvite(invite: RoomInvite, account: String) -> String {
        var dict: [String: String] = [
            "type": "room_invite",
            "room": invite.room.description,
            "from": invite.from.bareJID.description,
            "account": account
        ]
        if let reason = invite.reason { dict["reason"] = reason }
        if let nickname = invite.inviterNickname { dict["nickname"] = nickname }
        return encode(dict)
    }

    func formatRoomInviteBouncedEvent(room: BareJID, invitee: BareJID, error: XMPPStanzaError, account: String) -> String {
        var dict: [String: String] = [
            "type": "room_invite_bounced",
            "room": room.description,
            "jid": invitee.description,
            "condition": error.condition.rawValue,
            "account": account
        ]
        if let text = error.text { dict["text"] = text }
        return encode(dict)
    }

    /// A correction's, retraction's or reaction's record: `fields`, and who sent it.
    func formatAmendedMessage(
        _ fields: [String: String], from: JID, messageType: XMPPMessage.MessageType, roomAuthor: RoomAuthorIdentity?, isFromUntrustedDevice: Bool
    ) -> String {
        var dict = fields
        dict["from"] = from.bareJID.description
        dict["message_type"] = messageType.rawValue
        if let nickname = roomSenderNickname(from, messageType: messageType, roomAuthor: roomAuthor) { dict["nickname"] = nickname }
        if isFromUntrustedDevice { dict["untrusted_device"] = "true" }
        return encode(dict)
    }

    func formatRoomJoinRefusedEvent(room: BareJID, error: XMPPStanzaError, account: String) -> String {
        var dict: [String: String] = [
            "type": "room_join_refused",
            "room": room.description,
            "condition": error.condition.rawValue,
            "account": account
        ]
        if let text = error.text { dict["text"] = text }
        return encode(dict)
    }

    func formatRoomDestroyedEvent(room: BareJID, reason: String?, alternate: BareJID?, account: String) -> String {
        var dict: [String: String] = [
            "type": "room_destroyed",
            "room": room.description,
            "account": account
        ]
        if let reason { dict["reason"] = reason }
        if let alternate { dict["alternate"] = alternate.description }
        return encode(dict)
    }

    func formatRoomSubjectEvent(room: BareJID, subject: String?, setter: JID?, account: String) -> String {
        var dict: [String: String] = [
            "type": "room_subject_changed",
            "room": room.description,
            "account": account
        ]
        if let subject { dict["subject"] = subject }
        if let setter { dict["setter"] = setter.bareJID.description }
        if let nickname = occupantNickname(setter) { dict["nickname"] = nickname }
        return encode(dict)
    }
}
