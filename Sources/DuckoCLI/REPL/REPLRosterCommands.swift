import DuckoCore
import DuckoXMPP
import Foundation

func handleRosterCommand(context: REPLContext) async {
    let environment = context.environment
    do {
        // Nothing loads the account's conversations when the session starts, and the markers come from them.
        try await environment.chatService.loadConversations(for: context.accountID)
    } catch {
        print(context.formatter.formatError(error))
        return
    }
    let (groups, presences, conversations) = await MainActor.run {
        (environment.rosterService.groups, environment.presenceService.contactPresences, environment.chatService.openConversations)
    }

    guard !groups.isEmpty else {
        print(context.formatter.formatEmptyResult(.roster(accountID: context.accountID)))
        return
    }

    printRoster(groups: groups, presences: presences, conversations: conversations, formatter: context.formatter)
}

func handleAddCommand(_ arguments: String, context: REPLContext) async {
    let parts = arguments.split(separator: " ", maxSplits: 1)
    let jidString = String(parts[0])
    guard let bareJID = BareJID.parse(jidString) else {
        print(context.formatter.formatError(CLIError.invalidJID(jidString)))
        return
    }
    let name: String? = parts.count > 1 ? String(parts[1]) : nil

    do {
        let outcome = try await context.environment.rosterService.addContact(jid: bareJID, name: name, groups: [], accountID: context.accountID)
        print(context.formatter.formatRosterCommand(outcome))
    } catch {
        print(context.formatter.formatError(error))
    }
}

func handleRemoveCommand(_ jidString: String, context: REPLContext) async {
    do {
        let outcome = try await context.environment.rosterService.removeContact(jidString: jidString, accountID: context.accountID)
        print(context.formatter.formatRosterCommand(outcome))
    } catch {
        print(context.formatter.formatError(error))
    }
}

func handleSubscriptionRequestREPLCommand(_ jidString: String, context: REPLContext, denying: Bool) async {
    guard BareJID.parse(jidString) != nil else {
        print(context.formatter.formatError(CLIError.invalidJID(jidString)))
        return
    }
    do {
        if denying {
            try await context.environment.rosterService.denySubscription(jidString: jidString, accountID: context.accountID)
            print(context.formatter.formatCommandResult(.subscriptionDenied(jid: jidString)))
        } else {
            try await context.environment.rosterService.approveSubscription(jidString: jidString, accountID: context.accountID)
            print(context.formatter.formatCommandResult(.subscriptionApproved(jid: jidString)))
        }
    } catch {
        print(context.formatter.formatError(error))
    }
}

func handleShareStatusREPLCommand(_ jidString: String, context: REPLContext) async {
    do {
        let result = try await context.environment.rosterService.shareStatus(jidString: jidString, accountID: context.accountID)
        print(context.formatter.formatCommandResult(.statusShared(jid: jidString, result: result)))
    } catch {
        print(context.formatter.formatError(error))
    }
}

func handleContactUpdateREPLCommand(_ arguments: String, context: REPLContext, renaming: Bool) async {
    await print(contactUpdateREPLLine(arguments, context: context, renaming: renaming))
}

/// What `/rename` or `/group` prints for the contact whose address `arguments` starts with.
func contactUpdateREPLLine(_ arguments: String, context: REPLContext, renaming: Bool) async -> String {
    let parts = arguments.split(separator: " ", maxSplits: 1)
    let jidString = String(parts[0])
    guard let bareJID = BareJID.parse(jidString) else {
        return context.formatter.formatError(CLIError.invalidJID(jidString))
    }
    let rosterService = await context.environment.rosterService
    guard let contact = await rosterService.contact(jidString: bareJID.description, accountID: context.accountID) else {
        return context.formatter.formatError(CLIError.notInRoster(bareJID.description))
    }
    let request = ContactUpdateRequest(contact: contact, value: parts.count > 1 ? String(parts[1]) : "", renaming: renaming)

    do {
        let outcome = try await rosterService.updateContact(
            contact, name: request.name, groups: request.groups, clearsAlias: request.clearsAlias, accountID: context.accountID
        )
        return context.formatter.formatRosterCommand(outcome)
    } catch {
        return context.formatter.formatError(error)
    }
}

/// What `/rename` or `/group` saves for `contact`, from the value after their address. `/rename` sets the contact's
/// roster name and clears their private alias; `/group` sets their only group and keeps both names. Leaving the value
/// out clears the name or the groups.
struct ContactUpdateRequest {
    let name: String?
    let groups: [String]
    let clearsAlias: Bool

    init(contact: Contact, value: String, renaming: Bool) {
        let value = value.trimmingCharacters(in: .whitespaces)
        let newValue: String? = value.isEmpty ? nil : value
        if renaming {
            self.name = newValue
            self.groups = contact.groups
            self.clearsAlias = true
        } else {
            self.name = contact.name
            self.groups = newValue.map { [$0] } ?? []
            self.clearsAlias = false
        }
    }
}
