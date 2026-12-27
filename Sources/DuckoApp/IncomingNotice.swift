import DuckoCore
import Foundation

/// What a notification of an incoming message or file offer says, and the chat it opens.
struct IncomingNotice: Equatable {
    let subject: NoticeSubject
    let senderName: String
    let body: String
    /// The address that opens the chat, which for a room's private chat names the occupant and not the room.
    let chatAddress: String
    let accountID: UUID?

    /// `contact` is the one at the conversation's address, and names only a chat with them alone.
    static func forMessage(_ message: ChatMessage, in conversation: Conversation, contact: Contact?) -> IncomingNotice {
        IncomingNotice(
            subject: .message(id: message.id, conversationID: conversation.id), senderName: conversation.title(with: contact), body: message.previewText,
            chatAddress: conversation.chatAddress.description, accountID: conversation.accountID
        )
    }

    /// `conversation` is the chat with the offer's sender, when there is one yet. Without one, the notice names the
    /// sender by their name in the roster, else their address.
    static func forFileOffer(
        _ offer: FileTransferService.IncomingFileOffer, in conversation: Conversation?, contact: Contact?
    ) -> IncomingNotice {
        IncomingNotice(
            subject: .fileOffer(id: offer.offerID),
            senderName: conversation?.title(with: contact) ?? contact?.displayName ?? offer.fromJIDString,
            body: "Wants to send you \(offer.fileName)", chatAddress: offer.fromJIDString, accountID: offer.accountID
        )
    }
}
