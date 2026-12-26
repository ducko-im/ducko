import DuckoXMPP
import Foundation
import Logging

private let log = Logger(label: "im.ducko.core.chat")

/// Emoji reactions to messages (XEP-0444). A reaction draws no attention, counts nothing as unread and leaves the chat's
/// place and preview alone.
extension ChatService {
    /// Applies the reactions that `message`, received live, carries. `roomAuthor` is who sent it in a room or a room's
    /// private chat.
    func handleMessageReacted(_ message: XMPPMessage, roomAuthor: RoomAuthorIdentity?, accountID: UUID) async {
        guard let from = message.from else { return }
        let sentTime: Date
        let delayedTime: Date?
        // Read before the first wait, since the subject that ends a room's join history can be handled meanwhile.
        if message.messageType == .groupchat {
            let arrival = roomArrival(of: message, in: from.bareJID, accountID: accountID)
            (sentTime, delayedTime) = (arrival.sentTime, arrival.delayedTime)
        } else {
            let arrival = directArrival(of: message, accountID: accountID)
            (sentTime, delayedTime) = (arrival.sentTime, arrival.delayedTime)
        }
        _ = await applyAmendment(
            carriedBy: message, chatWith: from, sentAt: sentTime, delayedTime: delayedTime, roomAuthor: roomAuthor, isDecrypted: false,
            accountID: accountID
        )
    }

    /// Makes `emojis` what the sender of `amendment` has on the message it names, in one operation of `conversation`'s
    /// queue, so no other reaction to the message is stored in between. `message` is the stanza the reaction came in.
    /// Anyone in the chat may react to any of its messages, and also in the clear to an encrypted one.
    ///
    /// One that arrived just now is its sender's newest, whatever the clocks say. Any other one replaces what is stored
    /// only when `replacesWhenReadLater` holds.
    func applyReaction(
        _ amendment: MessageAmendment, emojis: [String], carriedBy message: XMPPMessage, in conversation: Conversation, accountID: UUID
    ) async -> AmendmentOutcome {
        let metadata = InboundMessageMetadata(message)
        let operation = enqueueOperation(in: conversation.id, accountID: accountID) { [self] () -> AmendmentOutcome in
            guard let reactor = await reactor(sending: amendment.sender, in: conversation, accountID: accountID) else {
                log.info("Ignored a reaction whose sender cannot be told apart")
                log.debug("The ignored reaction came from \(amendment.from)")
                return .ignored
            }
            // What came of one sent from here is stored when its send ends and undone when it is refused.
            if reactor.isOwn, let id = metadata.originID ?? metadata.stanzaID, sentReactions[accountID]?[id] != nil { return .ignored }
            guard let target = try await reactionTarget(named: amendment.originalID, in: conversation) else { return .messageNotFound }
            guard !target.isRetracted else { return .ignored }
            var reaction = MessageReaction(
                reactor: reactor, emojis: ReactionEmoji.receivedSet(emojis), timestamp: amendment.delayedTime ?? amendment.timestamp,
                stanzaID: metadata.originID ?? metadata.stanzaID
            )
            if let stored = target.reactions.first(where: { $0.reactor.isSame(as: reactor) }) {
                if amendment.delayedTime == nil {
                    reaction.timestamp = max(reaction.timestamp, stored.timestamp)
                } else if !reaction.replacesWhenReadLater(stored) {
                    return .ignored
                }
            }
            try await store(reaction, onMessage: target.id, in: conversation.id)
            return .applied(target.id)
        }
        do {
            return try await operation.value ?? .ignored
        } catch {
            log.warning("Could not store a reaction")
            log.debug("Could not store a reaction to message \(amendment.originalID): \(error)")
            return .messageNotFound
        }
    }

    /// Stores `reaction` as what its reactor has on the message `messageID`.
    func store(_ reaction: MessageReaction, onMessage messageID: UUID, in conversationID: UUID) async throws {
        try await transcripts.appendAmendment(
            TranscriptAmendment(action: .react, targetMessageID: messageID, timestamp: reaction.timestamp, reaction: reaction),
            conversationID: conversationID
        )
        await messagesChanged(in: conversationID)
    }

    /// The message of `conversation` a reaction names: by the stanza-id the room assigned to it in a room, else by its own
    /// id. A client that starts its ids over can give one out again, so the newest message with it is meant.
    private func reactionTarget(named id: String, in conversation: Conversation) async throws -> ChatMessage? {
        if conversation.type == .groupchat {
            return try await transcripts.findMessage(serverID: id, conversationID: conversation.id)
        }
        return try await transcripts.findMessages(stanzaID: id, conversationID: conversation.id).max { $0.timestamp < $1.timestamp }
    }

    /// Who `sender` is among those who can react in `conversation`: the user or the contact in a 1:1 chat, else the user or
    /// an occupant of the room. Nil for anyone else.
    private func reactor(sending sender: AmendmentSender, in conversation: Conversation, accountID: UUID) async -> Reactor? {
        let isFromAccount = isOwnMessage(from: sender.from, accountID: accountID)
        if conversation.isDirectChat {
            guard isFromAccount || sender.from.bareJID == conversation.jid else { return nil }
            return Reactor(isOwn: isFromAccount, address: sender.from.bareJID.description)
        }
        // The server authenticates the account's address, and what comes from it never passed through the room.
        if conversation.type == .chat, isFromAccount {
            return Reactor(isOwn: true, address: sender.from.bareJID.description)
        }
        guard case let .full(occupant) = sender.from, occupant.bareJID == conversation.jid else { return nil }
        return await roomReactor(sender.roomAuthor, nickname: occupant.resourcePart, in: conversation, accountID: accountID)
    }

    /// The occupant `author` of `conversation`'s room, told apart by the occupant id alone where the room advertises them,
    /// else by the real JID in a non-anonymous room. Nil where neither tells, or the room's features are unknown, since
    /// another occupant can hold the nickname. Also nil in a room whose occupant id for the user is unknown, where the
    /// user's own reaction would pass for someone else's.
    private func roomReactor(_ author: RoomAuthorIdentity?, nickname: String, in conversation: Conversation, accountID: UUID) async -> Reactor? {
        guard let author, let supportsOccupantIDs = author.roomSupportsOccupantIDs else { return nil }
        let room = conversation.jid
        if supportsOccupantIDs {
            let ownOccupantID = await ownOccupantID(inRoom: room, accountID: accountID)
            guard let occupantID = author.occupantID, ownOccupantID != nil || conversation.type == .chat else { return nil }
            return Reactor(isOwn: occupantID == ownOccupantID, address: nickname, identity: RoomSenderIdentity(occupantID: occupantID))
        }
        guard let realJID = author.realJID, roomAdvertises(XMPPNamespaces.mucNonAnonymous, room: room, accountID: accountID) else { return nil }
        return Reactor(
            isOwn: realJID == resolvedAccountJID(for: accountID), address: nickname, identity: RoomSenderIdentity(realJID: realJID.description)
        )
    }
}

private extension MessageReaction {
    /// Whether this one, which did not arrive just now, replaces `stored`, its sender's stored one. An older one does not,
    /// and neither does a copy: the stanza that is stored, or the same set of the same time. Times compare to the second,
    /// the precision transcripts keep.
    func replacesWhenReadLater(_ stored: MessageReaction) -> Bool {
        if let stanzaID, stanzaID == stored.stanzaID { return false }
        guard timestamp.wholeSeconds == stored.timestamp.wholeSeconds else { return timestamp.wholeSeconds > stored.timestamp.wholeSeconds }
        return Set(emojis.map(ReactionEmoji.key(of:))) != Set(stored.emojis.map(ReactionEmoji.key(of:)))
    }
}
