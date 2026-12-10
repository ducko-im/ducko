import DuckoCore
import Foundation

/// What the contact list reads from the open conversations, gathered in one pass. Keyed by account and address, so two
/// accounts' chats with the same peer never read each other's.
struct ContactListConversationIndex {
    private(set) var lastMessageDates: [ConversationKey: Date] = [:]
    /// Unmuted direct chats with unread messages, whose contacts Hide Offline keeps in view.
    private(set) var unreadChats: Set<ConversationKey> = []
    /// The pin of each pinned direct chat.
    private(set) var pins: [ConversationKey: PinSlot] = [:]
    /// The listed rooms in the Pinned section.
    private(set) var pinnedRooms: [Conversation] = []
    /// The listed rooms in the Rooms section, in the order the conversations came.
    private(set) var unpinnedRooms: [Conversation] = []

    init(_ conversations: [Conversation]) {
        for conversation in conversations {
            let key = ConversationKey(accountID: conversation.accountID, jid: conversation.jid.description)
            if let date = conversation.lastMessageDate {
                lastMessageDates[key] = date
            }
            if conversation.isDirectChat {
                if conversation.badgedUnreadCount > 0 {
                    unreadChats.insert(key)
                }
                if let slot = conversation.pinSlot {
                    pins[key] = slot
                }
            } else if conversation.isListedRoom {
                if conversation.isPinned {
                    pinnedRooms.append(conversation)
                } else {
                    unpinnedRooms.append(conversation)
                }
            }
        }
    }
}
