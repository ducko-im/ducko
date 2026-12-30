import DuckoXMPP
import Foundation
import Logging

private let log = Logger(label: "im.ducko.core.chat")

/// Who sent a correction, retraction or reaction: the address it came from and, in a room or a room's private chat, who
/// that is beyond the nickname.
struct AmendmentSender {
    let from: JID
    let roomAuthor: RoomAuthorIdentity?
}

extension ChatService {
    /// Applies the correction, retraction, moderation or reactions that `message`, received live in the clear, carries.
    /// `roomAuthor` is who sent it in a room or a room's private chat.
    func handleMessageAmended(_ message: XMPPMessage, roomAuthor: RoomAuthorIdentity?, accountID: UUID) async {
        guard let from = message.from else { return }
        let peer = from.bareJID
        let sentTime: Date
        let delayedTime: Date?
        if message.messageType == .groupchat {
            let arrival = roomArrival(of: message, in: peer, accountID: accountID)
            (sentTime, delayedTime) = (arrival.stampedTime, arrival.delayedTime)
        } else {
            let arrival = directArrival(of: message, accountID: accountID)
            (sentTime, delayedTime) = (arrival.sentTime, arrival.delayedTime)
        }
        let facts = sessionFacts(for: peer, accountID: accountID)
        await takeUpArrival(from: peer, accountID: accountID) { [self] in
            _ = await applyAmendment(
                carriedBy: message, chatWith: from, sentAt: sentTime, delayedTime: delayedTime, roomAuthor: roomAuthor, isDecrypted: false,
                facts: facts
            )
            return nil
        }.value
    }

    /// Applies the correction, retraction, moderation or reactions that `message`, sent at `sentTime`, carries in the chat with
    /// `peer`. Returns whether `message` carried one, so it is never stored as a message even when the amendment cannot
    /// be applied. Only a decrypted amendment that applies also goes to `onDecryptedAmendment`.
    ///
    /// `peer` is the recipient of a sent carbon, and the sender of anything else. `roomAuthor` is who sent `message` in a
    /// room or a room's private chat. `delayedTime` is the time a trusted delay on a live message names. It is nil for one
    /// that arrived just now, as a carbon does.
    ///
    /// `isDecrypted` tells that `message` is what an encrypted one decrypted to, and `isFromUntrustedDevice` that this one
    /// came from a device the user has not trusted for encryption. `facts` is what the session told as it arrived.
    func applyAmendment(
        carriedBy message: XMPPMessage, chatWith peer: JID, sentAt sentTime: Date, delayedTime: Date? = nil,
        roomAuthor: RoomAuthorIdentity? = nil, isDecrypted: Bool, isFromUntrustedDevice: Bool = false, facts: SessionFacts
    ) async -> Bool {
        let accountID = facts.accountID
        guard message.carriesAmendment else { return false }
        let messageType = message.messageType ?? .normal
        guard let conversation = await amendedConversation(chatWith: peer, messageType: messageType, accountID: accountID),
              let amendment = MessageAmendment(
                  message, timestamp: sentTime, delayedTime: delayedTime, roomAuthor: roomAuthor, in: conversation, isDecrypted: isDecrypted,
                  isFromUntrustedDevice: isFromUntrustedDevice
              ),
              case .applied = await apply(amendment, in: conversation, facts: facts)
        else { return true }
        if isDecrypted {
            onDecryptedAmendment?(amendment.event(messageType: messageType), isFromUntrustedDevice, accountID)
        }
        return true
    }

    /// Applies `amendment`, which corrects a message to `newBody`, in one operation of `conversation`'s queue. The corrected
    /// body is stored with its own reply quote, `replyFallbackRange`, which can differ from the original's or be gone. It never
    /// becomes a shared file, so the key of an `aesgcm://` link it mentions is hidden before it is stored.
    ///
    /// A correction names the message by its own id, in rooms too (XEP-0308). When the room gave the user's own message
    /// another id, its origin-id still finds it. No other message is stored with one.
    ///
    /// An encrypted message takes only a correction that is decrypted, so text the server could read never shows as encrypted.
    /// One from an untrusted device marks the message as from such a device. A decrypted correction of a message that came in
    /// the clear makes the whole message count as encrypted, so what the message carries beside its text is then the
    /// correction's too.
    func applyCorrection(
        _ amendment: MessageAmendment, newBody: String, replyFallbackRange: Range<Int>?, in conversation: Conversation, facts: SessionFacts
    ) async -> AmendmentOutcome {
        let accountID = facts.accountID
        let (newBody, replyFallbackRange) = EncryptedFileLink.hidingKeys(in: newBody, replyFallbackRange: replyFallbackRange)
        let operation = enqueueOperation(in: conversation.id, accountID: accountID) { [self] () -> AmendmentOutcome in
            let candidates = try await transcripts.findMessages(stanzaOrOriginID: amendment.originalID, conversationID: conversation.id)
            guard let original = await amendmentTarget(of: amendment, among: candidates, in: conversation, facts: facts) else {
                return .messageNotFound
            }
            guard !original.isEncrypted || amendment.isDecrypted else {
                log.warning("Rejected an unencrypted correction of an encrypted message")
                return .messageNotFound
            }
            let metadata = amendment.metadata
            if !amendment.isDecrypted, amendment.delayedTime == nil, let id = metadata.originOrStanzaID,
               let sent = sentCorrections[accountID]?[original.id]?[id] {
                return try await applyEcho(of: sent, sentAs: id, arrivedAt: amendment.timestamp, to: original, accountID: accountID)
            }
            let becomesEncrypted = amendment.isDecrypted && !original.isEncrypted
            let filtered = await filterBody(
                newBody, direction: original.isOutgoing ? .outgoing : .incoming, accountID: accountID, fallback: amendment.from.bareJID,
                isEncrypted: amendment.isDecrypted, attachments: becomesEncrypted ? metadata.attachments : original.attachments,
                replyFallbackRange: replyFallbackRange
            )
            let isStored = try await storeCorrection(
                TranscriptAmendment(
                    action: .edit, targetMessageID: original.id, targetStanzaID: original.stanzaID, timestamp: amendment.timestamp,
                    body: filtered.body, htmlBody: filtered.htmlBody, replyFallbackRange: replyFallbackRange,
                    replyToID: amendment.isDecrypted ? metadata.replyToID : nil, replyToJID: amendment.isDecrypted ? metadata.replyToJID : nil,
                    attachments: amendment.isDecrypted ? metadata.attachments : nil,
                    isEncrypted: amendment.isDecrypted ? true : nil, isFromUntrustedDevice: amendment.isFromUntrustedDevice ? true : nil
                ),
                of: original, arrivedJustNow: amendment.delayedTime == nil, in: conversation.id
            )
            return isStored ? .applied(original.id) : .ignored
        }
        do {
            return try await operation.value ?? .ignored
        } catch {
            log.warning("Could not apply a correction")
            log.debug("Could not apply a correction of message \(amendment.originalID): \(error)")
            return .messageNotFound
        }
    }

    /// Takes up the room's echo of `sent`, a correction of `original` sent from here as `id`. What the room put before it is
    /// stored by now, another device's correction included, so `sent` is the newest unless a later one was sent from here.
    /// Its own text is stored and not the echo's, since a gateway can echo one line by line. On a retracted message, `sent`
    /// stays as it is, so the end of the send reports the retraction.
    private func applyEcho(
        of sent: SentCorrection, sentAs id: String, arrivedAt time: Date, to original: ChatMessage, accountID: UUID
    ) async throws -> AmendmentOutcome {
        guard let edit = sent.edit else { return .ignored }
        // Before the send ended, an equal text is the one of an earlier edit.
        let isShown = sent.isStored && original.isEdited(like: edit)
        let isStoredNow = if isShown { false } else { try await storeAsNewest(edit, of: original, at: time) }
        if isShown || isStoredNow { sentCorrections[accountID]?[original.id]?[id]?.edit = nil }
        return isStoredNow ? .applied(original.id) : .ignored
    }

    /// Applies `amendment`, which retracts a message, in one operation of `conversation`'s queue. A room's retraction names
    /// the message by the stanza-id the room assigned to it (XEP-0424 §5.1). An encrypted message takes only a retraction that
    /// is decrypted, so one sent in the clear never removes it. One from an untrusted device marks the message as from such a
    /// device.
    func applyRetraction(
        _ amendment: MessageAmendment, in conversation: Conversation, facts: SessionFacts, publishesCount: Bool
    ) async -> AmendmentOutcome {
        let accountID = facts.accountID
        let originalID = amendment.originalID
        let operation = enqueueOperation(in: conversation.id, accountID: accountID) { [self] () -> AmendmentOutcome in
            let candidates: [ChatMessage] = if conversation.type == .groupchat {
                try await [transcripts.findMessage(serverID: originalID, conversationID: conversation.id)].compactMap(\.self)
            } else {
                try await transcripts.findMessages(stanzaID: originalID, conversationID: conversation.id)
            }
            guard let original = await amendmentTarget(
                of: amendment, among: candidates, in: conversation, isRetraction: true, facts: facts
            ) else {
                return .messageNotFound
            }
            guard !original.isEncrypted || amendment.isDecrypted else {
                log.warning("Rejected an unencrypted retraction of an encrypted message")
                return .messageNotFound
            }

            let isStored = try await storeRetraction(
                TranscriptAmendment(
                    action: .retract, targetMessageID: original.id, targetStanzaID: original.stanzaID, timestamp: amendment.timestamp,
                    isFromUntrustedDevice: amendment.isFromUntrustedDevice ? true : nil
                ),
                of: original, in: conversation.id, accountID: accountID, publishesCount: publishesCount
            )
            return isStored ? .applied(original.id) : .ignored
        }
        do {
            return try await operation.value ?? .ignored
        } catch {
            log.warning("Could not apply a retraction")
            log.debug("Could not apply a retraction of message \(originalID): \(error)")
            return .messageNotFound
        }
    }

    /// The conversation a correction, retraction or reaction of `messageType` in the chat with `peer` amends. A `groupchat` one
    /// amends the room. Any other amends the private chat with the occupant when `peer` is in a room, else the 1:1
    /// chat, so a room occupant's private amendment never lands in the room or in the private chat with another
    /// occupant.
    func amendedConversation(chatWith peer: JID, messageType: XMPPMessage.MessageType, accountID: UUID) async -> Conversation? {
        let candidates = await ((try? store.fetchConversations(for: accountID)) ?? []).filter { $0.jid == peer.bareJID }
        if messageType == .groupchat {
            return candidates.first { $0.type == .groupchat }
        }
        guard Self.isRoom(peer.bareJID, among: candidates) else { return candidates.first { $0.occupantNickname == nil } }
        guard case let .full(occupant) = peer else { return nil }
        return candidates.first { $0.occupantNickname == occupant.resourcePart }
    }

    /// The chat with `peer`: the private chat with a room's occupant, else the 1:1 chat. Nil for a room's own address,
    /// and in place of the 1:1 chat when `opensDirectChat` is false.
    func chat(with peer: JID, accountID: UUID, opensDirectChat: Bool = true) async -> (conversation: Conversation, occupant: FullJID?)? {
        let conversations = await (try? store.fetchConversations(for: accountID)) ?? []
        guard Self.isRoom(peer.bareJID, among: conversations) else {
            guard opensDirectChat else { return nil }
            return await (try? findOrCreateConversation(for: peer.bareJID, accountID: accountID)).map { ($0, nil) }
        }
        guard case let .full(occupant) = peer else { return nil }
        return await (try? findOrCreateMUCPMConversation(for: occupant.bareJID, nickname: occupant.resourcePart, accountID: accountID))
            .map { ($0, occupant) }
    }

    /// Whether `jid` is a room's address among the account's `conversations`: the user has the room, or a private chat
    /// with one of its occupants, which outlives the room.
    static func isRoom(_ jid: BareJID, among conversations: [Conversation]) -> Bool {
        conversations.contains { $0.jid == jid && !$0.isDirectChat }
    }

    /// The message among `candidates` that `amendment`, a correction, or a retraction when `isRetraction`, targets: the
    /// newest one its sender sent whose message id is the one it names, else the newest one they sent. A gateway to IRC relays
    /// the lines of a message under one origin-id, and the message id names the one meant. Message ids are unique only per
    /// sender, so another sender's message with the same id never matches. In a room or a room's private chat,
    /// `isAuthorizedRoomAmendment` decides which candidates the sender may change. In a 1:1 chat, the account's own
    /// amendments match its outgoing messages, since an outgoing 1:1 message stores the recipient as its sender. The
    /// contact's match their incoming messages.
    private func amendmentTarget(
        of amendment: MessageAmendment, among candidates: [ChatMessage], in conversation: Conversation, isRetraction: Bool = false,
        facts: SessionFacts
    ) async -> ChatMessage? {
        let sender = amendment.sender
        var matches: [ChatMessage] = []
        if conversation.isDirectChat {
            let isOwn = isOwnMessage(from: sender.from, accountID: facts.accountID)
            matches = candidates.filter { isOwn ? $0.isOutgoing : !$0.isOutgoing && $0.fromJID == sender.from.bareJID.description }
        } else {
            for candidate in candidates
                where await isAuthorizedRoomAmendment(of: candidate, by: sender, isRetraction: isRetraction, in: conversation, facts: facts) {
                matches.append(candidate)
            }
        }
        let named = matches.filter { $0.stanzaID == amendment.originalID }
        let target = (named.isEmpty ? matches : named).max { $0.timestamp < $1.timestamp }
        if target == nil, !candidates.isEmpty {
            let action = isRetraction ? "retraction" : "correction"
            log.warning("Rejected \(action) from a sender other than the original one")
            log.debug("The rejected \(action) came from \(sender.from)")
        }
        return target
    }
}
