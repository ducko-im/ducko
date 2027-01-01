import DuckoCore
import DuckoXMPP
import Foundation

func handleJoinREPLCommand(_ arguments: String, context: REPLContext) async -> RoomSelectionChange {
    guard !arguments.isEmpty else {
        print(context.formatter.formatUsageError("Usage: /join <room-jid> [nickname]"))
        return .unchanged
    }
    let parts = arguments.split(separator: " ", maxSplits: 1)
    let address: AddressArgument
    do {
        address = try AddressArgument(String(parts[0]))
    } catch {
        print(context.formatter.formatError(error))
        return .unchanged
    }
    let nick = parts.count > 1 ? String(parts[1]) : context.accountJID.localPart ?? context.accountJID.description
    guard let room = await joinREPLRoom(address.bareJID, nickname: nick, password: address.password, context: context) else { return .unchanged }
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
    let address: BareJID
    do {
        address = try parseREPLRoom(roomJID)
        try await requireNotDestroyed(address, context: context)
    } catch {
        print(context.formatter.formatError(error))
        return .unchanged
    }
    guard let room = await joinREPLRoom(address, nickname: nil, password: nil, context: context) else { return .unchanged }
    return .select(room)
}

/// Throws when the stored room is marked destroyed, since joining its address creates a new room there.
func requireNotDestroyed(_ room: BareJID, context: REPLContext) async throws {
    if let destruction = try await context.environment.chatService.storedDestruction(of: room, accountID: context.accountID) {
        throw CLIError.roomDestroyed(room.description, destruction)
    }
}

/// Joins the room as the app's Join does, and returns the room's address as the services spell it, or nil when the join
/// did not work. The room's refusal is printed by its event line, so only other failures print here. A failed bookmark
/// update prints on its own line.
private func joinREPLRoom(_ room: BareJID, nickname: String?, password: RedactedText?, context: REPLContext) async -> String? {
    do {
        let outcome = try await context.environment.joinRoom(
            room, nickname: nickname, password: password?.text, accountID: context.accountID, timeout: .seconds(15)
        )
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
    guard parts.count == 2, let includeHistory = parseHistoryChoice(parts[1]) else { return nil }
    return (String(parts[0]), includeHistory)
}

/// Whether the choice deletes the history, or nil for any word but `keep-history` and `delete-history`.
private func parseHistoryChoice(_ word: some StringProtocol) -> Bool? {
    switch String(word) {
    case "keep-history": false
    case "delete-history": true
    default: nil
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

/// Parses `/destroy`'s arguments: `keep-history` or `delete-history`, then an optional reason. Nil without the first.
func parseDestroyRoomArguments(_ arguments: String) -> (includeHistory: Bool, reason: String?)? {
    guard let (choice, reason) = splitFirstWord(arguments), let includeHistory = parseHistoryChoice(choice) else { return nil }
    return (includeHistory, reason)
}

func handleDestroyREPLCommand(_ arguments: String, context: REPLContext, currentRoom: String?) async -> RoomSelectionChange {
    guard let (includeHistory, reason) = parseDestroyRoomArguments(arguments) else {
        print(context.formatter.formatUsageError("Usage: /destroy keep-history|delete-history [reason]"))
        return .unchanged
    }
    guard let roomJID = requireCurrentRoom(currentRoom, context: context) else { return .unchanged }
    do {
        let outcome = try await context.environment.destroyRoom(
            jidString: roomJID, reason: reason, accountID: context.accountID, includeHistory: includeHistory
        )
        for line in destroyedRoomLines(outcome, room: roomJID, includeHistory: includeHistory, formatter: context.formatter) {
            print(line)
        }
        return .destroyed(roomJID, includeHistory: includeHistory)
    } catch {
        print(context.formatter.formatError(error))
        return .unchanged
    }
}

/// What `/destroy` prints once the room is destroyed: the result, then each error of what failed after it. The result
/// says that the history was deleted only when it was asked for and worked.
func destroyedRoomLines(_ outcome: RoomActionOutcome, room: String, includeHistory: Bool, formatter: any CLIFormatter) -> [String] {
    let historyDeleted = includeHistory && outcome.historyError == nil
    return [formatter.formatCommandResult(.roomDestroyed(room: room, historyDeleted: historyDeleted))]
        + [outcome.bookmarkError, outcome.historyError].compactMap(\.self).map(formatter.formatError)
}

/// Parses `/invite`'s arguments: the address and an optional message. Nil without an address. An address that is not a
/// user's bare JID throws.
func parseInviteArguments(_ arguments: String) throws -> (invitee: BareJID, message: String?)? {
    guard let (address, message) = splitFirstWord(arguments) else { return nil }
    guard let invitee = BareJID.parse(address), invitee.localPart != nil else { throw CLIError.invalidJID(address) }
    return (invitee, message)
}

/// The first word and the trimmed text after it, if any. Nil without a word.
private func splitFirstWord(_ arguments: String) -> (word: String, rest: String?)? {
    let parts = arguments.split(maxSplits: 1, whereSeparator: \.isWhitespace)
    guard let word = parts.first else { return nil }
    let rest = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
    return (String(word), rest.isEmpty ? nil : rest)
}

func handleInviteREPLCommand(_ arguments: String, context: REPLContext, currentRoom: String?) async {
    do {
        guard let (invitee, message) = try parseInviteArguments(arguments) else {
            print(context.formatter.formatUsageError("Usage: /invite <jid> [message]"))
            return
        }
        guard let roomJID = requireCurrentRoom(currentRoom, context: context) else { return }
        try await context.environment.chatService.inviteUser(
            jidString: invitee.description, toRoomJIDString: roomJID, reason: message, accountID: context.accountID
        )
        print(context.formatter.formatCommandResult(.roomInvited(jid: invitee.description, room: roomJID)))
    } catch {
        print(context.formatter.formatError(error))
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
    for line in await affiliationsREPLLines(arguments, roomJID: roomJID, context: context) {
        print(line)
    }
}

/// What `/affiliations [member|admin|owner|banned]` prints for `roomJID`. Without an argument it lists everyone with an
/// affiliation, grouped by affiliation. It leaves out the lists the room refuses to show and names them in a note after
/// the rest, or prints only the note when the room refuses every list. Any other failure to fetch a list prints only
/// the error.
@MainActor
func affiliationsREPLLines(_ arguments: String, roomJID: String, context: REPLContext) async -> [String] {
    let formatter = context.formatter
    let chatService = context.environment.chatService
    do {
        guard !arguments.isEmpty else {
            let listing = try await chatService.getVisibleAffiliations(inRoomJIDString: roomJID, accountID: context.accountID)
            let lines = affiliationListLines(listing.items, empty: .allAffiliations(room: roomJID), formatter: formatter)
            guard !listing.refused.isEmpty else { return lines }
            let note = formatter.formatRefusedAffiliationLists(listing.refused, room: roomJID)
            return listing.isEveryListRefused ? [note] : lines + [note]
        }
        guard let affiliation = parseAffiliationName(arguments), affiliation != .none else {
            return [formatter.formatUsageError("Usage: /affiliations [member|admin|owner|banned]")]
        }
        let items = try await chatService.getAffiliationList(affiliation: affiliation, inRoomJIDString: roomJID, accountID: context.accountID)
        return affiliationListLines(items, empty: .affiliations(affiliation, room: roomJID), formatter: formatter)
    } catch {
        return [formatter.formatError(error)]
    }
}

/// A header and its entries for each affiliation in `items`, ordered by rank, with each affiliation's entries in the
/// order given, or `empty` when there are none.
func affiliationListLines(_ items: [RoomAffiliationItem], empty: CLIEmptyResult, formatter: any CLIFormatter) -> [String] {
    guard !items.isEmpty else { return [formatter.formatEmptyResult(empty)] }
    return Dictionary(grouping: items, by: \.affiliation)
        .sorted { $0.key.sortPriority < $1.key.sortPriority }
        .flatMap { affiliation, group in
            [formatter.formatAffiliationGroupHeader(affiliation, count: group.count)] + group.map(formatter.formatAffiliation)
        }
}

/// An affiliation as `/affiliate` and `/affiliations` take it: its name, `banned` for outcast, or `remove` for none.
func parseAffiliationName(_ name: some StringProtocol) -> RoomAffiliation? {
    switch String(name) {
    case "banned": .outcast
    case "remove": RoomAffiliation.none
    case let other: RoomAffiliation(rawValue: other)
    }
}

/// What `/affiliate` sets: whose affiliation, to what, and in which room, when one is named.
struct AffiliateArguments {
    /// The address in canonical form.
    let jid: String
    let affiliation: RoomAffiliation
    let room: String?
}

/// Parses `/affiliate`'s arguments: an address, an affiliation, and an optional room. Nil unless there are two or three
/// words and the second names an affiliation. Otherwise an address that is not a bare JID throws.
func parseAffiliateArguments(_ arguments: String) throws -> AffiliateArguments? {
    let parts = arguments.split(separator: " ")
    guard (2 ... 3).contains(parts.count), let affiliation = parseAffiliationName(parts[1]) else { return nil }
    guard let jid = JIDValidation.normalizedBareJID(String(parts[0])) else { throw CLIError.invalidJID(String(parts[0])) }
    return AffiliateArguments(jid: jid, affiliation: affiliation, room: parts.count == 3 ? String(parts[2]) : nil)
}

func handleAffiliateREPLCommand(_ arguments: String, context: REPLContext, currentRoom: String?) async {
    do {
        guard let parsed = try parseAffiliateArguments(arguments) else {
            print(context.formatter.formatUsageError("Usage: /affiliate <jid> owner|admin|member|banned|none [room]"))
            return
        }
        guard let roomJID = parsed.room ?? requireCurrentRoom(currentRoom, context: context) else { return }
        try await context.environment.chatService.setAffiliation(
            jidString: parsed.jid, inRoomJIDString: roomJID, to: parsed.affiliation, accountID: context.accountID
        )
        print(context.formatter.formatCommandResult(.affiliationSet(room: roomJID, jid: parsed.jid, affiliation: parsed.affiliation)))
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
