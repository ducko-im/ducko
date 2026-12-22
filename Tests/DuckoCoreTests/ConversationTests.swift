import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCore

struct ConversationTests {
    private func conversation(
        jid: BareJID, type: Conversation.ConversationType = .chat, displayName: String?, occupantNickname: String? = nil
    ) -> Conversation {
        Conversation(
            id: UUID(),
            jid: jid,
            type: type,
            displayName: displayName,
            isMuted: false,
            unreadCount: 0,
            occupantNickname: occupantNickname,
            createdAt: Date()
        )
    }

    private func contact(name: String?) -> Contact {
        Contact(
            id: UUID(), accountID: UUID(), jid: Self.bob, name: name, subscription: .both, groups: [], isBlocked: false, createdAt: Date()
        )
    }

    @Test func `displayTitle prefers the explicit display name`() throws {
        let jid = try #require(BareJID(localPart: "bob", domainPart: "example.com"))
        #expect(conversation(jid: jid, displayName: "Bobby").displayTitle == "Bobby")
    }

    @Test(arguments: [nil, "", " \n\u{2028}"])
    func `a room without a name goes by its JID's local part`(displayName: String?) throws {
        let jid = try #require(BareJID(localPart: "lobby", domainPart: "conference.example.com"))
        #expect(conversation(jid: jid, type: .groupchat, displayName: displayName).displayTitle == "lobby")
    }

    @Test func `a room without a name or a local part goes by its full JID`() throws {
        let jid = try #require(BareJID(localPart: nil, domainPart: "conference.example.com"))
        #expect(conversation(jid: jid, type: .groupchat, displayName: nil).displayTitle == "conference.example.com")
    }

    @Test(arguments: [nil, "", " \n\u{2028}"])
    func `a direct chat without a name goes by the full JID`(displayName: String?) {
        #expect(conversation(jid: Self.bob, displayName: displayName).displayTitle == "bob@example.com")
    }

    @Test(arguments: [
        ("Stored", "nick", "Stored"),
        (nil, "nick", "nick"),
        ("\n", "nick\nname", "nick name"),
        (nil, " ", "bob@example.com")
    ])
    func `a room's private chat goes by its name, else the occupant's nickname, else the JID`(
        displayName: String?, nickname: String, title: String
    ) {
        #expect(conversation(jid: Self.bob, displayName: displayName, occupantNickname: nickname).displayTitle == title)
    }

    @Test(arguments: ["\n", "\u{2028}"])
    func `displayTitle is on one line while the stored name keeps its line break`(lineBreak: String) {
        let chat = conversation(jid: Self.bob, displayName: "Bob\(lineBreak)Builder")

        #expect(chat.displayTitle == "Bob Builder")
        #expect(chat.displayName == "Bob\(lineBreak)Builder")
    }

    @Test(arguments: [
        ("Roster", "Stored", "Roster"),
        (" \n", "Stored", "Stored"),
        (nil, "Stored", "Stored"),
        (nil, nil, "bob@example.com")
    ])
    func `a direct chat goes by the contact's name, else its own, else the full JID`(
        contactName: String?, displayName: String?, title: String
    ) {
        #expect(conversation(jid: Self.bob, displayName: displayName).title(with: contact(name: contactName)) == title)
    }

    @Test func `a direct chat with someone who is no contact goes by its own title`() {
        #expect(conversation(jid: Self.bob, displayName: "Stored").title(with: nil) == "Stored")
    }

    @Test func `a contact at the same address names neither a room nor a room's private chat`() {
        let contact = contact(name: "Roster")

        #expect(conversation(jid: Self.bob, type: .groupchat, displayName: nil).title(with: contact) == "bob")
        #expect(conversation(jid: Self.bob, displayName: nil, occupantNickname: "nick").title(with: contact) == "nick")
    }

    @Test func `only a room's private chat is opened by an address with a nickname`() {
        #expect(conversation(jid: Self.bob, displayName: "Stored").chatAddress.description == "bob@example.com")
        #expect(conversation(jid: Self.bob, type: .groupchat, displayName: "Stored").chatAddress.description == "bob@example.com")
        #expect(conversation(jid: Self.bob, displayName: "Stored", occupantNickname: "Nick Name").chatAddress.description == "bob@example.com/Nick Name")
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
