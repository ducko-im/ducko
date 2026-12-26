import DuckoXMPP
import Foundation

extension ChatService {
    /// Applies the correction, retraction or reactions that `message`, sent at `sentTime`, carries in the chat with
    /// `peer`. Returns whether `message` carried one, so it is never stored as a message even when the amendment cannot
    /// be applied. Only a decrypted amendment that applies also goes to `onDecryptedAmendment`.
    ///
    /// `peer` is the recipient of a sent carbon, and the sender of anything else. `roomAuthor` is who sent `message` in a
    /// room or a room's private chat. `delayedTime` is the time a trusted delay on a live message names. It is nil for one
    /// that arrived just now, as a carbon does.
    ///
    /// `isDecrypted` tells that `message` is what an encrypted one decrypted to, and `isFromUntrustedDevice` that this one
    /// came from a device the user has not trusted for encryption.
    func applyAmendment(
        carriedBy message: XMPPMessage, chatWith peer: JID, sentAt sentTime: Date, delayedTime: Date? = nil,
        roomAuthor: RoomAuthorIdentity? = nil, isDecrypted: Bool, isFromUntrustedDevice: Bool = false, accountID: UUID
    ) async -> Bool {
        guard message.carriesAmendment else { return false }
        let messageType = message.messageType ?? .normal
        guard let conversation = await amendedConversation(chatWith: peer, messageType: messageType, accountID: accountID),
              let amendment = MessageAmendment(
                  message, timestamp: sentTime, delayedTime: delayedTime, roomAuthor: roomAuthor, in: conversation, isDecrypted: isDecrypted,
                  isFromUntrustedDevice: isFromUntrustedDevice
              ),
              case .applied = await apply(amendment, in: conversation, accountID: accountID)
        else { return true }
        if isDecrypted {
            onDecryptedAmendment?(amendment.event(messageType: messageType), isFromUntrustedDevice, accountID)
        }
        return true
    }
}
