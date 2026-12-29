import DuckoCore
import DuckoXMPP
import Foundation

func handleStatusCommand(_ arguments: String, context: REPLContext) async {
    let environment = context.environment
    if arguments.isEmpty {
        let (myPresence, myMessage) = await MainActor.run {
            (environment.presenceService.myPresence, environment.presenceService.myStatusMessage)
        }
        print(context.formatter.formatPresence(jid: context.accountJID, status: myPresence.rawValue, message: myMessage))
        return
    }

    let parts = arguments.split(separator: " ", maxSplits: 1)
    let statusString = String(parts[0])
    let message: String? = parts.count > 1 ? String(parts[1]) : nil

    guard let presenceStatus = PresenceService.PresenceStatus(rawValue: statusString) else {
        print(context.formatter.formatError(CLIError.invalidPresenceStatus(statusString)))
        return
    }

    await applyPresence(presenceStatus, message: message, environment: environment, accountID: context.accountID)

    print(context.formatter.formatPresence(jid: context.accountJID, status: presenceStatus.rawValue, message: message))
}

func handleWhoCommand(context: REPLContext) async {
    let environment = context.environment
    let contacts: [Contact]
    do {
        contacts = try await environment.rosterService.settledContacts(accountID: context.accountID)
        try await environment.chatService.loadConversations(for: context.accountID)
    } catch {
        print(context.formatter.formatError(error))
        return
    }
    let lines = await MainActor.run {
        contacts.filter { environment.presenceService.presence(for: $0.jid, accountID: $0.accountID) != nil }
            .sorted { $0.jid.description < $1.jid.description }
            .map { contact in
                let conversation = environment.chatService.openConversations.directChat(with: contact.jid, accountID: contact.accountID)
                return context.formatter.contactLine(for: contact, presenceService: environment.presenceService, conversation: conversation)
            }
    }

    guard !lines.isEmpty else {
        print(context.formatter.formatEmptyResult(.onlineContacts))
        return
    }

    for line in lines {
        print(line)
    }
}

func handleDirectedPresenceREPLCommand(_ jidString: String, context: REPLContext) async {
    guard JID.parse(jidString) != nil else {
        print(context.formatter.formatError(CLIError.invalidJID(jidString)))
        return
    }
    do {
        try await context.environment.presenceService.sendDirectedPresence(to: jidString, accountID: context.accountID)
        print(context.formatter.formatCommandResult(.directedPresenceSent(jid: jidString)))
    } catch {
        print(context.formatter.formatError(error))
    }
}
