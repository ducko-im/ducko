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
