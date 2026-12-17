import DuckoCore
import DuckoXMPP
import Foundation

func handleRosterCommand(context: REPLContext) async {
    let environment = context.environment
    let contacts: [Contact]
    do {
        contacts = try await environment.rosterService.settledContacts(accountID: context.accountID)
        // Nothing loads the account's conversations when the session starts, and the markers come from them.
        try await environment.chatService.loadConversations(for: context.accountID)
    } catch {
        print(context.formatter.formatError(error))
        return
    }
    let (presences, conversations) = await MainActor.run {
        (environment.presenceService.contactPresences, environment.chatService.openConversations)
    }

    guard !contacts.isEmpty else {
        print(context.formatter.formatEmptyResult(.roster(accountID: context.accountID)))
        return
    }

    printRoster(groups: ContactGroup.grouping(contacts), presences: presences, conversations: conversations, formatter: context.formatter)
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
    guard let bareJID = BareJID.parse(jidString) else {
        print(context.formatter.formatError(CLIError.invalidJID(jidString)))
        return
    }
    let jid = bareJID.description
    do {
        if denying {
            try await context.environment.rosterService.denySubscription(jidString: jid, accountID: context.accountID)
            print(context.formatter.formatCommandResult(.subscriptionDenied(jid: jid)))
        } else {
            try await context.environment.rosterService.approveSubscription(jidString: jid, accountID: context.accountID)
            print(context.formatter.formatCommandResult(.subscriptionApproved(jid: jid)))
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

func handleAskToSeeREPLCommand(_ jidString: String, context: REPLContext) async {
    guard let bareJID = BareJID.parse(jidString) else {
        print(context.formatter.formatError(CLIError.invalidJID(jidString)))
        return
    }
    do {
        try await context.environment.rosterService.requestSubscription(jidString: bareJID.description, accountID: context.accountID)
        print(context.formatter.formatCommandResult(.statusRequested(jid: bareJID.description)))
    } catch {
        print(context.formatter.formatError(error))
    }
}

func handleContactEditREPLCommand(_ arguments: String, command: ContactEditREPLCommand, context: REPLContext) async {
    await print(contactEditREPLLine(arguments, command: command, context: context))
}

/// What `command` prints for the contact whose address `arguments` starts with.
func contactEditREPLLine(_ arguments: String, command: ContactEditREPLCommand, context: REPLContext) async -> String {
    let parts = arguments.split(separator: " ", maxSplits: 1)
    let jidString = String(parts[0])
    guard let bareJID = BareJID.parse(jidString) else {
        return context.formatter.formatError(CLIError.invalidJID(jidString))
    }
    guard let edit = command.edit(parts.count > 1 ? String(parts[1]) : "") else {
        return context.formatter.formatUsageError(command.usage)
    }
    let rosterService = await context.environment.rosterService

    do {
        let contact = try await settledContact(bareJID, accountID: context.accountID, environment: context.environment)
        let outcome = switch edit {
        case let .rename(name):
            try await rosterService.updateContact(contact, name: name, groups: contact.groups, clearsAlias: true, accountID: context.accountID)
        case let .regroup(change):
            try await rosterService.regroup(contact, change: change)
        }
        return context.formatter.formatRosterCommand(outcome)
    } catch {
        return context.formatter.formatError(error)
    }
}

/// The REPL commands that change a contact's roster name or groups.
enum ContactEditREPLCommand: String {
    case rename = "/rename", group = "/group", groupAdd = "/group-add", groupRemove = "/group-remove"

    /// The usage line of a command that needs a group, which `edit` refuses without one.
    var usage: String {
        "Usage: \(rawValue) <jid> <group>"
    }

    /// The change the text after the address asks for, trimmed. Leaving it out clears the name for `/rename` and the
    /// groups for `/group`. `/group-add` and `/group-remove` refuse it with nil.
    func edit(_ value: String) -> ContactEdit? {
        let value = value.trimmingCharacters(in: .whitespaces)
        let newValue: String? = value.isEmpty ? nil : value
        switch self {
        case .rename: return .rename(newValue)
        case .group: return .regroup(newValue.map { .set([$0]) } ?? .clear)
        case .groupAdd, .groupRemove:
            guard let group = newValue else { return nil }
            return .regroup(self == .groupAdd ? .edit(add: [group], remove: []) : .edit(add: [], remove: [group]))
        }
    }
}

/// A change to a contact. `rename` sets their roster name, or clears it, and clears their private alias. `regroup`
/// changes their groups and keeps both names.
enum ContactEdit: Equatable {
    case rename(String?)
    case regroup(RosterGroupChange)
}
