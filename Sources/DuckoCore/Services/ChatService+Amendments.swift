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
    /// Applies a correction from `sender`, received live, in the chat with them.
    func handleMessageCorrected(
        originalID: String, newBody: String, replyFallbackRange: Range<Int>? = nil, by sender: AmendmentSender, messageType: XMPPMessage.MessageType,
        accountID: UUID
    ) async {
        guard let conversation = await amendedConversation(chatWith: sender.from, messageType: messageType, accountID: accountID) else { return }
        await applyCorrection(
            originalID: originalID, newBody: newBody, replyFallbackRange: replyFallbackRange, by: sender, in: conversation, accountID: accountID
        )
    }

    /// Applies a retraction from `sender`, received live, in the chat with them.
    func handleMessageRetracted(originalID: String, by sender: AmendmentSender, messageType: XMPPMessage.MessageType, accountID: UUID) async {
        guard let conversation = await amendedConversation(chatWith: sender.from, messageType: messageType, accountID: accountID) else { return }
        await applyRetraction(originalID: originalID, by: sender, in: conversation, accountID: accountID)
    }

    /// Applies a room's own moderation of the message it assigned the stanza-id `originalID` to. It applies in the room
    /// alone, never in a private chat with one of its occupants.
    func handleMessageModerated(originalID: String, room: BareJID, accountID: UUID) async {
        guard let conversation = try? await store.fetchConversation(jid: room.description, type: .groupchat, accountID: accountID, importSourceJID: nil)
        else { return }
        _ = try? await recordModeration(of: originalID, in: conversation, accountID: accountID)
    }

    /// Applies a correction from `sender`, made at `timestamp`, in `conversation`, and returns the id of the message it
    /// corrected. A correction names the message by its own id, in rooms too (XEP-0308). When the room gave the user's own
    /// message another id, its origin-id still finds it. No other message is stored with one. The corrected body is stored
    /// with its own reply quote, `replyFallbackRange`, which can differ from the original's or be gone. An encrypted
    /// message takes only a correction that `isDecrypted`, so text the server could read never shows as encrypted. One
    /// that `isFromUntrustedDevice` marks the message as from such a device. A correction never becomes a shared file, so
    /// the key of an `aesgcm://` link it mentions is hidden before it is stored.
    @discardableResult
    func applyCorrection(
        originalID: String, newBody: String, replyFallbackRange: Range<Int>? = nil, by sender: AmendmentSender, in conversation: Conversation,
        accountID: UUID, timestamp: Date = Date(), isDecrypted: Bool = false, isFromUntrustedDevice: Bool = false
    ) async -> UUID? {
        let (newBody, replyFallbackRange) = EncryptedFileLink.hidingKeys(in: newBody, replyFallbackRange: replyFallbackRange)
        let candidates = await (try? transcripts.findMessages(stanzaOrOriginID: originalID, conversationID: conversation.id)) ?? []
        guard let original = await amendmentTarget(
            among: candidates, named: originalID, by: sender, in: conversation, accountID: accountID
        ) else {
            return nil
        }
        guard !original.isEncrypted || isDecrypted else {
            log.warning("Rejected an unencrypted correction of an encrypted message")
            return nil
        }

        let filterDirection: FilterDirection = original.isOutgoing ? .outgoing : .incoming
        let filtered = await filterBody(
            newBody, direction: filterDirection, accountID: accountID, fallback: sender.from.bareJID, isEncrypted: original.isEncrypted || isDecrypted,
            attachments: original.attachments, replyFallbackRange: replyFallbackRange
        )

        try? await transcripts.appendAmendment(
            TranscriptAmendment(
                action: .edit, targetMessageID: original.id, targetStanzaID: original.stanzaID, timestamp: timestamp,
                body: filtered.body, htmlBody: filtered.htmlBody, replyFallbackRange: replyFallbackRange,
                isFromUntrustedDevice: isFromUntrustedDevice ? true : nil
            ),
            conversationID: conversation.id
        )
        await messagesChanged(in: conversation.id)
        return original.id
    }

    /// Applies a retraction from `sender`, made at `timestamp`, in one operation of `conversation`'s queue, and returns the
    /// id of the message it retracted. A room's retraction names the message by the stanza-id the room assigned to it
    /// (XEP-0424 §5.1). An encrypted message takes only a retraction that `isDecrypted`, so one sent in the clear never
    /// removes it. One that `isFromUntrustedDevice` marks the message as from such a device.
    @discardableResult
    func applyRetraction(
        originalID: String, by sender: AmendmentSender, in conversation: Conversation, accountID: UUID, timestamp: Date = Date(),
        isDecrypted: Bool = false, isFromUntrustedDevice: Bool = false, publishesCount: Bool = true
    ) async -> UUID? {
        let operation = enqueueOperation(in: conversation.id, accountID: accountID) { [self] () -> UUID? in
            let candidates: [ChatMessage] = if conversation.type == .groupchat {
                try await [transcripts.findMessage(serverID: originalID, conversationID: conversation.id)].compactMap(\.self)
            } else {
                try await transcripts.findMessages(stanzaID: originalID, conversationID: conversation.id)
            }
            guard let original = await amendmentTarget(
                among: candidates, named: originalID, by: sender, in: conversation, isRetraction: true, accountID: accountID
            ) else {
                return nil
            }
            guard !original.isEncrypted || isDecrypted else {
                log.warning("Rejected an unencrypted retraction of an encrypted message")
                return nil
            }

            try await storeRetraction(
                TranscriptAmendment(
                    action: .retract, targetMessageID: original.id, targetStanzaID: original.stanzaID, timestamp: timestamp,
                    isFromUntrustedDevice: isFromUntrustedDevice ? true : nil
                ),
                of: original, in: conversation.id, accountID: accountID, publishesCount: publishesCount
            )
            return original.id
        }
        do {
            return try await operation.value ?? nil
        } catch {
            log.warning("Could not apply a retraction")
            log.debug("Could not apply a retraction of message \(originalID): \(error)")
            return nil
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

    /// The message among `candidates` that a correction, or a retraction when `isRetraction`, from `sender` targets: the
    /// newest one `sender` sent whose message id is `originalID`, else the newest one they sent. A gateway to IRC relays
    /// the lines of a message under one origin-id, and the message id names the one meant. Message ids are unique only per
    /// sender, so another sender's message with the same id never matches. In a room or a room's private chat,
    /// `isAuthorizedRoomAmendment` decides which candidates `sender` may change. In a 1:1 chat, the account's own
    /// amendments match its outgoing messages, since an outgoing 1:1 message stores the recipient as its sender. The
    /// contact's match their incoming messages.
    private func amendmentTarget(
        among candidates: [ChatMessage], named originalID: String, by sender: AmendmentSender, in conversation: Conversation, isRetraction: Bool = false,
        accountID: UUID
    ) async -> ChatMessage? {
        var matches: [ChatMessage] = []
        if conversation.isDirectChat {
            let isOwn = isOwnMessage(from: sender.from, accountID: accountID)
            matches = candidates.filter { isOwn ? $0.isOutgoing : !$0.isOutgoing && $0.fromJID == sender.from.bareJID.description }
        } else {
            for candidate in candidates
                where await isAuthorizedRoomAmendment(of: candidate, by: sender, isRetraction: isRetraction, in: conversation, accountID: accountID) {
                matches.append(candidate)
            }
        }
        let named = matches.filter { $0.stanzaID == originalID }
        let target = (named.isEmpty ? matches : named).max { $0.timestamp < $1.timestamp }
        if target == nil, !candidates.isEmpty {
            let action = isRetraction ? "retraction" : "correction"
            log.warning("Rejected \(action) from a sender other than the original one")
            log.debug("The rejected \(action) came from \(sender.from)")
        }
        return target
    }
}
