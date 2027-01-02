import DuckoXMPP
import Foundation

/// Sending in one of the account's conversations: a message or a reply to one, a correction of one of the user's own
/// messages, a retraction of one, a moderator's removal of a room's message, and a reaction to any message. The conversation
/// is read as stored now, since the caller's copy can be older, and that decides where it goes (the room, the occupant of a
/// private chat in one, or the contact of a 1:1 chat) and whether it is encrypted.
public extension ChatService {
    /// Sends `body` in `conversation`, as a reply (XEP-0461) to `quoted` when given.
    func sendMessage(_ body: String, in conversation: Conversation, replyingTo quoted: ChatMessage? = nil, accountID: UUID) async throws {
        let conversation = try await storedConversation(conversation, accountID: accountID)
        if let quoted, quoted.conversationID != conversation.id {
            throw ChatServiceError.messageNotInConversation
        }
        try await send(body, in: conversation, replyingTo: quoted, accountID: accountID)
    }

    /// Sends the correction (XEP-0308) of the user's own `original` in `conversation` and stores it as the message's
    /// edit. `original` is never looked up by its stanza id, which is unique only per sender. The correction of an
    /// encrypted message is encrypted too, even once encryption is off in the conversation, and is not sent when it
    /// cannot be. A second correction of `original` is refused while an earlier one is still being sent, so the two never
    /// land out of order.
    func sendCorrection(of original: ChatMessage, newBody: String, in conversation: Conversation, accountID: UUID) async throws {
        guard correctionsInFlight.insert(original.id).inserted else { throw ChatServiceError.correctionInFlight }
        defer { correctionsInFlight.remove(original.id) }
        let (original, conversation) = try await storedForChange(original, in: conversation, accountID: accountID)
        let stanzaID = try ownStanzaID(of: original, in: conversation)
        if conversation.type == .groupchat {
            try await sendGroupCorrection(of: original, stanzaID: stanzaID, newBody: newBody, inRoom: conversation, accountID: accountID)
        } else if conversation.occupantNickname != nil {
            try await sendPrivateCorrection(of: original, stanzaID: stanzaID, newBody: newBody, inPrivateChat: conversation, accountID: accountID)
        } else {
            try await sendCorrection(of: original, stanzaID: stanzaID, newBody: newBody, toContactIn: conversation, accountID: accountID)
        }
    }

    /// Whether a correction of `message` is being sent right now, which holds back another one until it is out.
    func isCorrecting(_ message: ChatMessage) -> Bool {
        correctionsInFlight.contains(message.id)
    }

    /// Retracts the user's own `original` (XEP-0424) in `conversation`. The retraction of an encrypted message is
    /// encrypted too, even once encryption is off in the conversation, and is not sent when it cannot be.
    func retractMessage(_ original: ChatMessage, in conversation: Conversation, accountID: UUID) async throws {
        let (original, conversation) = try await storedForChange(original, in: conversation, accountID: accountID)
        let stanzaID = try ownStanzaID(of: original, in: conversation)
        if conversation.type == .groupchat {
            try await retractGroupMessage(original, stanzaID: stanzaID, inRoom: conversation, accountID: accountID)
        } else if conversation.occupantNickname != nil {
            try await retractPrivateMessage(original, stanzaID: stanzaID, inPrivateChat: conversation, accountID: accountID)
        } else {
            try await retractMessage(original, stanzaID: stanzaID, toContactIn: conversation, accountID: accountID)
        }
    }

    /// Removes the message the room `conversation` assigned the stanza-id `serverID` to, as one of its moderators
    /// (XEP-0425), and stores it as retracted.
    func moderateMessage(serverID: String, in conversation: Conversation, reason: String?, accountID: UUID) async throws {
        let conversation = try await storedConversation(conversation, accountID: accountID)
        guard conversation.type == .groupchat else { throw ChatServiceError.notRoom }
        guard let client = accountService?.connectedClient(for: accountID), let mucModule = await client.module(ofType: MUCModule.self) else {
            throw ChatServiceError.notConnected(accountID)
        }

        try await mucModule.moderateMessage(room: conversation.jid, stanzaID: serverID, reason: reason)
        try await recordModeration(of: serverID, in: conversation, accountID: accountID)
    }

    /// Adds `emoji` to the user's reactions to `message` in `conversation` (XEP-0444), or removes it when they have it
    /// there. The whole set goes out in the clear when neither the chat nor the message is encrypted. Otherwise it goes
    /// out in an OMEMO 2 envelope, or in the clear when a device it is for reads legacy OMEMO alone. It is stored once it
    /// is sent. Several at once for a message go out one after another, each with the choices before it.
    ///
    /// `acceptsUnencrypted` is whether the user knows that a reaction can go out in the clear although the chat or the
    /// message is encrypted. Without that, such a reaction is not sent, and `reactionNotEncrypted` is thrown.
    func toggleReaction(
        _ emoji: String, on message: ChatMessage, in conversation: Conversation, acceptsUnencrypted: Bool, accountID: UUID
    ) async throws -> ReactionToggle {
        try await runReactionToggle(onMessage: message.id) { [self] in
            try await toggleReaction(
                emoji, onMessage: message.id, in: conversation, acceptsUnencrypted: acceptsUnencrypted, accountID: accountID
            )
        }
    }
}

extension ChatService {
    /// Sends the uploaded file `attachment`, its link as the body, in the conversation `conversationID`, stored under
    /// `messageID`.
    func sendUploadedFile(_ attachment: Attachment, inConversation conversationID: UUID, messageID: UUID, accountID: UUID) async throws {
        let conversation = try await storedConversation(id: conversationID, accountID: accountID)
        try await send(attachment.url, in: conversation, replyingTo: nil, accountID: accountID, attachments: [attachment], messageID: messageID)
    }

    /// Sends a message in the stored `conversation`: to the room, to the occupant of a private chat in one, or to the
    /// contact of a 1:1 chat.
    private func send(
        _ body: String, in conversation: Conversation, replyingTo quoted: ChatMessage?, accountID: UUID,
        attachments: [Attachment] = [], messageID: UUID = UUID()
    ) async throws {
        if conversation.type == .groupchat {
            try await sendGroupMessage(body, inRoom: conversation, replyingTo: quoted, accountID: accountID, attachments: attachments, messageID: messageID)
        } else if conversation.occupantNickname != nil {
            try await sendPrivateMessage(
                body, inPrivateChat: conversation, replyingTo: quoted, accountID: accountID, attachments: attachments, messageID: messageID
            )
        } else {
            try await sendMessage(body, toContactIn: conversation, replyingTo: quoted, accountID: accountID, attachments: attachments, messageID: messageID)
        }
    }

    /// `conversation` as stored now, when it is one of the account's.
    private func storedConversation(_ conversation: Conversation, accountID: UUID) async throws -> Conversation {
        try await storedConversation(id: conversation.id, accountID: accountID)
    }

    /// The conversation `id` as stored now, when it is one of the account's.
    func storedConversation(id: UUID, accountID: UUID) async throws -> Conversation {
        guard let stored = try await store.fetchConversations(for: accountID).first(where: { $0.id == id }) else {
            throw ChatServiceError.conversationNotInAccount
        }
        return stored
    }

    /// The message `messageID` as stored once everything that arrived from the side of `conversation` before is, such as a
    /// reaction or a retraction from another of the user's devices, and once a refusal that is just being undone is undone.
    /// Nil when the chat does not hold it. Carries its marks as stored, so what is shown comes from `fetchMessages`. Never
    /// called from an operation of a queue, since it waits for the queues.
    func settledMessage(withID messageID: UUID, in conversation: Conversation, accountID: UUID) async throws -> ChatMessage? {
        await waitForArrivals(from: conversation.jid, accountID: accountID)
        let conversationID = conversation.id
        let lookup = enqueueOperation(in: conversationID, accountID: accountID) { [self] in
            try await transcripts.findMessage(id: messageID, conversationID: conversationID)
        }
        return try await lookup.value ?? nil
    }

    /// The chat `conversation` as stored now, with `message`, the one a held action changes, if any, as `settledMessage` reads
    /// it. Nil when the action would go out in the clear now, since neither the chat nor the message is encrypted, and when
    /// the chat is gone. A message the chat no longer holds comes back as nil, and counts as it was.
    public func storedForHeldAction(
        changing message: ChatMessage?, in conversation: Conversation, accountID: UUID
    ) async throws -> (conversation: Conversation, message: ChatMessage?)? {
        var stored: ChatMessage?
        if let message {
            stored = try await settledMessage(withID: message.id, in: conversation, accountID: accountID)
        }
        // Read last, since the message can take a while and encryption must not be switched off unnoticed meanwhile.
        try await loadConversations(for: accountID)
        guard let conversation = conversationsByAccount[accountID]?.first(where: { $0.id == conversation.id }),
              conversation.encryptionEnabled || (stored ?? message)?.isEncrypted == true else { return nil }
        return (conversation, stored)
    }

    /// `message` as stored in `conversation`, after what arrived there before, since the caller's copy can be from before a
    /// change another device made. One the store does not hold is returned as it is. Never called from an operation of a
    /// queue.
    func storedCopy(of message: ChatMessage, in conversation: Conversation, accountID: UUID) async throws -> ChatMessage {
        await waitForArrivals(from: conversation.jid, accountID: accountID)
        return try await transcripts.findMessage(id: message.id, conversationID: conversation.id) ?? message
    }

    /// `message` and `conversation` as stored now, for a change of the message by its sender. The change is encrypted when
    /// either is, so the text of an encrypted message never goes out in the clear.
    private func storedForChange(
        _ message: ChatMessage, in conversation: Conversation, accountID: UUID
    ) async throws -> (message: ChatMessage, conversation: Conversation) {
        let message = try await storedCopy(of: message, in: conversation, accountID: accountID)
        var conversation = try await storedConversation(conversation, accountID: accountID)
        conversation.encryptionEnabled = conversation.encryptionEnabled || message.isEncrypted
        return (message, conversation)
    }

    /// The id the user's own `message` in `conversation` was sent with, which a correction or a retraction names.
    private func ownStanzaID(of message: ChatMessage, in conversation: Conversation) throws -> String {
        guard message.isOutgoing, let stanzaID = message.stanzaID else { throw ChatServiceError.notOutgoingMessage }
        guard message.conversationID == conversation.id else { throw ChatServiceError.messageNotInConversation }
        return stanzaID
    }
}
