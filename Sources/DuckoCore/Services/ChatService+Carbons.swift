import DuckoXMPP
import Foundation

extension ChatService {
    /// Applies the correction or retraction that `message`, sent at `sentTime`, carries in the chat with `peer`. For a
    /// carbon, `peer` is the recipient of a sent one and the sender of a received one; otherwise it is the sender.
    /// `message` is a plaintext carbon, or a decrypted message when `isDecrypted`, and only a decrypted amendment that
    /// applies also goes to `onDecryptedAmendment`. `roomAuthor` is who sent it in a room or a room's private chat.
    /// `isFromUntrustedDevice` tells that a decrypted one came from a device the user has not trusted for encryption.
    /// Returns whether `message` carried an amendment, so it is never stored as a message even when the amendment
    /// cannot be applied.
    func applyAmendment(
        carriedBy message: XMPPMessage, chatWith peer: JID, sentAt sentTime: Date, roomAuthor: RoomAuthorIdentity? = nil, isDecrypted: Bool,
        isFromUntrustedDevice: Bool = false, accountID: UUID
    ) async -> Bool {
        guard message.carriesAmendment else { return false }
        let messageType = message.messageType ?? .normal
        guard let conversation = await amendedConversation(chatWith: peer, messageType: messageType, accountID: accountID),
              let amendment = MessageAmendment(
                  message, timestamp: sentTime, roomAuthor: roomAuthor, in: conversation, isDecrypted: isDecrypted, isFromUntrustedDevice: isFromUntrustedDevice
              ),
              await apply(amendment, in: conversation, accountID: accountID) != nil
        else { return true }
        if isDecrypted {
            onDecryptedAmendment?(amendment.event(messageType: messageType), isFromUntrustedDevice, accountID)
        }
        return true
    }
}
