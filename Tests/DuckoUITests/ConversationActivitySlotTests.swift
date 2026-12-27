import Testing
@testable import DuckoUI

@MainActor
struct ConversationActivitySlotTests {
    @Test(arguments: [
        (0, false, ""),
        (0, true, "Typing"),
        (1, false, "1 unread message"),
        (12, false, "12 unread messages"),
        (2, true, "2 unread messages")
    ])
    func `accessibility description names unread messages before typing`(unreadCount: Int, isTyping: Bool, expected: String) {
        let slot = ConversationActivitySlot(unreadCount: unreadCount, isMuted: false, isTyping: isTyping, resting: .presence(.offline))
        #expect(slot.shownUnreadCount == unreadCount)
        #expect(slot.accessibilityDescription == expected)
    }

    @Test(arguments: [(0, "On a call"), (2, "2 unread messages")])
    func `a call is named before typing and after unread messages`(unreadCount: Int, expected: String) {
        let slot = ConversationActivitySlot(unreadCount: unreadCount, isMuted: false, isTyping: true, resting: .presence(.offline), isOnCall: true)
        #expect(slot.accessibilityDescription == expected)
    }

    @Test(arguments: [(false, ""), (true, "Typing")])
    func `a muted chat shows no unread count`(isTyping: Bool, expected: String) {
        let slot = ConversationActivitySlot(unreadCount: 3, isMuted: true, isTyping: isTyping, resting: .presence(.offline))
        #expect(slot.shownUnreadCount == 0)
        #expect(slot.accessibilityDescription == expected)
    }
}
