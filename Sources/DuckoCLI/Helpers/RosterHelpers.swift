import DuckoCore
import DuckoXMPP
import Foundation

/// The roster contact at `jid` once the account's roster is settled, which a change to them needs.
@MainActor
func settledContact(_ jid: BareJID, accountID: UUID, environment: AppEnvironment) async throws -> Contact {
    guard let contact = try await environment.rosterService.settledContacts(accountID: accountID).first(where: { $0.jid == jid }) else {
        throw CLIError.notInRoster(jid.description)
    }
    return contact
}

/// `conversations` holds the contacts' chats, which give their pinned and muted markers.
@MainActor
func printRoster(groups: [ContactGroup], presenceService: PresenceService, conversations: [Conversation], formatter: any CLIFormatter) {
    for group in groups {
        print(formatter.formatGroupHeader(group))
        for contact in group.contacts {
            let conversation = conversations.directChat(with: contact.jid, accountID: contact.accountID)
            print(formatter.contactLine(for: contact, presenceService: presenceService, conversation: conversation))
        }
    }
}

@MainActor
extension CLIFormatter {
    func contactLine(for contact: Contact, presenceService: PresenceService, conversation: Conversation?) -> String {
        formatContactWithPresence(
            contact, presence: presenceService.presence(for: contact.jid, accountID: contact.accountID),
            idleSince: presenceService.idleSince(for: contact.jid, accountID: contact.accountID), conversation: conversation
        )
    }
}
