import DuckoCore
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoApp

struct IncomingNoticeTests {
    private static let friend = BareJID(localPart: "friend", domainPart: "example.com")!
    private static let contact = Contact(
        id: UUID(), accountID: UUID(), jid: friend, name: "Best Friend", subscription: .both, groups: [],
        isBlocked: false, createdAt: Date()
    )

    private static func conversation(
        type: Conversation.ConversationType = .chat, displayName: String? = nil, occupantNickname: String? = nil
    ) -> Conversation {
        Conversation(
            id: UUID(), accountID: UUID(), jid: friend, type: type, displayName: displayName, isMuted: false,
            unreadCount: 0, occupantNickname: occupantNickname, createdAt: Date()
        )
    }

    private static func messageNotice(
        in conversation: Conversation, contact: Contact? = nil, body: String = "hi", quoteLength: Int? = nil, attachments: [DuckoCore.Attachment] = []
    ) -> IncomingNotice {
        let message = ChatMessage(
            id: UUID(), conversationID: conversation.id, fromJID: conversation.jid.description, body: body,
            timestamp: Date(), isOutgoing: false, isDelivered: false, isEdited: false, type: "chat", replyToID: quoteLength.map { _ in "m1" },
            replyFallbackRange: quoteLength.map { 0 ..< $0 }, attachments: attachments
        )
        return .forMessage(message, in: conversation, contact: contact)
    }

    private static let offerAccountID = UUID()

    private static func offerNotice(in conversation: Conversation?, contact: Contact? = nil) -> IncomingNotice {
        let offer = FileTransferService.IncomingFileOffer(
            offerID: "1", fileName: "pond.pdf", fileSize: 1, fromJIDString: friend.description, accountID: offerAccountID
        )
        return .forFileOffer(offer, in: conversation, contact: contact)
    }

    /// Opened by the room's address, a private message would be answered in front of everyone.
    @Test func `a private message's notice opens the chat with the occupant, not the room`() {
        let occupantChat = Self.conversation(displayName: "Nick", occupantNickname: "Nick")
        let notice = Self.messageNotice(in: occupantChat)

        #expect(notice.senderName == "Nick")
        #expect(notice.chatAddress == "friend@example.com/Nick")
        #expect(notice.accountID == occupantChat.accountID)
        #expect(Self.messageNotice(in: Self.conversation()).chatAddress == "friend@example.com")
        #expect(Self.messageNotice(in: Self.conversation(type: .groupchat)).chatAddress == "friend@example.com")
    }

    @Test func `a notice is titled with the roster name, else the chat's own name, else the full address`() {
        let named = Self.conversation(displayName: "Friend at work")
        let unnamed = Self.conversation()

        #expect(Self.messageNotice(in: named, contact: Self.contact).senderName == "Best Friend")
        #expect(Self.messageNotice(in: unnamed, contact: Self.contact).senderName == "Best Friend")
        #expect(Self.messageNotice(in: named).senderName == "Friend at work")
        // A stranger has no roster name.
        #expect(Self.messageNotice(in: unnamed).senderName == "friend@example.com")
    }

    @Test func `a file sent without text is announced by its name`() {
        let file = DuckoCore.Attachment(id: UUID(), url: "https://example.com/pond.pdf", fileName: "pond.pdf")

        #expect(Self.messageNotice(in: Self.conversation(), body: "", attachments: [file]).body == "pond.pdf")
        #expect(Self.messageNotice(in: Self.conversation(), body: file.url, attachments: [file]).body == "pond.pdf")
        let reply = Self.messageNotice(in: Self.conversation(), body: "> Hi\n\(file.url)", quoteLength: 5, attachments: [file])
        #expect(reply.body == "pond.pdf")
    }

    @Test func `a room's notice is titled with the room, whatever contact has its address`() {
        let room = Self.conversation(type: .groupchat, displayName: "Team")

        #expect(Self.messageNotice(in: room, contact: Self.contact).senderName == "Team")
    }

    @Test func `a file offer's notice names its sender also before there is a chat with them`() {
        let named = Self.conversation(displayName: "Friend at work")

        #expect(Self.offerNotice(in: named, contact: Self.contact) == IncomingNotice(
            subject: .fileOffer(id: "1"), senderName: "Best Friend", body: "Wants to send you pond.pdf", chatAddress: "friend@example.com",
            accountID: Self.offerAccountID
        ))
        #expect(Self.offerNotice(in: Self.conversation(), contact: Self.contact).senderName == "Best Friend")
        #expect(Self.offerNotice(in: named).senderName == "Friend at work")
        #expect(Self.offerNotice(in: nil, contact: Self.contact).senderName == "Best Friend")
        #expect(Self.offerNotice(in: nil).senderName == "friend@example.com")
    }
}
