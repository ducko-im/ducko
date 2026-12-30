import DuckoCore
import DuckoXMPP
import Foundation

func runREPL(formatter: any CLIFormatter, environment: AppEnvironment, accountID: UUID, accountJID: BareJID) async {
    let context = REPLContext(formatter: formatter, environment: environment, accountID: accountID, accountJID: accountJID)
    var rooms = REPLRooms(current: nil, lastLeft: nil)

    while let line = readLine() {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { continue }

        let command = REPLCommand(trimmed)
        guard let kind = command.kind else {
            print(context.formatter.formatUsageError("Unknown command: \(trimmed). Type 'help' for commands."))
            continue
        }
        let arguments = command.arguments.trimmingCharacters(in: .whitespaces)
        let change = await dispatchREPLCommand(kind, arguments: arguments, context: context, rooms: rooms)
        rooms = rooms.applying(change)
    }

    await quitSession(in: context.environment, accountID: context.accountID, currentRoom: rooms.current)
}

/// Ends an interactive session: leaves the room it is in, disconnects and exits.
func quitSession(in environment: AppEnvironment, accountID: UUID, currentRoom: String?) async -> Never {
    if let currentRoom {
        try? await environment.chatService.leaveRoom(jidString: currentRoom, accountID: accountID, forget: false)
    }
    await environment.accountService.disconnect(accountID: accountID)
    // The messages that arrived last can still wait to be stored. So can the end of each transfer the disconnect cut off.
    await environment.shutdown(within: .seconds(3))
    Foundation.exit(0)
}

/// The REPL's current room, and the room the last `/leave` or `/destroy keep-history` left, which a bare
/// `/rejoin` falls back to.
struct REPLRooms: Equatable {
    let current: String?
    let lastLeft: String?

    /// The room a `/rejoin` with `arguments` joins: the argument, else the current room, else the last-left one.
    func rejoinTarget(_ arguments: String) -> String? {
        arguments.isEmpty ? current ?? lastLeft : arguments
    }

    /// The rooms after a command made `change`. A removed room is no room to rejoin.
    func applying(_ change: RoomSelectionChange) -> REPLRooms {
        switch change {
        case let .left(room): REPLRooms(current: change.applying(to: current), lastLeft: room)
        case let .removed(room): REPLRooms(current: change.applying(to: current), lastLeft: lastLeft == room ? nil : lastLeft)
        case .unchanged, .select: REPLRooms(current: change.applying(to: current), lastLeft: lastLeft)
        }
    }
}

struct REPLContext {
    let formatter: any CLIFormatter
    let environment: AppEnvironment
    let accountID: UUID
    let accountJID: BareJID
}

/// Handlers that can change the current room report the change.
private func dispatchREPLCommand(
    _ kind: REPLCommand.Kind, arguments: String, context: REPLContext, rooms: REPLRooms
) async -> RoomSelectionChange {
    switch kind {
    case .send: await handleSendCommand(arguments, context: context)
    case .roster: await handleRosterCommand(context: context)
    case .status: await handleStatusCommand(arguments, context: context)
    case .who: await handleWhoCommand(context: context)
    case .add: await handleAddCommand(arguments, context: context)
    case .remove: await handleRemoveCommand(arguments, context: context)
    case .rename: await handleContactEditREPLCommand(arguments, command: .rename, context: context)
    case .group: await handleContactEditREPLCommand(arguments, command: .group, context: context)
    case .groupAdd: await handleContactEditREPLCommand(arguments, command: .groupAdd, context: context)
    case .groupRemove: await handleContactEditREPLCommand(arguments, command: .groupRemove, context: context)
    case .history: await handleHistoryCommand(arguments, context: context)
    case .profile: await handleProfileREPLCommand(context: context)
    case .reply: await handleReplyREPLCommand(arguments, context: context)
    case .react: await handleReactREPLCommand(arguments, context: context)
    case .retract: await handleRetractREPLCommand(arguments, context: context)
    case .edit: await handleEditREPLCommand(arguments, context: context)
    case .search: await handleSearchREPLCommand(arguments, context: context)
    case .searchAll: await handleSearchAllREPLCommand(arguments, context: context)
    case .approve, .deny: await handleSubscriptionRequestREPLCommand(arguments, context: context, denying: kind == .deny)
    case .shareStatus: await handleShareStatusREPLCommand(arguments, context: context)
    case .askToSee: await handleAskToSeeREPLCommand(arguments, context: context)
    case .block, .unblock: await handleBlockREPLCommand(arguments, context: context, unblocking: kind == .unblock)
    case .blocklist: await handleBlockListREPLCommand(context: context)
    case .directedPresence: await handleDirectedPresenceREPLCommand(arguments, context: context)
    case .unregisterAccount: await handleUnregisterAccountREPLCommand(context: context)
    case .checkRegistration, .submitRegistration: await handleRegistrationREPLCommand(arguments, context: context, submitting: kind == .submitRegistration)
    case .changePassword: await handleChangePasswordREPLCommand(context: context)
    case .join, .leave, .rejoin, .removeRoom, .members, .topic, .nick, .destroy, .invite, .voice, .kick, .pm, .affiliations, .affiliate, .config, .moderate:
        return await dispatchRoomREPLCommand(kind, arguments: arguments, context: context, rooms: rooms)
    case .sendfile, .senddirect: await handleSendFileREPLCommand(arguments, context: context, currentRoom: rooms.current, directly: kind == .senddirect)
    case .accept, .decline: await handleOfferREPLCommand(arguments, context: context, declining: kind == .decline)
    case .cancel: await handleCancelREPLCommand(arguments, context: context)
    case .retry: await handleRetryREPLCommand(arguments, context: context)
    case .transfers: await handleTransfersREPLCommand(context: context)
    case .savefile: await handleSaveFileREPLCommand(arguments, context: context)
    case .calls, .declineCall: await handleCallREPLCommand(arguments, context: context, declining: kind == .declineCall)
    case .rooms: await handleRoomsREPLCommand(arguments, context: context)
    case .avatar: await handleAvatarREPLCommand(arguments, context: context)
    case .connectionInfo: await handleConnectionInfoREPLCommand(context: context)
    case .encrypt: await handleEncryptREPLCommand(arguments, context: context)
    case .pin: await handlePinREPLCommand(arguments, context: context)
    case .mute: await handleMuteREPLCommand(arguments, context: context)
    case .pins: await handlePinsREPLCommand(context: context)
    case .omemoDevices, .omemoTrust, .omemoUntrust, .omemoVerify, .omemoReset, .omemoSetup: await dispatchOMEMOREPLCommand(kind, arguments: arguments, context: context)
    case .pref: await handlePrefREPLCommand(arguments, context: context)
    case .help: print(context.formatter.formatHelp(REPLCommand.help))
    case .quit: await quitSession(in: context.environment, accountID: context.accountID, currentRoom: rooms.current)
    }
    return .unchanged
}

/// The room commands, which can act on the current room or change it. `dispatchREPLCommand` routes only these here.
private func dispatchRoomREPLCommand(
    _ kind: REPLCommand.Kind, arguments: String, context: REPLContext, rooms: REPLRooms
) async -> RoomSelectionChange {
    let currentRoom = rooms.current
    switch kind {
    case .join: return await handleJoinREPLCommand(arguments, context: context)
    case .leave: return await handleLeaveREPLCommand(arguments, context: context, currentRoom: currentRoom)
    case .rejoin: return await handleRejoinREPLCommand(arguments, context: context, rooms: rooms)
    case .removeRoom: return await handleRemoveRoomREPLCommand(arguments, context: context)
    case .members: await handleMembersREPLCommand(arguments, context: context, currentRoom: currentRoom)
    case .topic: await handleTopicREPLCommand(arguments, context: context, currentRoom: currentRoom)
    case .nick: await handleNickREPLCommand(arguments, context: context, currentRoom: currentRoom)
    case .destroy: return await handleDestroyREPLCommand(arguments, context: context, currentRoom: currentRoom)
    case .invite: await handleInviteREPLCommand(arguments, context: context, currentRoom: currentRoom)
    case .voice: await handleVoiceREPLCommand(arguments, context: context, currentRoom: currentRoom)
    case .kick: await handleKickREPLCommand(arguments, context: context, currentRoom: currentRoom)
    case .pm: await handlePMREPLCommand(arguments, context: context, currentRoom: currentRoom)
    case .affiliations: await handleAffiliationsREPLCommand(arguments, context: context, currentRoom: currentRoom)
    case .affiliate: await handleAffiliateREPLCommand(arguments, context: context, currentRoom: currentRoom)
    case .config: await handleConfigREPLCommand(arguments, context: context, currentRoom: currentRoom)
    case .moderate: await handleModerateREPLCommand(arguments, context: context, currentRoom: currentRoom)
    case .send, .roster, .status, .who, .add, .remove, .group, .groupAdd, .groupRemove, .rename, .history, .profile, .reply, .react, .retract, .edit, .search, .searchAll, .approve, .deny, .shareStatus, .askToSee, .block, .unblock, .blocklist, .directedPresence, .unregisterAccount, .checkRegistration, .submitRegistration, .changePassword, .sendfile, .senddirect, .accept, .decline, .cancel, .retry, .transfers, .savefile, .calls, .declineCall, .rooms, .avatar, .connectionInfo, .encrypt, .pin, .mute, .pins, .omemoDevices, .omemoTrust, .omemoUntrust, .omemoVerify, .omemoReset, .omemoSetup, .pref, .help, .quit: break
    }
    return .unchanged
}

/// The OMEMO commands. `dispatchREPLCommand` routes only these here.
private func dispatchOMEMOREPLCommand(_ kind: REPLCommand.Kind, arguments: String, context: REPLContext) async {
    switch kind {
    case .omemoDevices: await handleOMEMODevicesREPLCommand(arguments, context: context)
    case .omemoTrust, .omemoUntrust: await handleOMEMOTrustREPLCommand(arguments, context: context, untrusting: kind == .omemoUntrust)
    case .omemoVerify: await handleOMEMOVerifyREPLCommand(arguments, context: context)
    case .omemoReset: await handleOMEMOResetREPLCommand(arguments, context: context)
    case .omemoSetup: await handleOMEMOSetupREPLCommand(context: context)
    case .send, .roster, .status, .who, .add, .remove, .group, .groupAdd, .groupRemove, .rename, .history, .profile, .reply, .react, .retract, .edit, .search, .searchAll, .approve, .deny, .shareStatus, .askToSee, .block, .unblock, .blocklist, .directedPresence, .unregisterAccount, .checkRegistration, .submitRegistration, .changePassword, .join, .leave, .rejoin, .removeRoom, .members, .topic, .nick, .destroy, .invite, .voice, .kick, .pm, .affiliations, .affiliate, .config, .moderate, .sendfile, .senddirect, .accept, .decline, .cancel, .retry, .transfers, .savefile, .calls, .declineCall, .rooms, .avatar, .connectionInfo, .encrypt, .pin, .mute, .pins, .pref, .help, .quit: break
    }
}
