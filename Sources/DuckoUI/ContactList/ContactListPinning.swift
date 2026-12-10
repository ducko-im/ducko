import DuckoCore
import Foundation

enum ContactListPinning {
    /// Pinned contacts and rooms together in pin order, the order `ChatService.pinnedConversations()` keeps.
    static func ordered(contacts: [(contact: Contact, slot: PinSlot)], rooms: [Conversation]) -> [ContactListPinnedItem] {
        let contactItems = contacts.map { (slot: $0.slot, item: ContactListPinnedItem.contact($0.contact, conversationID: $0.slot.conversationID)) }
        let roomItems = rooms.compactMap { room in room.pinSlot.map { (slot: $0, item: ContactListPinnedItem.room(room)) } }
        return (contactItems + roomItems).sorted { $0.slot < $1.slot }.map(\.item)
    }
}
