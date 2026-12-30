import DuckoXMPP
import Foundation
import Logging

private let log = Logger(label: "im.ducko.core.chat")

/// A reaction sent from this process. It is kept until the process ends or the account is deleted, since the server or the
/// recipient can refuse it at any time after its send ended. One that fails without a refusal is dropped.
struct SentReaction {
    let messageID: UUID
    let conversationID: UUID
    let recipient: ChatRecipient
    /// What the user had on the message before, which shows again once this one is refused.
    var replaced: MessageReaction?
    var isRefused = false
}

public extension ChatService {
    /// What came of a change to the user's reactions on a message.
    struct ReactionToggle: Sendable, Equatable {
        /// Whether the user now has the emoji on the message.
        public let isOn: Bool
        public let encryption: ReactionEncryption
    }

    /// Whether a reaction went out encrypted.
    enum ReactionEncryption: Sendable {
        case encrypted
        /// Neither the chat nor the message is encrypted.
        case notNeeded
        /// In the clear although the chat or the message is encrypted.
        case missing
    }

    /// Whether the user can react to `message` in `conversation`. It needs the id a reaction names. A room, or the room of
    /// a private chat, also has to let its occupants be told apart and to take reactions at all.
    func canReact(to message: ChatMessage, in conversation: Conversation, accountID: UUID) -> Bool {
        takesReactions(message, in: conversation, accountID: accountID) && reactionLimits(in: conversation, accountID: accountID).maximum != 0
    }

    /// What the room `conversation`, or the room of the private chat `conversation`, allows as reactions, as far as its
    /// features are known. The limits a contact's client may announce (XEP-0444 §2.2) are not read.
    func reactionLimits(in conversation: Conversation, accountID: UUID) -> ReactionLimits {
        guard !conversation.isDirectChat,
              let form = featureSource.knownRoomInfo(conversation.jid, accountID: accountID)?.form(ofType: XMPPNamespaces.reactionRestrictions)
        else { return ReactionLimits() }
        return ReactionLimits(form)
    }

    /// What the user is told where a reaction would go out in the clear although the chat or the message is encrypted.
    nonisolated static let unencryptedReactionNotice = "Reactions here aren't encrypted"

    /// Whether a reaction in `conversation` would go out in the clear if the chat or the message is encrypted. False also
    /// when that cannot be found out, or when it would not go out at all, since `toggleReaction` holds back what the user
    /// was not told. In a room, this asks the server for the members.
    func reactionsGoUnencrypted(in conversation: Conversation, accountID: UUID) async -> Bool {
        guard var conversation = try? await storedConversation(id: conversation.id, accountID: accountID) else { return false }
        conversation.encryptionEnabled = true
        if conversation.type == .groupchat, (try? requireJoined(conversation.jid, accountID: accountID)) == nil { return false }
        return await (try? reactionProtection(in: conversation, accountID: accountID))?.encryption == .missing
    }

    /// The messages of `ids` as they are stored now, by id, for a chat that shows them from an earlier read.
    func fetchMessages(withIDs ids: [UUID], in conversationID: UUID) async -> [UUID: ChatMessage] {
        var found: [UUID: ChatMessage] = [:]
        for id in ids {
            found[id] = try? await transcripts.findMessage(id: id, conversationID: conversationID)
        }
        return found
    }
}

/// Sending the user's reactions. Each one names their whole set on the message. The set stored on the message is what
/// shows. The next change starts from it, and a refused one is found on it by its stanza id.
extension ChatService {
    // MARK: - Toggling

    /// Runs `toggle` once the changes of the user's reactions on the message `messageID` that came before have gone out and
    /// are stored, so quick clicks add up. They wait for one another here and not on the chat's queue, because each waits
    /// for the network. One runs to its end even when its caller is cancelled.
    func runReactionToggle(
        onMessage messageID: UUID, _ toggle: @escaping @MainActor () async throws -> ReactionToggle
    ) async throws -> ReactionToggle {
        let previous = reactionToggles[messageID]
        let task = Task { () async throws -> ReactionToggle in
            await previous?.value
            return try await toggle()
        }
        let tail = Task { _ = await task.result }
        reactionToggles[messageID] = tail
        defer {
            if reactionToggles[messageID] == tail { reactionToggles[messageID] = nil }
        }
        return try await task.value
    }

    /// Adds `emoji` to the user's set on the message `messageID`, or removes it when they have it, sends the set and stores
    /// it.
    func toggleReaction(
        _ emoji: String, onMessage messageID: UUID, in conversation: Conversation, acceptsUnencrypted: Bool, accountID: UUID
    ) async throws -> ReactionToggle {
        guard ReactionEmoji.isEmoji(emoji) else { throw ChatServiceError.notAnEmoji }
        guard let client = accountService?.connectedClient(for: accountID) else { throw ChatServiceError.notConnected(accountID) }

        // A retraction or an encrypted correction of the message that arrived before counts.
        await waitForArrivals(from: conversation.jid, accountID: accountID)
        let conversationID = conversation.id
        // Read on the queue, after a refusal that is just being undone.
        let lookup = enqueueOperation(in: conversationID, accountID: accountID) { [self] in
            try await transcripts.findMessage(id: messageID, conversationID: conversationID)
        }
        guard let message = try await lookup.value ?? nil else { throw ChatServiceError.messageNotInConversation }
        // Read last, so encryption that was switched on while this waited counts.
        var conversation = try await storedConversation(id: conversationID, accountID: accountID)
        if !conversation.isDirectChat { try requireJoined(conversation.jid, accountID: accountID) }
        guard !message.isRetracted else { throw ChatServiceError.messageRetracted }
        guard takesReactions(message, in: conversation, accountID: accountID), let targetID = message.replyReference else {
            throw ChatServiceError.reactionsUnavailable
        }
        let current = message.ownReaction
        let limits = reactionLimits(in: conversation, accountID: accountID)
        guard limits.maximum != 0 || current?.has(emoji) == true else { throw ChatServiceError.reactionsUnavailable }
        let emojis = try limits.toggling(emoji, in: current?.emojis ?? [])

        conversation.encryptionEnabled = conversation.encryptionEnabled || message.isEncrypted
        let reaction = try await OutgoingReaction(
            reactions: MessageReactions(to: targetID, emojis: emojis), stanzaID: client.generateID(), recipient: conversation.recipient(),
            protection: reactionProtection(in: conversation, accountID: accountID)
        )
        let encryption = try await requireReactable(
            message, under: reaction.protection.encryption, acceptsUnencrypted: acceptsUnencrypted, in: conversation, accountID: accountID
        )
        // Noted before the send, since a copy or a refusal of it can arrive before the send ends.
        sentReactions[accountID, default: [:]][reaction.stanzaID] = SentReaction(
            messageID: messageID, conversationID: conversationID, recipient: reaction.recipient, replaced: current
        )
        do {
            try await send(reaction, over: client, accountID: accountID)
            let stored = try await storeSentReaction(reaction, onMessage: messageID, in: conversation, accountID: accountID)
            return ReactionToggle(isOn: stored.has(emoji), encryption: encryption)
        } catch let ChatServiceError.reactionRefused(encryption) {
            // It stays noted, so a late copy of it is not taken up.
            throw ChatServiceError.reactionRefused(encryption)
        } catch {
            sentReactions[accountID]?[reaction.stanzaID] = nil
            throw error
        }
    }

    /// How a reaction to `message` prepared under `encryption` goes out, after what arrived before. Throws when the message
    /// was retracted, as `requireNotRetracted` does. Also throws when the reaction would go out in the clear unasked although
    /// the chat or the message is encrypted, even if another device's correction encrypted it only just now.
    private func requireReactable(
        _ message: ChatMessage, under encryption: ReactionEncryption, acceptsUnencrypted: Bool, in conversation: Conversation, accountID: UUID
    ) async throws -> ReactionEncryption {
        let stored = try await requireNotRetracted(message, in: conversation, accountID: accountID)
        let isMissing = encryption == .missing || (encryption == .notNeeded && stored.isEncrypted)
        guard !isMissing || acceptsUnencrypted else { throw ChatServiceError.reactionNotEncrypted }
        return isMissing ? .missing : encryption
    }

    /// The stored copy of `message`, as `storedCopy` reads it. Throws `messageRetracted` when it was retracted. Checked right
    /// before a send too, since preparing one can take a while, such as reading the device lists of an encrypted chat. Never
    /// called from an operation of a queue.
    @discardableResult
    func requireNotRetracted(_ message: ChatMessage, in conversation: Conversation, accountID: UUID) async throws -> ChatMessage {
        let stored = try await storedCopy(of: message, in: conversation, accountID: accountID)
        guard !stored.isRetracted else { throw ChatServiceError.messageRetracted }
        return stored
    }

    /// Whether `message` can be reacted to in `conversation`, whatever limits a room sets.
    private func takesReactions(_ message: ChatMessage, in conversation: Conversation, accountID: UUID) -> Bool {
        guard message.isReplyable, message.errorText == nil else { return false }
        return conversation.isDirectChat
            || roomAdvertises(XMPPNamespaces.occupantID, room: conversation.jid, accountID: accountID)
            || roomAdvertises(XMPPNamespaces.mucNonAnonymous, room: conversation.jid, accountID: accountID)
    }

    // MARK: - Encryption

    /// How a reaction goes out.
    private enum ReactionProtection {
        /// Neither the chat nor the message is encrypted.
        case notNeeded
        /// Inside an OMEMO 2 envelope for the devices of `recipients`, all of which read it.
        case envelope(recipients: [(jid: BareJID, deviceIDs: [UInt32])])
        /// In the clear although the chat or the message is encrypted. A device reads legacy OMEMO alone, which has no place
        /// for a reaction.
        case missing

        var encryption: ReactionEncryption {
            switch self {
            case .notNeeded: .notNeeded
            case .envelope: .encrypted
            case .missing: .missing
            }
        }
    }

    /// Decides how a reaction in `conversation`, which counts as encrypted when its message is, goes out by the device
    /// lists as they are now. This is the only place that lets one out of an encrypted chat in the clear. Throws what a
    /// message throws where it could not be encrypted.
    private func reactionProtection(in conversation: Conversation, accountID: UUID) async throws -> ReactionProtection {
        guard conversation.encryptionEnabled else { return .notNeeded }
        guard conversation.occupantNickname == nil else { throw ChatServiceError.encryptionFailed(Self.privateChatsUnencrypted) }
        let jid = conversation.jid
        let isRoom = conversation.type == .groupchat
        let trusted: [(jid: BareJID, deviceIDs: [UInt32])] = if isRoom {
            try await groupRecipients(in: conversation, accountID: accountID)
        } else {
            try await trustedDeviceIDsForSend(jid: jid, accountID: accountID, conversation: conversation).map { [(jid: jid, deviceIDs: $0)] } ?? []
        }
        guard let omemoService else { throw ChatServiceError.omemoServiceUnavailable(conversationJID: jid) }
        let (recipients, includesLegacyOnly) = try await omemoService.reachableDevices(of: trusted, accountID: accountID)
        guard !recipients.isEmpty else {
            throw isRoom
                ? ChatServiceError.omemoNoTrustedDevicesInRoom(roomJID: jid, untrustedJIDs: trusted.map(\.jid))
                : ChatServiceError.omemoNoTrustedDevices(conversationJID: jid)
        }
        return includesLegacyOnly ? .missing : .envelope(recipients: recipients)
    }

    // MARK: - Sending

    private struct OutgoingReaction {
        let reactions: MessageReactions
        let stanzaID: String
        let recipient: ChatRecipient
        let protection: ReactionProtection
    }

    /// Sends `reaction` over `client`, which must still be the account's session. Beside the reactions goes only a store
    /// hint, since they have no body that would tell a server to store them. An envelope holds the reactions alone. Without
    /// a legacy body, a device that reads only legacy OMEMO by the time of the encryption gets nothing.
    private func send(_ reaction: OutgoingReaction, over client: XMPPClient, accountID: UUID) async throws {
        let content = [reaction.reactions.element]
        let clear = content + [DuckoXMPP.XMLElement(name: "store", namespace: XMPPNamespaces.processingHints)]
        let stanzaID = reaction.stanzaID
        switch reaction.recipient {
        case let .contact(jid):
            guard let chatModule = await client.module(ofType: ChatModule.self) else { throw ChatServiceError.notConnected(accountID) }
            try requireSession(of: client, accountID: accountID)
            if case let .envelope(recipients) = reaction.protection {
                try await sendEncrypted(
                    content, to: (jid, recipients.flatMap(\.deviceIDs)), id: stanzaID, over: chatModule, accountID: accountID
                )
            } else {
                try await chatModule.sendMessage(
                    to: recipientJID(for: jid, accountID: accountID), body: nil, id: stanzaID, includeChatState: false, additionalElements: clear
                )
            }
        case let .room(jid):
            guard let mucModule = await client.module(ofType: MUCModule.self) else { throw ChatServiceError.notConnected(accountID) }
            let elements = if case let .envelope(recipients) = reaction.protection {
                try await encryptedGroupStanza(content, in: jid, for: recipients, accountID: accountID).elements
            } else {
                clear
            }
            // The room may have put the user out while the members were read or the reaction was encrypted.
            try requireJoined(jid, accountID: accountID)
            try requireSession(of: client, accountID: accountID)
            try await mucModule.sendMessage(to: jid, body: nil, id: stanzaID, additionalElements: elements)
        case let .occupant(occupant):
            guard let mucModule = await client.module(ofType: MUCModule.self) else { throw ChatServiceError.notConnected(accountID) }
            try requireJoined(occupant.bareJID, accountID: accountID)
            try requireSession(of: client, accountID: accountID)
            try await mucModule.sendPrivateMessage(
                to: occupant.bareJID, nickname: occupant.resourcePart, body: nil, id: stanzaID, additionalElements: clear
            )
        }
    }

    // MARK: - Storing

    /// Stores what `reaction` sent as the user's set on the message `messageID` and returns it. It stores nothing and throws
    /// `reactionRefused` when the reaction was refused since, `messageRetracted` when the message was retracted since, and
    /// `messageNotInConversation` when the message was deleted or the account was removed since.
    ///
    /// The set is stamped no earlier than the stored one, whatever the clocks say, so it counts as newer. What it replaces
    /// is read in the same operation, since another device, or `ducko`, can have stored a set during the send. A copy of
    /// this very reaction, which `ducko` can have stored, is not what it replaced.
    private func storeSentReaction(
        _ reaction: OutgoingReaction, onMessage messageID: UUID, in conversation: Conversation, accountID: UUID
    ) async throws -> MessageReaction {
        let stanzaID = reaction.stanzaID
        let operation = enqueueOperation(in: conversation.id, accountID: accountID) { [self] in
            guard let message = try await transcripts.findMessage(id: messageID, conversationID: conversation.id),
                  let sent = sentReactions[accountID]?[stanzaID]
            else { throw ChatServiceError.messageNotInConversation }
            guard !sent.isRefused else { throw ChatServiceError.reactionRefused(reaction.protection.encryption) }
            guard !message.isRetracted else { throw ChatServiceError.messageRetracted }
            let stored = message.ownReaction
            if stored?.stanzaID != stanzaID {
                sentReactions[accountID]?[stanzaID]?.replaced = stored
            }
            let own = await MessageReaction(
                reactor: ownReactor(in: conversation, accountID: accountID), emojis: reaction.reactions.emojis, timestamp: max(Date(), stored?.timestamp ?? .distantPast),
                stanzaID: stanzaID
            )
            try await store(own, onMessage: messageID, in: conversation.id)
            return own
        }
        guard let stored = try await operation.value else { throw ChatServiceError.messageNotInConversation }
        return stored
    }

    /// Marks the reaction this device sent as `stanzaID` as refused when `sender` is who it went to, and shows again what
    /// the user had before it. Returns whether it was such a reaction, so an error a third party sends undoes nothing.
    ///
    /// There is something to undo only when the stored set is the refused one. It is not when the send has not ended, which
    /// then stores nothing, or when another set has replaced it since. What it replaced can have been refused as well.
    func undoReaction(sentAs stanzaID: String, refusedBy sender: JID, accountID: UUID) async -> Bool {
        guard let sent = sentReactions[accountID]?[stanzaID], sent.recipient.isSender(sender) else { return false }
        sentReactions[accountID]?[stanzaID]?.isRefused = true
        let operation = enqueueOperation(in: sent.conversationID, accountID: accountID) { [self] in
            guard let message = try await transcripts.findMessage(id: sent.messageID, conversationID: sent.conversationID), !message.isRetracted,
                  let refused = message.ownReaction, refused.stanzaID == stanzaID, let sentReactions = sentReactions[accountID] else { return }
            var accepted = sentReactions[stanzaID]?.replaced
            while let id = accepted?.stanzaID, let earlier = sentReactions[id], earlier.isRefused {
                accepted = earlier.replaced
            }
            var restored = accepted ?? MessageReaction(reactor: refused.reactor, emojis: [], timestamp: refused.timestamp)
            // Transcripts keep whole seconds, so it takes one more for the refused set not to come back from an archive.
            restored.timestamp = refused.timestamp.addingTimeInterval(1)
            try await store(restored, onMessage: sent.messageID, in: sent.conversationID)
        }
        do {
            _ = try await operation.value
        } catch {
            log.warning("Could not undo a refused reaction")
            log.debug("Could not undo a refused reaction to message \(sent.messageID): \(error)")
        }
        return true
    }

    /// The user as they show on a reaction sent from here. It carries no identity, since `Reactor.isSame(as:)` compares the
    /// user with the user by `isOwn` alone.
    private func ownReactor(in conversation: Conversation, accountID: UUID) async -> Reactor {
        let nickname = conversation.type == .groupchat
            ? await ownNickname(facts: sessionFacts(for: conversation.jid, accountID: accountID)) : nil
        return Reactor(isOwn: true, address: nickname ?? resolvedAccountJID(for: accountID)?.description ?? "")
    }

    /// Throws `notConnected` when `client` is no longer the account's session.
    private func requireSession(of client: XMPPClient, accountID: UUID) throws {
        guard accountService?.connectedClient(for: accountID) === client else { throw ChatServiceError.notConnected(accountID) }
    }
}

private extension ChatRecipient {
    /// Whether `address` is where a refusal of what was sent to this recipient comes from. A contact's server answers for
    /// the address the message went to, bare or full.
    func isSender(_ address: JID) -> Bool {
        switch self {
        case let .contact(contact): address.bareJID == contact
        case let .room(room): address == .bare(room)
        case let .occupant(occupant): address == .full(occupant)
        }
    }
}

private extension MessageReaction {
    func has(_ emoji: String) -> Bool {
        emojis.contains { ReactionEmoji.key(of: $0) == ReactionEmoji.key(of: emoji) }
    }
}
