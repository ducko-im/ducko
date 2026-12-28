import DuckoXMPP
import Foundation

extension ChatService {
    /// What tells a copy of a room message apart as the user's once the room's features are known. Where the room
    /// advertises occupant ids, that is the user's own occupant id. Without them, it is the account's real JID where
    /// the copy shows one, and otherwise the user's nickname.
    struct OwnRoomIdentity {
        let supportsOccupantIDs: Bool
        let occupantID: String?
        let realJID: BareJID?
        let nickname: String?

        /// Whether `message`, a copy of a room message that `author` describes, comes from the user.
        func isSender(of message: XMPPMessage, author: RoomAuthorIdentity?) -> Bool {
            guard case let .full(occupant) = message.from else { return false }
            if supportsOccupantIDs {
                return author?.occupantID != nil && author?.occupantID == occupantID
            }
            if let realJID = author?.realJID { return realJID == self.realJID }
            return occupant.resourcePart == nickname
        }
    }

    /// The user in `room`, where `supportsOccupantIDs` tells whether the room advertises occupant ids, reading only what
    /// `OwnRoomIdentity` compares for it.
    func ownRoomIdentity(in room: BareJID, supportsOccupantIDs: Bool, accountID: UUID) async -> OwnRoomIdentity {
        if supportsOccupantIDs {
            return await OwnRoomIdentity(supportsOccupantIDs: true, occupantID: ownOccupantID(inRoom: room, accountID: accountID), realJID: nil, nickname: nil)
        }
        return await OwnRoomIdentity(
            supportsOccupantIDs: false, occupantID: nil, realJID: resolvedAccountJID(for: accountID), nickname: ownNickname(inRoom: room, accountID: accountID)
        )
    }

    /// The occupant id `room` gave the user's own presence, kept whether or not the room advertises them. The room
    /// module's comes first, and the one stored when the room last confirmed a join stands in, such as before a rejoin
    /// confirms. A room keeps an occupant's id stable (XEP-0421), so the stored one stays the user's.
    func ownOccupantID(inRoom room: BareJID, accountID: UUID) async -> String? {
        if let occupantID = accountService?.roomModule(for: accountID)?.ownOccupantID(in: room) { return occupantID }
        let stored = try? await store.fetchConversation(jid: room.description, type: .groupchat, accountID: accountID, importSourceJID: nil)
        return stored?.roomOccupantID
    }

    /// Whether `message`, which a room relays live, comes from the user. `author` is who sent it as the room's module
    /// saw it. Where the room's features are known, `OwnRoomIdentity` decides. Where they are unknown, an undelayed
    /// message under the nickname the room confirmed as the user's is theirs, since no one else holds that nickname
    /// meanwhile. Otherwise it must come under the user's nickname and match a stored message of theirs, as `ownRow`
    /// matches it. `sentTime` is when it was sent as its stamp names it.
    func isOwnRoomEcho(
        _ message: XMPPMessage, ofEncrypted isEncrypted: Bool = false, body: String, author: RoomAuthorIdentity?, sentAt sentTime: Date, accountID: UUID
    ) async -> Bool {
        guard case let .full(occupant) = message.from else { return false }
        let room = occupant.bareJID
        if let supportsOccupantIDs = author?.roomSupportsOccupantIDs {
            return await ownRoomIdentity(in: room, supportsOccupantIDs: supportsOccupantIDs, accountID: accountID).isSender(of: message, author: author)
        }
        if !message.isDelayed, occupant.resourcePart == accountService?.roomModule(for: accountID)?.confirmedNickname(in: room) { return true }
        guard await occupant.resourcePart == ownNickname(inRoom: room, accountID: accountID) else { return false }
        return await ownRow(
            echoedBy: InboundMessageMetadata(message), ofEncrypted: isEncrypted, body: body, sentAt: sentTime, in: room, accountID: accountID
        ) != nil
    }

    /// Records that the room has the user's own message `row`, which it echoed: by `serverID`, the stanza-id the room
    /// stamped on the echo, or as acknowledged when the echo carries none that is trusted and nothing else proved it yet. A
    /// row that has a server id keeps it.
    func recordEcho(of row: ChatMessage, serverID: String?) async throws {
        guard row.serverID == nil else { return }
        if let serverID {
            try await recordServerID(serverID, on: row)
        } else if row.deliveryState == nil {
            try await recordAcknowledgement(ofMessage: row.id, in: row.conversationID)
        }
    }

    /// The row stored in `room`'s conversation for the user's own message that the room echoes, as the overload that takes
    /// a `conversationID` matches it.
    func ownRow(
        echoedBy metadata: InboundMessageMetadata, ofEncrypted isEncrypted: Bool = false, body: String, sentAt sentTime: Date, in room: BareJID,
        accountID: UUID
    ) async -> ChatMessage? {
        guard let conversation = try? await store.fetchConversation(jid: room.description, type: .groupchat, accountID: accountID, importSourceJID: nil)
        else { return nil }
        return try? await ownRow(echoedBy: metadata, ofEncrypted: isEncrypted, body: body, sentAt: sentTime, conversationID: conversation.id)
    }

    /// The row stored in the room's conversation `conversationID` for the user's own message that `metadata` is a copy of,
    /// either as the room relays it or from its archive. The room can give the copy an id of its own, so the copy is
    /// matched by its origin-id, else its message id.
    ///
    /// A plaintext copy also matches on the body, since a gateway to IRC relays each line of a message as one of its own,
    /// all under one origin-id. An encrypted copy matches on `isEncrypted` instead, since the row stores the plaintext and
    /// the copy carries none. An edited or retracted row matches either without that, since it no longer has the body the copy
    /// carries.
    ///
    /// A row that has a server id matches only by an origin-id, since a client can start its message ids over. The copy's
    /// server id can be another one: Openfire archives a room message under another id than its live copy carries. When
    /// such a row was edited or retracted, the copy must also be sent, at `sentTime`, about when the row was, as `isCopy`
    /// tells.
    ///
    /// Looks among the newest messages first, where a live echo finds its row, since `findMessages` can read the whole
    /// transcript. `findMessages` returns every candidate, so a stanza ID collision can't hide the row behind an older,
    /// wrong one.
    func ownRow(
        echoedBy metadata: InboundMessageMetadata, ofEncrypted isEncrypted: Bool, body: String, sentAt sentTime: Date, conversationID: UUID
    ) async throws -> ChatMessage? {
        guard let id = metadata.originOrStanzaID else { return nil }
        func isMatch(_ candidate: ChatMessage) -> Bool {
            guard candidate.originOrStanzaID == id, candidate.isOutgoing, candidate.serverID == nil || metadata.originID != nil else { return false }
            // A message the user retracted must stay gone, not come back as a new one.
            if candidate.isRetracted || candidate.isEdited {
                return candidate.serverID == nil || Self.isCopy(sentAt: sentTime, of: candidate)
            }
            return isEncrypted ? candidate.isEncrypted : candidate.body == body
        }
        let recent = try await transcripts.fetchMessages(for: conversationID, before: nil, limit: Self.sentLookback)
        if let match = recent.first(where: isMatch) { return match }
        return try await transcripts.findMessages(stanzaOrOriginID: id, conversationID: conversationID).first(where: isMatch)
    }

    /// Whether a message sent at `sentTime` under the origin-id of `row` is a copy of it, when its text cannot tell. Anyone
    /// in the room can use the origin-id again, and what they write under it must not go unseen. A copy is sent about when
    /// the row was, give or take the clocks of this device and the server and the time a message waits to be sent.
    private static func isCopy(sentAt sentTime: Date, of row: ChatMessage) -> Bool {
        abs(row.timestamp.timeIntervalSince(sentTime)) <= 60 * 60
    }

    /// Whether `conversation` stores the user's own plaintext room message that `metadata` and `body` are a copy of.
    /// `ownRow` finds it, or `recordAlteredCopy` when the room altered it. Otherwise the server id in `ids` does, and for a
    /// copy without an origin-id also the message id, as `isStoredCopy` compares them.
    func isStoredOwnRoomMessage(_ ids: MessageIDs, _ metadata: InboundMessageMetadata, body: String, in conversation: Conversation) async -> Bool {
        let row = try? await ownRow(echoedBy: metadata, ofEncrypted: false, body: body, sentAt: ids.sentTime, conversationID: conversation.id)
        if row != nil { return true }
        if await recordAlteredCopy(metadata, sentAt: ids.sentTime, in: conversation) { return true }
        return await isStoredCopy(ids, in: conversation.id) { $0.isOutgoing && metadata.originID == nil }
    }

    /// Whether `metadata`, sent at `sentTime`, belongs to a copy of a message this device sent to the room `conversation`.
    /// This is for a copy whose row `ownRow` does not find, since the room altered the text or split it into lines. The
    /// copy proves that the room has the message, which is recorded on the row. The row gets no server id, since each line
    /// has one of its own. Only the row of a message sent here has no `roomSender`, so another line of a message from
    /// another device is not taken for one.
    func recordAlteredCopy(_ metadata: InboundMessageMetadata, sentAt sentTime: Date, in conversation: Conversation) async -> Bool {
        guard let originID = metadata.originID,
              let stored = try? await transcripts.findMessages(stanzaID: originID, conversationID: conversation.id),
              let row = stored.first(where: {
                  $0.isOutgoing && $0.serverID == nil && $0.roomSender == nil && Self.isCopy(sentAt: sentTime, of: $0)
              }) else { return false }
        try? await recordEcho(of: row, serverID: nil)
        return true
    }

    /// Records `serverID` on the user's own message that `metadata` is a copy of, when nothing proved yet that the server
    /// has it, and returns whether it did. This is for a copy that is not told apart as the user's, since the room
    /// can have given the user a new occupant id since. A message confirms once: a further copy under the same id is
    /// another occupant's. Being confirmed gives the copy's sender no right to change the message.
    func confirmOwnMessage(
        echoedBy metadata: InboundMessageMetadata, ofEncrypted isEncrypted: Bool = false, body: String, sentAt sentTime: Date, serverID: String,
        in conversation: Conversation
    ) async -> Bool {
        let confirmation = enqueueOperation(in: conversation.id, accountID: conversation.accountID) { [self] in
            guard let row = try await ownRow(
                echoedBy: metadata, ofEncrypted: isEncrypted, body: body, sentAt: sentTime, conversationID: conversation.id
            ), row.deliveryState == nil else { return false }
            try await recordServerID(serverID, on: row)
            return true
        }
        return await (try? confirmation.value) == true
    }

    /// Records the server id assigned to `row`, a message stored without one, such as the user's own room message,
    /// which was stored before it was sent.
    func recordServerID(_ serverID: String, on row: ChatMessage) async throws {
        try await transcripts.appendAmendment(
            TranscriptAmendment(action: .serverIDAssigned, targetMessageID: row.id, serverID: serverID),
            conversationID: row.conversationID
        )
        await messagesChanged(in: row.conversationID)
        queuePositionReadElsewhere(named: serverID, in: row.conversationID)
    }
}
