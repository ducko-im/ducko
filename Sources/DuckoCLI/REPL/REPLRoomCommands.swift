import DuckoCore
import DuckoXMPP
import Foundation

func handleJoinREPLCommand(_ arguments: String, context: REPLContext) async -> RoomSelectionChange {
    guard !arguments.isEmpty else {
        print(context.formatter.formatUsageError("Usage: /join <room-jid> [nickname]"))
        return .unchanged
    }
    let parts = arguments.split(separator: " ", maxSplits: 1)
    let roomJID = String(parts[0])
    let nick = parts.count > 1 ? String(parts[1]) : context.accountJID.localPart ?? context.accountJID.description
    guard let room = await joinREPLRoom(roomJID, nickname: nick, context: context) else { return .unchanged }
    let isNewlyCreated = await MainActor.run { context.environment.chatService.isRoomNewlyCreated(jidString: room, accountID: context.accountID) }
    if isNewlyCreated {
        printToStandardError("Room created and locked — run /config submit-default to open it, or /config to customize.")
    }
    return .select(room)
}

/// Joins a room again under the stored nickname, as `REPLRooms.rejoinTarget` picks it.
func handleRejoinREPLCommand(_ arguments: String, context: REPLContext, rooms: REPLRooms) async -> RoomSelectionChange {
    guard let roomJID = rooms.rejoinTarget(arguments) else {
        print(context.formatter.formatUsageError("Usage: /rejoin [room]"))
        return .unchanged
    }
    guard let room = await joinREPLRoom(roomJID, nickname: nil, context: context) else { return .unchanged }
    return .select(room)
}

/// Joins the room as the app's Join does, and returns the room's address as the services spell it, or nil when the join
/// did not work. The room's refusal is printed by its event line, so only other failures print here. A failed bookmark
/// update prints on its own line.
private func joinREPLRoom(_ roomJID: String, nickname: String?, context: REPLContext) async -> String? {
    do {
        let room = try parseREPLRoom(roomJID)
        let outcome = try await context.environment.joinRoom(room, nickname: nickname, password: nil, accountID: context.accountID, timeout: .seconds(15))
        printBookmarkError(of: outcome, context: context)
        return room.description
    } catch ChatService.ChatServiceError.roomJoinRefused {
        return nil
    } catch {
        print(context.formatter.formatError(error))
        return nil
    }
}

func handleLeaveREPLCommand(_ arguments: String, context: REPLContext, currentRoom: String?) async -> RoomSelectionChange {
    guard let roomJID = targetRoom(arguments, currentRoom: currentRoom, context: context) else { return .unchanged }
    do {
        let room = try parseREPLRoom(roomJID)
        let outcome = try await context.environment.leaveRoom(room, accountID: context.accountID)
        print(context.formatter.formatCommandResult(.roomLeft(room: room.description)))
        printBookmarkError(of: outcome, context: context)
        return .left(room.description)
    } catch {
        print(context.formatter.formatError(error))
        return .unchanged
    }
}

/// Parses `/remove-room`'s arguments: the room, then `keep-history` or `delete-history`. Nil without both.
func parseRemoveRoomArguments(_ arguments: String) -> (room: String, includeHistory: Bool)? {
    let parts = arguments.split(separator: " ")
    guard parts.count == 2 else { return nil }
    switch parts[1] {
    case "keep-history": return (String(parts[0]), false)
    case "delete-history": return (String(parts[0]), true)
    default: return nil
    }
}

func handleRemoveRoomREPLCommand(_ arguments: String, context: REPLContext) async -> RoomSelectionChange {
    guard let (roomJID, includeHistory) = parseRemoveRoomArguments(arguments) else {
        print(context.formatter.formatUsageError("Usage: /remove-room <room> keep-history|delete-history"))
        return .unchanged
    }
    do {
        let room = try parseREPLRoom(roomJID)
        let outcome = try await context.environment.removeRoomFromList(room, accountID: context.accountID, includeHistory: includeHistory)
        print(context.formatter.formatCommandResult(.roomRemoved(room: room.description, historyDeleted: includeHistory)))
        printBookmarkError(of: outcome, context: context)
        return .removed(room.description)
    } catch {
        print(context.formatter.formatError(error))
        return .unchanged
    }
}

private func parseREPLRoom(_ roomJID: String) throws -> BareJID {
    guard let room = BareJID.parse(roomJID) else { throw CLIError.invalidJID(roomJID) }
    return room
}

/// A bookmark update that failed after a room action is reported on its own, and the action still counts as done.
private func printBookmarkError(of outcome: RoomActionOutcome, context: REPLContext) {
    if let bookmarkError = outcome.bookmarkError {
        print(context.formatter.formatError(bookmarkError))
    }
}

func handleMembersREPLCommand(_ arguments: String, context: REPLContext, currentRoom: String?) async {
    guard let roomJID = targetRoom(arguments, currentRoom: currentRoom, context: context) else { return }
    await printRoomMembers(jidString: roomJID, accountID: context.accountID, environment: context.environment, formatter: context.formatter)
}

func handleTopicREPLCommand(_ arguments: String, context: REPLContext, currentRoom: String?) async {
    if arguments.isEmpty {
        // Only a pushed subject is cached; there is no fetch-on-demand API, so confirm the current room instead.
        guard let roomJID = requireCurrentRoom(currentRoom, context: context) else { return }
        print(context.formatter.formatCommandResult(.currentRoom(room: roomJID)))
        return
    }
    guard let (roomJID, subject) = parseTopicArgs(arguments, currentRoom: currentRoom) else {
        print(context.formatter.formatError(CLIError.noRoomSpecified))
        return
    }
    do {
        try await context.environment.chatService.setRoomSubject(jidString: roomJID, subject: subject, accountID: context.accountID)
    } catch {
        print(context.formatter.formatError(error))
    }
}

func handleNickREPLCommand(_ arguments: String, context: REPLContext, currentRoom: String?) async {
    guard !arguments.isEmpty else {
        print(context.formatter.formatUsageError("Usage: /nick <new-nickname>"))
        return
    }
    guard let roomJID = requireCurrentRoom(currentRoom, context: context) else { return }
    do {
        try await context.environment.chatService.changeRoomNickname(jidString: roomJID, newNickname: arguments, accountID: context.accountID)
    } catch {
        print(context.formatter.formatError(error))
    }
}

func handleDestroyREPLCommand(_ arguments: String, context: REPLContext, currentRoom: String?) async -> RoomSelectionChange {
    guard let roomJID = requireCurrentRoom(currentRoom, context: context) else { return .unchanged }
    do {
        try await context.environment.chatService.destroyRoom(
            jidString: roomJID,
            reason: arguments.isEmpty ? nil : arguments,
            accountID: context.accountID
        )
        print(context.formatter.formatCommandResult(.roomDestroyed(room: roomJID)))
        return .clear
    } catch {
        print(context.formatter.formatError(error))
        return .unchanged
    }
}

func handleVoiceREPLCommand(_ arguments: String, context: REPLContext, currentRoom: String?) async {
    let usage = "Usage: /voice grant|revoke <nickname>"
    let parts = arguments.split(separator: " ", maxSplits: 1)
    guard parts.count == 2 else {
        print(context.formatter.formatUsageError(usage))
        return
    }
    let action = String(parts[0])
    let nickname = String(parts[1])
    guard let roomJID = requireCurrentRoom(currentRoom, context: context) else { return }
    do {
        switch action {
        case "grant":
            try await context.environment.chatService.grantVoice(nickname: nickname, inRoomJIDString: roomJID, accountID: context.accountID)
            print(context.formatter.formatCommandResult(.voiceChanged(nickname: nickname, granted: true)))
        case "revoke":
            try await context.environment.chatService.revokeVoice(nickname: nickname, inRoomJIDString: roomJID, accountID: context.accountID)
            print(context.formatter.formatCommandResult(.voiceChanged(nickname: nickname, granted: false)))
        default:
            print(context.formatter.formatUsageError(usage))
        }
    } catch {
        print(context.formatter.formatError(error))
    }
}

func handleKickREPLCommand(_ arguments: String, context: REPLContext, currentRoom: String?) async {
    guard !arguments.isEmpty else {
        print(context.formatter.formatUsageError("Usage: /kick <nickname> [reason]  (quote nicknames with spaces: /kick \"Alice Smith\" reason)"))
        return
    }
    guard let roomJID = requireCurrentRoom(currentRoom, context: context) else { return }
    do {
        let parsed = try parseNicknameArgument(arguments)
        try await context.environment.chatService.kickOccupant(
            nickname: parsed.nickname,
            fromRoomJIDString: roomJID,
            reason: parsed.trailingArgument,
            accountID: context.accountID
        )
        print(context.formatter.formatCommandResult(.kicked(nickname: parsed.nickname, room: roomJID)))
    } catch {
        print(context.formatter.formatError(error))
    }
}

func handleAffiliationsREPLCommand(_ arguments: String, context: REPLContext, currentRoom: String?) async {
    guard let roomJID = requireCurrentRoom(currentRoom, context: context) else { return }
    let affiliation = arguments.isEmpty ? RoomAffiliation.member : RoomAffiliation(rawValue: arguments)
    guard let affiliation, affiliation != RoomAffiliation.none else {
        print(context.formatter.formatUsageError("Usage: /affiliations [member|admin|owner|outcast]"))
        return
    }
    do {
        let items = try await context.environment.chatService.getAffiliationList(
            affiliation: affiliation,
            inRoomJIDString: roomJID,
            accountID: context.accountID
        )
        if items.isEmpty {
            print(context.formatter.formatEmptyResult(.affiliations(affiliation, room: roomJID)))
        } else {
            print(context.formatter.formatAffiliationGroupHeader(affiliation, count: items.count))
            for item in items {
                print(context.formatter.formatAffiliation(item))
            }
        }
    } catch {
        print(context.formatter.formatError(error))
    }
}

func handleConfigREPLCommand(_ arguments: String, context: REPLContext, currentRoom: String?) async {
    guard let roomJID = requireCurrentRoom(currentRoom, context: context) else { return }
    switch arguments {
    case "":
        do {
            let form = try await context.environment.chatService.getRoomConfig(jidString: roomJID, accountID: context.accountID)
            if form.fields.contains(where: \.isDisplayed) {
                print(context.formatter.formatDataForm(form))
            } else {
                print(context.formatter.formatEmptyResult(.roomConfig(room: roomJID)))
            }
        } catch {
            print(context.formatter.formatError(error))
        }
    case "submit-default":
        do {
            try await context.environment.chatService.submitRoomConfig(jidString: roomJID, fields: [], accountID: context.accountID)
            print(context.formatter.formatCommandResult(.roomConfigSubmitted(room: roomJID)))
        } catch {
            print(context.formatter.formatError(error))
        }
    default:
        print(context.formatter.formatUsageError("Usage: /config [submit-default]"))
    }
}

func handleModerateREPLCommand(_ arguments: String, context: REPLContext, currentRoom: String?) async {
    guard let roomJID = requireCurrentRoom(currentRoom, context: context) else { return }
    guard let bareJID = BareJID.parse(roomJID) else {
        print(context.formatter.formatError(CLIError.invalidJID(roomJID)))
        return
    }
    do {
        try await context.environment.chatService.loadConversations(for: context.accountID)
        let conversations = await MainActor.run { context.environment.chatService.openConversations }
        guard let room = conversations.first(where: { $0.jid == bareJID && $0.accountID == context.accountID && $0.type == .groupchat }) else {
            throw CLIError.noConversation(roomJID)
        }
        let messages = try await context.environment.chatService.fetchMessageHistory(for: room.id, before: nil, limit: 20)
        guard let target = messages.last(where: { !$0.isRetracted && !$0.isOutgoing && $0.serverID != nil }),
              let serverID = target.serverID
        else {
            print(context.formatter.formatEmptyResult(.moderatableMessage))
            return
        }
        try await context.environment.chatService.moderateMessage(
            serverID: serverID, in: room,
            reason: arguments.isEmpty ? nil : arguments, accountID: context.accountID
        )
        print(context.formatter.formatCommandResult(.moderated(serverID: serverID)))
    } catch {
        print(context.formatter.formatError(error))
    }
}

func handleRoomsREPLCommand(_ arguments: String, context: REPLContext) async {
    do {
        let serviceJID = try await resolveMUCService(arguments.isEmpty ? nil : arguments, environment: context.environment, accountID: context.accountID)
        let rooms = try await context.environment.chatService.discoverRooms(on: serviceJID, accountID: context.accountID)
        printDiscoveredRooms(rooms, formatter: context.formatter)
    } catch {
        print(context.formatter.formatError(error))
    }
}

func handlePMREPLCommand(_ arguments: String, context: REPLContext, currentRoom: String?) async {
    let usage = "Usage: /pm <nickname> <message>  (quote nicknames with spaces: /pm \"Alice Smith\" hello)"
    guard !arguments.isEmpty else {
        print(context.formatter.formatUsageError(usage))
        return
    }
    guard let roomJID = requireCurrentRoom(currentRoom, context: context) else { return }
    do {
        let parsed = try parseNicknameArgument(arguments)
        guard let body = parsed.trailingArgument else {
            print(context.formatter.formatUsageError(usage))
            return
        }
        let privateChat = try await context.environment.chatService.openMUCPMConversation(
            roomJIDString: roomJID, nickname: parsed.nickname, accountID: context.accountID
        )
        try await context.environment.chatService.sendMessage(body, in: privateChat, accountID: context.accountID)
        print(context.formatter.formatCommandResult(.privateMessageSent(nickname: parsed.nickname)))
    } catch {
        print(context.formatter.formatError(error))
    }
}

/// The explicit room argument when given, otherwise the current room; reports when neither exists.
private func targetRoom(_ argument: String, currentRoom: String?, context: REPLContext) -> String? {
    argument.isEmpty ? requireCurrentRoom(currentRoom, context: context) : argument
}

private func requireCurrentRoom(_ currentRoom: String?, context: REPLContext) -> String? {
    if currentRoom == nil {
        print(context.formatter.formatError(CLIError.noRoomSpecified))
    }
    return currentRoom
}
