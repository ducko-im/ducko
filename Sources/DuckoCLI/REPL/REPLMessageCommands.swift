import DuckoCore
import DuckoXMPP
import Foundation

func handleSendCommand(_ arguments: String, context: REPLContext) async {
    let parts = arguments.split(separator: " ", maxSplits: 1)
    guard parts.count == 2 else {
        print(context.formatter.formatUsageError("Usage: send <jid> <message>"))
        return
    }
    let messageBody = String(parts[1])
    let environment = context.environment
    let accountID = context.accountID

    let recipientJID: BareJID
    do {
        recipientJID = try AddressArgument(String(parts[0])).bareJID
    } catch {
        print(context.formatter.formatError(error))
        return
    }

    let lines = await context.heldSends.run(in: .bare(recipientJID), context: context) {
        let (isRoom, looksLikeUnjoinedRoom) = await MainActor.run {
            let joined = !environment.chatService.participants(forRoomJIDString: recipientJID.description, accountID: accountID).isEmpty
            let unjoinedRoom = !joined && environment.chatService.knownRoomDomains(accountID: accountID).contains(recipientJID.domainPart)
            return (joined, unjoinedRoom)
        }
        if isRoom {
            try await environment.chatService.sendGroupMessage(to: recipientJID, body: messageBody, accountID: accountID)
        } else {
            if looksLikeUnjoinedRoom {
                printToStandardError("Hint: send <room-jid> requires /join first; delivering as 1:1 message.")
            }
            try await environment.chatService.sendMessage(to: recipientJID, body: messageBody, accountID: accountID)
        }
        return []
    } repeated: { conversation, _ in
        try await environment.chatService.sendMessage(messageBody, in: conversation, accountID: accountID)
        return [context.formatter.formatMessage(
            ChatMessage.displayPlaceholder(fromJID: recipientJID.description, body: messageBody), accountJID: context.accountJID, liveSendState: nil
        )]
    }
    printLines(lines)
}

func printLines(_ lines: [String]) {
    for line in lines {
        print(line)
    }
}

func handleHistoryCommand(_ arguments: String, context: REPLContext) async {
    let usage = "Usage: /history <jid> [limit]"
    let parts = arguments.split(separator: " ", maxSplits: 1)
    guard let jidPart = parts.first else {
        print(context.formatter.formatUsageError(usage))
        return
    }
    let jidString = String(jidPart)
    guard let bareJID = BareJID.parse(jidString) else {
        print(context.formatter.formatError(CLIError.invalidJID(jidString)))
        return
    }

    var limit = 20
    if parts.count > 1 {
        guard let parsed = Int(parts[1]), parsed > 0 else {
            print(context.formatter.formatUsageError(usage))
            return
        }
        limit = parsed
    }

    do {
        let messages = try await fetchHistory(
            jid: bareJID, before: nil, limit: limit,
            environment: context.environment, accountID: context.accountID
        )
        let notes = try await fetchHistoryNotes(
            jid: bareJID, among: messages, before: nil,
            environment: context.environment, accountID: context.accountID
        )
        await printHistory(messages, notes: notes, environment: context.environment, formatter: context.formatter, accountJID: context.accountJID)
    } catch {
        print(context.formatter.formatError(error))
    }
}

func handleRetractREPLCommand(_ jidString: String, context: REPLContext) async {
    await printLines(retractREPLLines(jidString, context: context))
}

/// Retracts the newest recent message the user sent, and returns what `/retract` prints, also when that fails or is
/// held.
func retractREPLLines(_ jidString: String, context: REPLContext) async -> [String] {
    do {
        let conversation = try await namedConversation(jidString, context: context)
        guard let original = try await lastOutgoingMessage(in: conversation, context: context), let stanzaID = original.stanzaID else {
            return [context.formatter.formatEmptyResult(.recentMessage(.retract))]
        }
        let retract: HeldREPLSends.Send = {
            try await context.environment.chatService.retractMessage(original, in: conversation, accountID: context.accountID)
            return [context.formatter.formatCommandResult(.messageRetracted(id: stanzaID))]
        }
        return await context.heldSends.run(in: conversation.chatAddress, changing: original, context: context, send: retract) { _, stored in
            guard stored?.isRetracted != true else {
                return [context.formatter.formatCommandResult(.heldSendDropped(jid: conversation.chatAddress.description, reason: .alreadyDone))]
            }
            return try await retract()
        }
    } catch {
        return [context.formatter.formatError(error)]
    }
}

func handleEditREPLCommand(_ arguments: String, context: REPLContext) async {
    await printLines(editREPLLines(arguments, context: context))
}

/// Replaces the text of the newest recent message that can be edited, and returns what `/edit` prints, also when that
/// fails or is held.
func editREPLLines(_ arguments: String, context: REPLContext) async -> [String] {
    let parts = arguments.split(separator: " ", maxSplits: 1)
    guard parts.count == 2 else {
        return [context.formatter.formatUsageError("Usage: /edit <jid> <new-body>")]
    }
    let jidString = String(parts[0])
    let newBody = String(parts[1])
    do {
        let conversation = try await namedConversation(jidString, context: context)
        guard let original = try await recentMessages(in: conversation, context: context).last(where: \.isEditable),
              let stanzaID = original.stanzaID else {
            return [context.formatter.formatEmptyResult(.recentMessage(.edit))]
        }
        return await context.heldSends.run(in: conversation.chatAddress, changing: original, context: context, send: {
            try await context.environment.chatService.sendCorrection(of: original, newBody: newBody, in: conversation, accountID: context.accountID)
            return [context.formatter.formatCommandResult(.messageEdited(id: stanzaID))]
        })
    } catch {
        return [context.formatter.formatError(error)]
    }
}

func handleReplyREPLCommand(_ arguments: String, context: REPLContext) async {
    await printLines(replyREPLLines(arguments, context: context))
}

/// Answers the newest recent message from the other side that can be replied to, and returns what `/reply` prints, also
/// when that fails or is held.
func replyREPLLines(_ arguments: String, context: REPLContext) async -> [String] {
    let parts = arguments.split(separator: " ", maxSplits: 1)
    guard parts.count == 2 else {
        return [context.formatter.formatUsageError("Usage: /reply <jid> <message>")]
    }
    let jidString = String(parts[0])
    let body = String(parts[1])
    do {
        let conversation = try await namedConversation(jidString, context: context)
        let messages = try await recentMessages(in: conversation, context: context)
        guard let lastIncoming = messages.last(where: { !$0.isOutgoing && $0.isReplyable }) else {
            return [context.formatter.formatEmptyResult(.recentMessage(.reply))]
        }
        return await context.heldSends.run(in: conversation.chatAddress, context: context, send: {
            try await context.environment.chatService.sendMessage(body, in: conversation, replyingTo: lastIncoming, accountID: context.accountID)
            return [context.formatter.formatMessage(ChatMessage.displayPlaceholder(
                fromJID: jidString, body: body, replyToID: lastIncoming.replyReference
            ), accountJID: context.accountJID, liveSendState: nil)]
        })
    } catch {
        return [context.formatter.formatError(error)]
    }
}

func handleReactREPLCommand(_ arguments: String, context: REPLContext) async {
    await printLines(reactREPLLines(arguments, context: context))
}

/// Adds the emoji to the newest recent message that takes a reaction, from either side, or removes it there when the
/// user already has it. Returns what `/react` prints, also when that fails or is held.
@MainActor
func reactREPLLines(_ arguments: String, context: REPLContext) async -> [String] {
    let parts = arguments.split(separator: " ")
    guard parts.count == 2 else {
        return [context.formatter.formatUsageError("Usage: /react <jid> <emoji>")]
    }
    let emoji = String(parts[1])
    let chatService = context.environment.chatService
    do {
        let conversation = try await namedConversation(String(parts[0]), context: context)
        let messages = try await recentMessages(in: conversation, context: context)
        guard let message = messages.last(where: { chatService.canReact(to: $0, in: conversation, accountID: context.accountID) }),
              let replyReference = message.replyReference
        else {
            return [context.formatter.formatEmptyResult(.recentMessage(.react))]
        }
        let react = { @MainActor (acceptsUnencrypted: Bool) async throws -> [String] in
            let toggle = try await chatService.toggleReaction(
                emoji, on: message, in: conversation, acceptsUnencrypted: acceptsUnencrypted, accountID: context.accountID
            )
            return [context.formatter.formatCommandResult(.reactionToggled(
                id: replyReference, emoji: emoji, added: toggle.isOn, encryption: toggle.encryption
            ))]
        }
        let hadEmoji = message.hasOwnReaction(emoji)
        return await context.heldSends.run(in: conversation.chatAddress, changing: message, context: context, send: {
            // The result says when it went out in the clear.
            try await react(true)
        }, repeated: { conversation, stored in
            // Toggling again would undo what another device did meanwhile.
            guard stored?.hasOwnReaction(emoji) == hadEmoji else {
                return [context.formatter.formatCommandResult(.heldSendDropped(jid: conversation.chatAddress.description, reason: .alreadyDone))]
            }
            // The user chose who may read it, so one that could only go out in the clear now fails, and the user has to
            // enter `/react` again.
            return try await react(false)
        })
    } catch {
        return [context.formatter.formatError(error)]
    }
}

func handleSearchREPLCommand(_ arguments: String, context: REPLContext) async {
    let parts = arguments.split(separator: " ", maxSplits: 1)
    guard parts.count == 2 else {
        print(context.formatter.formatUsageError("Usage: /search <jid> <query>"))
        return
    }
    let jidString = String(parts[0])
    let query = String(parts[1])
    guard let bareJID = BareJID.parse(jidString) else {
        print(context.formatter.formatError(CLIError.invalidJID(jidString)))
        return
    }
    do {
        let days = try await searchHistory(
            jid: bareJID, query: query, limit: 20,
            environment: context.environment, accountID: context.accountID
        )
        await printSearchResults(days, ofAllConversations: false, environment: context.environment, formatter: context.formatter, accountJID: context.accountJID)
    } catch {
        print(context.formatter.formatError(error))
    }
}

func handleSearchAllREPLCommand(_ query: String, context: REPLContext) async {
    do {
        let days = try await searchHistory(
            jid: nil, query: query, limit: 20,
            environment: context.environment, accountID: context.accountID
        )
        await printSearchResults(days, ofAllConversations: true, environment: context.environment, formatter: context.formatter, accountJID: context.accountJID)
    } catch {
        print(context.formatter.formatError(error))
    }
}

@MainActor
func handlePrefREPLCommand(_ arguments: String, context: REPLContext) async {
    let parts = arguments.split(separator: " ", maxSplits: 1)
    let key = String(parts[0])
    let valueArg = parts.count == 2 ? String(parts[1]) : nil

    let result: CLICommandResult?
    switch key {
    case "chatstates":
        result = togglePref(name: "Chat states", key: "chatstates", value: valueArg, get: { ChatPreferences.shared.enableChatStates }, set: { ChatPreferences.shared.enableChatStates = $0 })
    case "markers":
        result = togglePref(name: "Displayed markers", key: "markers", value: valueArg, get: { ChatPreferences.shared.enableDisplayedMarkers }, set: { ChatPreferences.shared.enableDisplayedMarkers = $0 })
    case "tofu":
        result = togglePref(name: "Trust On First Use", key: "tofu", value: valueArg, get: { OMEMOPreferences.shared.trustOnFirstUse }, set: { OMEMOPreferences.shared.trustOnFirstUse = $0 })
    default:
        print(context.formatter.formatUsageError("Unknown preference: \(key). Available: chatstates, markers, tofu"))
        return
    }
    if let result {
        print(context.formatter.formatCommandResult(result))
    } else {
        print(context.formatter.formatUsageError("Usage: /pref \(key) on|off"))
    }
}

/// The preference as `value` left it, or nil when `value` is neither on nor off.
@MainActor
private func togglePref(name: String, key: String, value: String?, get: () -> Bool, set: (Bool) -> Void) -> CLICommandResult? {
    guard let value else {
        return .preference(name: name, key: key, enabled: get(), changed: false)
    }
    switch value.lowercased() {
    case "on":
        set(true)
        return .preference(name: name, key: key, enabled: true, changed: true)
    case "off":
        set(false)
        return .preference(name: name, key: key, enabled: false, changed: true)
    default:
        return nil
    }
}

func handleEncryptREPLCommand(_ arguments: String, context: REPLContext) async {
    await printLines(encryptREPLLines(arguments, context: context))
}

/// Switches the chat's encryption and returns what `/encrypt` prints. Switching it off also drops what is held there.
func encryptREPLLines(_ arguments: String, context: REPLContext) async -> [String] {
    let parts = arguments.split(separator: " ", maxSplits: 1)
    guard parts.count == 2 else {
        return [context.formatter.formatUsageError("Usage: /encrypt <jid> on|off")]
    }
    let jidString = String(parts[0])
    let toggle = String(parts[1]).lowercased()
    guard toggle == "on" || toggle == "off" else {
        return [context.formatter.formatUsageError("Usage: /encrypt <jid> on|off")]
    }
    let enabled = toggle == "on"
    do {
        let conversation = try await context.environment.chatService.openConversation(
            jidString: jidString, accountID: context.accountID
        )
        try await context.environment.chatService.setEncryptionEnabled(
            enabled, for: conversation.id, accountID: context.accountID
        )
        let line = context.formatter.formatCommandResult(.encryption(jid: jidString, enabled: enabled))
        return await enabled ? [line] : [line] + context.heldSends.dropForEncryptionOff(in: conversation.chatAddress, context: context)
    } catch {
        return [context.formatter.formatError(error)]
    }
}

func handleOMEMODevicesREPLCommand(_ arguments: String, context: REPLContext) async {
    await printLines(omemoDevicesREPLLines(arguments, context: context))
}

/// What `/omemo-devices` prints: the lines `omemo devices` prints for the one address it names.
func omemoDevicesREPLLines(_ arguments: String, context: REPLContext) async -> [String] {
    let parts = arguments.split(separator: " ")
    guard parts.count == 1 else { return [context.formatter.formatUsageError("Usage: /omemo-devices <jid>")] }
    let listing = await omemoDeviceListing(of: String(parts[0]), accountID: context.accountID, environment: context.environment)
    await context.heldSends.notePrinted(listing.devices)
    return omemoDeviceLines(listing, accountID: context.accountID, formatter: context.formatter)
}

func handleOMEMOTrustREPLCommand(_ arguments: String, context: REPLContext, untrusting: Bool) async {
    await printLines(omemoTrustREPLLines(arguments, context: context, untrusting: untrusting))
    await printLines(context.heldSends.sendDecided(context: context))
}

/// What `/omemo-trust` or `/omemo-untrust` prints of the decision: the line `omemo trust` or `omemo untrust` prints.
/// `/omemo-trust` approves the key this session printed for the device last, and no other. Without a device, it trusts those
/// printed for what is held in the chat.
func omemoTrustREPLLines(_ arguments: String, context: REPLContext, untrusting: Bool) async -> [String] {
    let parts = arguments.split(separator: " ")
    if !untrusting, parts.count == 1, let chat = BareJID.parse(String(parts[0])),
       let lines = await context.heldSends.trustPrintedDevices(in: .bare(chat), context: context) {
        return lines
    }
    guard parts.count == 2, let deviceID = UInt32(parts[1]) else {
        return [context.formatter.formatUsageError(untrusting ? "Usage: /omemo-untrust <jid> <device-id>" : "Usage: /omemo-trust <jid> <device-id>")]
    }
    return await context.heldSends.decide(untrusting ? .refuse : .trust, about: deviceID, of: String(parts[0]), context: context)
}

func handleOMEMOVerifyREPLCommand(_ arguments: String, context: REPLContext) async {
    await printLines(omemoVerifyREPLLines(arguments, context: context))
    await printLines(context.heldSends.sendDecided(context: context))
}

/// What `/omemo-verify` prints of the decision: the line `omemo verify` prints.
func omemoVerifyREPLLines(_ arguments: String, context: REPLContext) async -> [String] {
    let parts = arguments.split(separator: " ", maxSplits: 2)
    guard parts.count == 3, let deviceID = UInt32(parts[1]) else {
        return [context.formatter.formatUsageError("Usage: /omemo-verify <jid> <device-id> <fingerprint>")]
    }
    return await context.heldSends.decide(.verify(String(parts[2])), about: deviceID, of: String(parts[0]), context: context)
}

func handleOMEMOResetREPLCommand(_ arguments: String, context: REPLContext) async {
    let parts = arguments.split(separator: " ")
    guard (1 ... 2).contains(parts.count) else {
        print(context.formatter.formatUsageError("Usage: /omemo-reset <jid> [device-id]"))
        return
    }
    let deviceID: UInt32?
    if parts.count == 2 {
        guard let parsed = UInt32(parts[1]) else {
            print(context.formatter.formatUsageError("Usage: /omemo-reset <jid> [device-id]"))
            return
        }
        deviceID = parsed
    } else {
        deviceID = nil
    }
    do {
        let report = try await context.environment.omemoService.resetSessions(
            peerJID: String(parts[0]), deviceID: deviceID, accountID: context.accountID
        )
        await context.heldSends.notePrinted(report)
        print(context.formatter.formatOMEMOSessionReset(report))
    } catch {
        print(context.formatter.formatError(error))
    }
}

func handleOMEMOSetupREPLCommand(context: REPLContext) async {
    let outcome = await context.environment.omemoService.retrySetup(accountID: context.accountID)
    print(omemoSetupRetryLine(outcome, accountID: context.accountID, formatter: context.formatter))
}

/// What `/omemo-setup` prints for `outcome`. The started attempt's own outcome arrives as an event.
func omemoSetupRetryLine(_ outcome: OMEMOSetupRetryOutcome, accountID: UUID, formatter: any CLIFormatter) -> String {
    switch outcome {
    case .started: formatter.formatCommandResult(.omemoSetupRetried(accountID: accountID))
    case .notConnected: formatter.formatError(CLIError.accountNotConnected)
    case .notNeeded: formatter.formatError(CLIError.omemoSetupNotIncomplete)
    }
}

/// The conversation `address` names: the private chat with the occupant `room@service/nick`, or the chat or room
/// with a bare address.
func namedConversation(_ address: String, context: REPLContext) async throws -> Conversation {
    guard let jid = JID.parse(address) else { throw CLIError.invalidJID(address) }
    guard let conversation = try await resolveConversation(jid: jid, environment: context.environment, accountID: context.accountID) else {
        throw CLIError.noConversation(address)
    }
    return conversation
}

func recentMessages(in conversation: Conversation, context: REPLContext) async throws -> [ChatMessage] {
    try await context.environment.chatService.fetchMessageHistory(for: conversation.id, before: nil, limit: 10)
}

private func lastOutgoingMessage(in conversation: Conversation, context: REPLContext) async throws -> ChatMessage? {
    try await recentMessages(in: conversation, context: context)
        .last { $0.isOutgoing && $0.stanzaID != nil && !$0.isRetracted }
}
