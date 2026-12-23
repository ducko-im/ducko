import DuckoCore
import DuckoXMPP
import Foundation

func handlePinREPLCommand(_ arguments: String, context: REPLContext) async {
    for line in await pinREPLLines(arguments, context: context) {
        print(line)
    }
}

func handleMuteREPLCommand(_ arguments: String, context: REPLContext) async {
    for line in await muteREPLLines(arguments, context: context) {
        print(line)
    }
}

func handlePinsREPLCommand(context: REPLContext) async {
    for line in await pinsREPLLines(context: context) {
        print(line)
    }
}

/// What `/pin <jid> on|off|up|down` prints. On and off pin or unpin the chat `toggledChat` picks, creating it when
/// there is none. Up and down move a pin one place among the ones `/pins` lists.
@MainActor
func pinREPLLines(_ arguments: String, context: REPLContext) async -> [String] {
    let usage = context.formatter.formatUsageError("Usage: /pin <jid> on|off|up|down")
    let parts = arguments.split(separator: " ")
    guard parts.count == 2 else { return [usage] }
    let jidString = String(parts[0])
    let chatService = context.environment.chatService
    do {
        switch parts[1].lowercased() {
        case "on", "off":
            let pinned = parts[1].lowercased() == "on"
            let conversation = try await toggledChat(jidString, context: context)
            try await chatService.setPinned(pinned, conversationID: conversation.id, accountID: context.accountID)
            return [context.formatter.formatCommandResult(.pinned(jid: jidString, pinned: pinned))]
        case let keyword:
            guard let direction = CLICommandResult.PinMoveDirection(rawValue: keyword) else { return [usage] }
            return try await movePinLines(jidString, direction: direction, context: context)
        }
    } catch {
        return [context.formatter.formatError(error)]
    }
}

private func movePinLines(_ jidString: String, direction: CLICommandResult.PinMoveDirection, context: REPLContext) async throws -> [String] {
    guard let jid = BareJID.parse(jidString) else { throw CLIError.invalidJID(jidString) }
    let (pins, contacts) = try await listablePins(context: context)
    // As for `/pin on|off`, a contact's address means their chat alone, not a room at the same address.
    let isContact = contacts[jid] != nil
    guard let index = pins.firstIndex(where: { $0.jid == jid && (!isContact || $0.isDirectChat) }) else {
        return [context.formatter.formatUsageError("\(jidString) is not pinned.")]
    }
    let neighbor = direction == .up ? index - 1 : index + 1
    guard pins.indices.contains(neighbor) else {
        return [context.formatter.formatUsageError("\(jidString) is already \(direction == .up ? "first" : "last").")]
    }
    var order = pins.map(\.id)
    order.swapAt(index, neighbor)
    try await context.environment.chatService.reorderPinned(visibleOrder: order)
    return [context.formatter.formatCommandResult(.pinMoved(jid: jidString, direction: direction))]
}

/// What `/mute <jid> on|off` prints. It mutes or unmutes the chat `toggledChat` picks, creating it when there is none.
@MainActor
func muteREPLLines(_ arguments: String, context: REPLContext) async -> [String] {
    let parts = arguments.split(separator: " ")
    let toggle = parts.count == 2 ? parts[1].lowercased() : ""
    guard toggle == "on" || toggle == "off" else {
        return [context.formatter.formatUsageError("Usage: /mute <jid> on|off")]
    }
    let jidString = String(parts[0])
    let muted = toggle == "on"
    let chatService = context.environment.chatService
    do {
        let conversation = try await toggledChat(jidString, context: context)
        try await chatService.setMuted(muted, conversationID: conversation.id, accountID: context.accountID)
        return [context.formatter.formatCommandResult(.muted(jid: jidString, muted: muted))]
    } catch {
        return [context.formatter.formatError(error)]
    }
}

/// What `/pins` prints: the account's pinned contacts and rooms in pin order, as the contact list shows them.
func pinsREPLLines(context: REPLContext) async -> [String] {
    do {
        let (pins, contacts) = try await listablePins(context: context)
        guard !pins.isEmpty else { return [context.formatter.formatEmptyResult(.pins(accountID: context.accountID))] }
        let presences = await MainActor.run { context.environment.presenceService.contactPresences }
        return pins.map { conversation in
            if conversation.isDirectChat, let contact = contacts[conversation.jid] {
                context.formatter.formatContactWithPresence(contact, presence: presences[contact.jid], conversation: conversation)
            } else {
                context.formatter.formatListedRoom(conversation)
            }
        }
    } catch {
        return [context.formatter.formatError(error)]
    }
}

/// The account's pins the contact list's Pinned section can show, in pin order: chats with a contact, and listed
/// rooms. A chat with someone outside the contacts and a room removed from the list keep their place but are left out.
/// Also returns the account's contacts by address.
private func listablePins(context: REPLContext) async throws -> (pins: [Conversation], contacts: [BareJID: Contact]) {
    let contacts = try await contactsByJID(context: context)
    let pins = try await context.environment.chatService.pinnedConversations().filter { conversation in
        guard conversation.accountID == context.accountID else { return false }
        return conversation.isDirectChat ? contacts[conversation.jid] != nil : conversation.isListedRoom
    }
    return (pins, contacts)
}

/// The chat `/pin` and `/mute` act on: a contact's chat with them alone, else the account's chat or room at `jidString`.
@MainActor
private func toggledChat(_ jidString: String, context: REPLContext) async throws -> Conversation {
    let chatService = context.environment.chatService
    if let jid = BareJID.parse(jidString), try await contactsByJID(context: context)[jid] != nil {
        return try await chatService.openDirectConversation(jidString: jidString, accountID: context.accountID)
    }
    return try await chatService.openConversation(jidString: jidString, accountID: context.accountID)
}

/// The account's contacts by address, once the roster has synchronized, so a session's first command sees them. While
/// the account is not connected, they are the ones stored, because a roster session starts with each attempt to
/// connect and asking for its contacts would wait for that attempt.
@MainActor
private func contactsByJID(context: REPLContext) async throws -> [BareJID: Contact] {
    let environment = context.environment
    let contacts = if environment.accountService.connectedClient(for: context.accountID) != nil {
        try await environment.rosterService.settledContacts(accountID: context.accountID)
    } else {
        try await environment.rosterService.storedContacts(for: context.accountID)
    }
    return Dictionary(contacts.map { ($0.jid, $0) }, uniquingKeysWith: { first, _ in first })
}
