import DuckoCore
import DuckoXMPP

/// `conversations` holds the contacts' chats, which give their pinned and muted markers.
func printRoster(groups: [ContactGroup], presences: [BareJID: PresenceService.PresenceStatus], conversations: [Conversation], formatter: any CLIFormatter) {
    for group in groups {
        print(formatter.formatGroupHeader(group))
        for contact in group.contacts {
            let presence = presences[contact.jid]
            let conversation = conversations.directChat(with: contact.jid, accountID: contact.accountID)
            print(formatter.formatContactWithPresence(contact, presence: presence, conversation: conversation))
        }
    }
}
