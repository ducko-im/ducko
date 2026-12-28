import DuckoCore
import DuckoXMPP
import Foundation

extension ConversationRecord {
    func toDomain() -> Conversation? {
        guard let bareJID = BareJID.parse(jid) else { return nil }
        return Conversation(
            id: id,
            accountID: account?.id,
            importSourceJID: importSourceJID,
            jid: bareJID,
            type: Conversation.ConversationType(rawValue: type) ?? .chat,
            displayName: displayName,
            pinPosition: pinPosition,
            isMuted: isMuted,
            lastMessageDate: lastMessageDate,
            lastMessagePreview: lastMessagePreview,
            unreadCount: unreadCount,
            roomSubject: roomSubject,
            roomNickname: roomNickname,
            roomOccupantID: roomOccupantID,
            rejoinsOnConnect: rejoinsOnConnect,
            isListed: isListed,
            roomDestruction: isRoomDestroyed
                ? RoomDestruction(reason: roomDestructionReason, replacement: replacementRoomJID.flatMap(BareJID.parse))
                : nil,
            encryptionEnabled: encryptionEnabled,
            encryptionOptedOut: encryptionOptedOut,
            plaintextRequest: plaintextRequester.map {
                PlaintextRequest(requester: $0, reason: plaintextRequestReason, isConfirmed: plaintextRequestConfirmed)
            },
            occupantNickname: occupantNickname,
            lastReadTimestamp: lastReadTimestamp,
            lastReadMessageID: lastReadMessageID,
            createdAt: createdAt
        )
    }

    func update(from conversation: Conversation) {
        jid = conversation.jid.description
        type = conversation.type.rawValue
        importSourceJID = conversation.importSourceJID
        displayName = conversation.displayName
        pinPosition = conversation.pinPosition
        isMuted = conversation.isMuted
        lastMessageDate = conversation.lastMessageDate
        lastMessagePreview = conversation.lastMessagePreview
        unreadCount = conversation.unreadCount
        roomSubject = conversation.roomSubject
        roomNickname = conversation.roomNickname
        roomOccupantID = conversation.roomOccupantID
        rejoinsOnConnect = conversation.rejoinsOnConnect
        isListed = conversation.isListed
        isRoomDestroyed = conversation.roomDestruction != nil
        roomDestructionReason = conversation.roomDestruction?.reason
        replacementRoomJID = conversation.roomDestruction?.replacement?.description
        encryptionEnabled = conversation.encryptionEnabled
        encryptionOptedOut = conversation.encryptionOptedOut
        plaintextRequester = conversation.plaintextRequest?.requester
        plaintextRequestReason = conversation.plaintextRequest?.reason
        plaintextRequestConfirmed = conversation.plaintextRequest?.isConfirmed ?? false
        occupantNickname = conversation.occupantNickname
        lastReadTimestamp = conversation.lastReadTimestamp
        lastReadMessageID = conversation.lastReadMessageID
    }
}
