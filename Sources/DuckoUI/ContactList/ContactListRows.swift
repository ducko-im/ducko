import DuckoCore
import Foundation

/// Assembles the contact list's rows from the roster, the open conversations and the list's settings.
enum ContactListRows {
    struct Inputs {
        let conversations: [Conversation]
        let groups: [ContactGroup]
        let searchText: String
        let hideOffline: Bool
        let sortMode: ContactListSortMode
        let isOnline: (Contact) -> Bool
        let statusPriority: (Contact) -> Int
    }

    /// A group's header counts its contacts as the unfiltered roster has them, so search and Hide Offline leave the
    /// count alone. Contacts pinned out of the group into the Pinned section are not counted.
    static func build(_ inputs: Inputs, isExpanded: (ContactListSection) -> Bool) -> [ContactListRow] {
        let index = ContactListConversationIndex(inputs.conversations)
        let key = { (contact: Contact) in ConversationKey(accountID: contact.accountID, jid: contact.jid.description) }
        let unpinnedRoster = inputs.groups.map { group in
            ContactGroup(id: group.id, name: group.name, contacts: group.contacts.filter { index.pins[key($0)] == nil })
        }
        let filtered = ContactListFilter.sortedAndFiltered(
            groups: inputs.groups,
            searchText: inputs.searchText,
            hideOffline: inputs.hideOffline,
            sortMode: inputs.sortMode,
            context: ContactListFilter.PresenceContext(
                isOnline: inputs.isOnline,
                hasUnread: { index.unreadChats.contains(key($0)) },
                statusPriority: inputs.statusPriority,
                lastMessageDate: { index.lastMessageDates[key($0)] },
                pin: { index.pins[key($0)] }
            )
        )
        return ContactListRowBuilder.rows(
            pinned: ContactListPinning.ordered(contacts: filtered.pinnedContacts, rooms: index.pinnedRooms),
            groups: filtered.groups,
            rooms: index.unpinnedRooms,
            isExpanded: isExpanded,
            counts: { group in
                ContactListSizing.onlineCounts(
                    groupID: group.id, unfilteredRoster: unpinnedRoster, displayedContacts: group.contacts, isOnline: inputs.isOnline
                )
            }
        )
    }
}
