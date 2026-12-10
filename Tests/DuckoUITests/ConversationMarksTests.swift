import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoUI

@MainActor
struct ConversationMarksTests {
    private static let bob = BareJID(localPart: "bob", domainPart: "example.com")!

    @Test(arguments: [(false, false, ""), (true, false, "Blocked"), (false, true, "Muted"), (true, true, "Blocked, Muted")])
    func `the value says Blocked before Muted, and each mark adds its width`(isBlocked: Bool, isMuted: Bool, expected: String) {
        let marks = ConversationMarks(isBlocked: isBlocked, isMuted: isMuted)

        #expect(marks.accessibilityValue() == expected)
        #expect(marks.width == CGFloat(marks.accessibilityParts.count) * ConversationMarks.markWidth)
    }

    @Test func `the value puts the marks between what leads and what trails, leaving out empty parts`() {
        let marks = ConversationMarks(isBlocked: false, isMuted: true)

        #expect(marks.accessibilityValue(after: "Not in this room", then: "Typing") == "Not in this room, Muted, Typing")
        #expect(marks.accessibilityValue(after: nil, then: "") == "Muted")
        #expect(ConversationMarks(isBlocked: false, isMuted: false).accessibilityValue(then: "2 unread messages") == "2 unread messages")
    }

    @Test func `a contact's marks read their blocked flag and only their own chat's mute on their account`() async throws {
        let store = MockPersistenceStore()
        let accountID = UUID()
        let otherAccountID = UUID()
        for (account, type) in [(otherAccountID, Conversation.ConversationType.chat), (accountID, .groupchat)] {
            await store.addConversation(Conversation(
                id: UUID(), accountID: account, jid: Self.bob, type: type, isMuted: true, unreadCount: 0, createdAt: Date()
            ))
        }
        let environment = AppEnvironment(store: store, transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
        try await environment.chatService.loadConversations(for: accountID)
        try await environment.chatService.loadConversations(for: otherAccountID)
        let contact = Contact(id: UUID(), accountID: accountID, jid: Self.bob, subscription: .both, groups: [], isBlocked: true, createdAt: Date())

        let marks = ConversationMarks(contact: contact, chatService: environment.chatService)

        #expect(marks.isBlocked)
        #expect(!marks.isMuted)

        await store.addConversation(Conversation(id: UUID(), accountID: accountID, jid: Self.bob, type: .chat, isMuted: true, unreadCount: 0, createdAt: Date()))
        try await environment.chatService.loadConversations(for: accountID)

        #expect(ConversationMarks(contact: contact, chatService: environment.chatService).isMuted)
    }
}
