import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCore

struct ConversationTests {
    private func conversation(jid: BareJID, displayName: String?) -> Conversation {
        Conversation(
            id: UUID(),
            jid: jid,
            type: .chat,
            displayName: displayName,
            isMuted: false,
            unreadCount: 0,
            createdAt: Date()
        )
    }

    @Test func `displayTitle prefers the explicit display name`() throws {
        let jid = try #require(BareJID(localPart: "bob", domainPart: "example.com"))
        #expect(conversation(jid: jid, displayName: "Bobby").displayTitle == "Bobby")
    }

    @Test func `displayTitle falls back to the JID local part`() throws {
        let jid = try #require(BareJID(localPart: "bob", domainPart: "example.com"))
        #expect(conversation(jid: jid, displayName: nil).displayTitle == "bob")
    }

    @Test func `displayTitle falls back to the full JID when there is no local part`() throws {
        let jid = try #require(BareJID(localPart: nil, domainPart: "conference.example.com"))
        let title = conversation(jid: jid, displayName: nil).displayTitle
        #expect(title == jid.description)
        #expect(title == "conference.example.com")
    }

    private static let bob = BareJID(localPart: "bob", domainPart: "example.com")!

    private static func chat(
        accountID: UUID, type: Conversation.ConversationType = .chat, isMuted: Bool = false, unreadCount: Int = 0,
        isListed: Bool = true, occupantNickname: String? = nil
    ) -> Conversation {
        Conversation(
            id: UUID(), accountID: accountID, jid: bob, type: type, isMuted: isMuted, unreadCount: unreadCount,
            isListed: isListed, occupantNickname: occupantNickname, createdAt: Date()
        )
    }

    @Test func `a contact's direct chat is the one with them alone on their account`() {
        let accountID = UUID()
        let direct = Self.chat(accountID: accountID)
        let others = [
            Self.chat(accountID: UUID()),
            Self.chat(accountID: accountID, type: .groupchat),
            Self.chat(accountID: accountID, occupantNickname: "bob")
        ]

        #expect(others.directChat(with: Self.bob, accountID: accountID) == nil)
        #expect((others + [direct]).directChat(with: Self.bob, accountID: accountID)?.id == direct.id)
    }

    @Test func `the Dock badge counts listed chats' unread messages, none from a muted one`() {
        let accountID = UUID()
        let conversations = [
            Self.chat(accountID: accountID, unreadCount: 2),
            Self.chat(accountID: accountID, type: .groupchat, unreadCount: 3),
            Self.chat(accountID: accountID, isMuted: true, unreadCount: 5),
            Self.chat(accountID: accountID, type: .groupchat, unreadCount: 7, isListed: false)
        ]

        #expect(conversations.badgedUnreadTotal == 5)
        #expect(conversations[2].badgedUnreadCount == 0)
        #expect(conversations[0].badgedUnreadCount == 2)
    }

    @Test func `only a listed room is a listed room`() {
        let accountID = UUID()

        #expect(Self.chat(accountID: accountID, type: .groupchat).isListedRoom)
        #expect(!Self.chat(accountID: accountID, type: .groupchat, isListed: false).isListedRoom)
        #expect(!Self.chat(accountID: accountID).isListedRoom)
    }
}
