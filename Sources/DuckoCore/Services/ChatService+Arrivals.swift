import DuckoXMPP
import Foundation
import Logging

private let log = Logger(label: "im.ducko.core.chat")

/// How a message that arrives in a chat is taken up once it is stored.
struct ArrivalHandling {
    enum Source {
        /// Received now, from a carbon, or replayed by a room on join.
        case live
        case catchUp
        /// Read from an archive for a chat's older messages.
        case olderHistory
    }

    let source: Source
    /// Whether the message counts as unread when it comes after the chat's read position. For one the user sent from
    /// another device, whether it reads the chat.
    var counts = true
    /// Whether a room replayed the message on join. As with one from catch-up, one that counts then counts even in the
    /// chat in view, whose window reads it once it has shown where the new messages start.
    var isReplayed = false
    /// Whether the account's server kept the message while the user was away, and delivered it before the account's archive
    /// was caught up on. It was missed then, as one from catch-up is, however that ends.
    var isHeld = false
    /// Whether this device sent the message, as with a call placed here. Any other one of the user's came from another of
    /// their devices, where they answered the chat, so one that `counts` reads the chat.
    var isSentHere = false
}

/// A plaintext message on its way to the transcript, live or from a carbon: the stanza it came in, and who sent it when.
struct PlaintextArrival {
    let stanza: XMPPMessage
    let metadata: InboundMessageMetadata
    /// The stanza's body, or the link of the file it shares without one.
    let body: String
    /// What the row names as its sender: the contact's bare JID, or the occupant's nickname in a room or its private
    /// chat.
    let sender: String
    /// Who sent a room's or a room's private message, beyond the nickname `sender` names.
    var roomSender: RoomSenderIdentity?
    let serverID: String?
    var isOutgoing = false
    let sentTime: Date
}

/// What tells whether a message is stored already.
struct MessageIDs {
    /// The id its archive gave it.
    let serverID: String?
    /// The id its sender gave it.
    let stanzaID: String?
    let sentTime: Date
}

/// The row an arriving message was stored as, and whether that row is new or was a notice before.
struct StoredArrival {
    let message: ChatMessage
    var outcome = EncryptedMessageStoreOutcome.inserted
    /// Sending the displayed marker of a message that arrived in the chat in view.
    var marker: Task<Void, Never>?
}

/// A message that was taken up, stored or not. Its displayed marker goes out first. Then it draws attention, unless it
/// `isQuiet`.
struct ArrivalAnnouncement {
    let arrival: StoredArrival
    let conversation: Conversation
    let isQuiet: Bool
}

/// Storing messages that arrive, counting them and moving the read position, each in one operation of its chat's queue.
extension ChatService {
    /// Takes up what arrived live from `peer` once all that arrived from there before is stored. `store` returns the message
    /// to announce, which happens after its turn, since the marker goes over the network. Call it before the first wait, so
    /// the turns follow the order of arrival. The returned task ends once the message is announced.
    func takeUpArrival(
        from peer: BareJID, accountID: UUID, _ store: @escaping @MainActor () async -> ArrivalAnnouncement?
    ) -> Task<Void, Never> {
        let arrival = enqueueOperation(on: .arrivals(ArrivalPeer(accountID: accountID, jid: peer)), accountID: accountID, store)
        return Task {
            guard let announcement = try? await arrival.value ?? nil else { return }
            await announce(announcement)
        }
    }

    /// The row a plaintext message is stored as, its body filtered.
    func transcriptRow(for arrival: PlaintextArrival, in conversation: Conversation, accountID: UUID) async -> ChatMessage {
        let metadata = arrival.metadata
        let replyFallbackRange = metadata.replyFallbackRange(in: arrival.stanza.body)
        let filtered = await filterBody(
            arrival.body, direction: arrival.isOutgoing ? .outgoing : .incoming, accountID: accountID, fallback: conversation.jid,
            isUnstyled: arrival.stanza.isUnstyled, attachments: metadata.attachments, replyFallbackRange: replyFallbackRange
        )
        return ChatMessage(
            id: UUID(),
            conversationID: conversation.id,
            stanzaID: metadata.stanzaID,
            originID: metadata.storedOriginID(in: conversation, isOutgoing: arrival.isOutgoing),
            serverID: arrival.serverID,
            fromJID: arrival.sender,
            roomSender: arrival.roomSender,
            body: filtered.body,
            htmlBody: filtered.htmlBody,
            timestamp: arrival.sentTime,
            isOutgoing: arrival.isOutgoing,
            isDelivered: false,
            isEdited: false,
            type: conversation.type.rawValue,
            replyToID: metadata.replyToID,
            replyToJID: metadata.replyToJID,
            replyFallbackRange: replyFallbackRange,
            attachments: metadata.attachments
        )
    }

    /// Files `message` in `conversation` and draws attention to it, for one that does not arrive as a message, such as a
    /// file sent directly.
    func receiveMessage(_ message: ChatMessage, in conversation: Conversation, accountID: UUID) async {
        guard let announcement = await storeReceivedMessage(message, in: conversation, accountID: accountID) else { return }
        await announce(announcement)
    }

    /// Files a live plaintext message in `conversation` unless `isStored` finds a copy of it there, and returns it to be
    /// announced, quietly for a room's join history, `isReplayed`, and for the user's own message from another device.
    /// `didStore` runs once it is stored. It can count as unread only when `counts`. `isHeld` tells that the account's server
    /// kept it while the user was away. One that could not be stored is announced too.
    func storeReceivedMessage(
        _ message: ChatMessage, in conversation: Conversation, accountID: UUID, isReplayed: Bool = false, isHeld: Bool = false, counts: Bool = true,
        didStore: @escaping @MainActor () -> Void = {}, unlessStored isStored: @escaping @MainActor () async -> Bool = { false }
    ) async -> ArrivalAnnouncement? {
        let handling = ArrivalHandling(source: .live, counts: counts, isReplayed: isReplayed, isHeld: isHeld)
        let isQuiet = isReplayed || message.isOutgoing
        do {
            let arrival = try await runArrival(of: message, in: conversation, accountID: accountID, handling) { [self] in
                guard await !isStored() else { return nil }
                try await transcripts.appendMessage(message)
                didStore()
                return StoredArrival(message: message)
            }
            return arrival.map { ArrivalAnnouncement(arrival: $0, conversation: conversation, isQuiet: isQuiet) }
        } catch {
            log.warning("Could not store a message")
            log.debug("Could not store a message: \(error)")
            return ArrivalAnnouncement(arrival: StoredArrival(message: message), conversation: conversation, isQuiet: isQuiet)
        }
    }

    /// Waits for the displayed marker of the message to go out, then draws attention to it unless it is quiet.
    private func announce(_ announcement: ArrivalAnnouncement) async {
        await announcement.arrival.marker?.value
        guard !announcement.isQuiet else { return }
        // Read again, so a mute that completed while the message was stored keeps it quiet.
        onIncomingMessage?(announcement.arrival.message, current(announcement.conversation))
    }

    /// Takes up `message` on `conversation`'s queue. `store` looks for a copy of it and stores it, returning nil when
    /// there is one, so nothing comes between the two. The message is then recorded on the conversation and shown.
    ///
    /// Some messages show only once the catch-up on their archive ends, so the chat never shows a gap. One from
    /// catch-up does, and so does what a room replays on join and what the account's server held, since the archive can
    /// have older ones. A live message that comes after one that waits does too.
    ///
    /// Whether the chat is in view is looked at once, after the message was recorded. There, the read position moves to
    /// the message and a live one gets its displayed marker. Elsewhere it is counted, as is one missed while the
    /// account was away, or one that waits to be shown. The read position also moves to the message when another device
    /// was read up to it, and to one that `counts` when the user sent it from there. A call they placed there moves it only
    /// to the message before.
    ///
    /// Returns nil for a copy, for a message whose room, or for an archived one whose chat, is gone, and when the
    /// account was deleted before.
    func runArrival(
        of message: ChatMessage, in conversation: Conversation, accountID: UUID, _ handling: ArrivalHandling,
        store: @escaping @MainActor () async throws -> StoredArrival?
    ) async throws -> StoredArrival? {
        let operation = enqueueOperation(in: conversation.id, accountID: accountID) { [self] () -> StoredArrival? in
            let waitsForCatchUp = switch handling.source {
            case .live:
                (handling.isReplayed || handling.isHeld || caughtUpMessages[conversation.id] != nil) && isCatchingUp(on: conversation)
            case .catchUp: true
            case .olderHistory: false
            }
            var isStored = false
            if waitsForCatchUp {
                caughtUpMessages[conversation.id, default: []].insert(message.id)
            }
            defer {
                // A copy, or a notice that was filled in, leaves nothing the messages after it would have to wait for.
                if waitsForCatchUp, !isStored { stopWaiting(message.id, in: conversation.id) }
            }
            guard var arrival = try await store(), await record(arrival, in: conversation, handling, accountID: accountID) else { return nil }
            isStored = arrival.message.id == message.id
            let message = arrival.message
            if conversation.id == activeConversationID, !((waitsForCatchUp || handling.isReplayed || handling.isHeld) && handling.counts) {
                if handling.source == .live, !message.isOutgoing {
                    // Not waited for here, since it goes over the network.
                    arrival.marker = Task { await self.sendDisplayedMarkerIfNeeded(for: message, in: conversation, accountID: accountID) }
                }
                await moveReadPosition(to: message, in: conversation.id, isReadHere: true)
            } else if message.isOutgoing {
                if handling.counts, !handling.isSentHere {
                    await readUpToAnswer(message, in: conversation.id)
                }
            } else if handling.counts, handling.source != .catchUp {
                await updateUnreadCount(in: conversation.id, publishes: handling.source == .live) { $0.countUnread(message) }
            }
            let isPositionElsewhere = message.serverID != nil && message.serverID == positionReadElsewhere(in: conversation)?.stanzaID
            let isMarkedElsewhere = takeMarkElsewhere(of: message, in: conversation)
            if isPositionElsewhere || isMarkedElsewhere {
                await moveReadPosition(to: message, in: conversation.id, isReadHere: false)
            }
            return arrival
        }
        return try await operation.value ?? nil
    }

    private func stopWaiting(_ messageID: UUID, in conversationID: UUID) {
        caughtUpMessages[conversationID]?.remove(messageID)
        if caughtUpMessages[conversationID]?.isEmpty == true {
            caughtUpMessages[conversationID] = nil
        }
    }

    /// Records a stored message on its conversation and refreshes the chat. Returns false when the message was not kept
    /// because its room, or for an archived one its chat, is gone.
    private func record(_ arrival: StoredArrival, in conversation: Conversation, _ handling: ArrivalHandling, accountID: UUID) async -> Bool {
        do {
            switch handling.source {
            case .live:
                return try await recordStoredMessage(arrival.message, in: conversation, accountID: accountID)
            case .catchUp, .olderHistory:
                // One missed counts wherever the chat is, so that goes into the same update.
                let counts = handling.source == .catchUp && handling.counts
                guard try await recordArchivedMessage(arrival.message, in: conversation.id, counts: counts) else { return false }
            }
        } catch {
            log.warning("Could not record a stored message on its conversation")
            log.debug("Could not record a stored message on conversation \(conversation.id): \(error)")
        }
        // Archived messages show all at once, when their catch-up ends or whoever asked for older ones has the whole page,
        // unless one filled in a notice.
        if handling.source == .live || arrival.outcome != .inserted {
            await messagesChanged(in: conversation.id)
        }
        return true
    }

    /// Updates an existing conversation for an archived message the transcript already holds, without publishing it, and
    /// counts the message when it `counts` and is unread. A live message as new as this one keeps its preview, which can be
    /// the decrypted text of the archive's undecryptable copy. Returns false for a conversation deleted meanwhile, which
    /// stays deleted, transcript included.
    private func recordArchivedMessage(_ message: ChatMessage, in conversationID: UUID, counts: Bool) async throws -> Bool {
        let updated = try await store.updateConversation(conversationID) {
            $0.recordLastMessage(message, winsTies: false)
            if counts {
                $0.countUnread(message)
            }
        }
        guard updated == nil else { return true }
        try? await transcripts.deleteTranscripts(for: conversationID)
        return false
    }

    /// Makes `change` to the conversation's unread count, which shows at once when it `publishes`.
    func updateUnreadCount(in conversationID: UUID, publishes: Bool, _ change: @Sendable (inout Conversation) -> Void) async {
        do {
            let updated = try await store.updateConversation(conversationID, change)
            if publishes, let updated {
                updateCachedConversation(updated)
            }
        } catch {
            log.warning("Could not update an unread count")
            log.debug("Could not update the unread count of conversation \(conversationID): \(error)")
        }
    }

    // MARK: - Storing

    /// Stores a message this device sends and updates its conversation.
    func persistMessage(_ message: ChatMessage, in conversation: Conversation, accountID: UUID) async throws {
        try await transcripts.appendMessage(message)
        _ = try await recordStoredMessage(message, in: conversation, accountID: accountID)
    }

    /// Updates the conversation for a message the transcript already holds, and publishes it. Returns `false` when the
    /// message was not kept because its room is gone.
    private func recordStoredMessage(_ message: ChatMessage, in conversation: Conversation, accountID: UUID) async throws -> Bool {
        // Only what this message changes is written to the conversation's row. The caller's copy was taken before its
        // own awaits, and writing all of it back would undo what another handler stored meanwhile, such as encryption
        // that the contact's previous message switched on. The row's last message stays when this one is older, and the
        // check runs inside the store's update, so no other writer can slip in between.
        let updated = try await store.updateConversation(conversation.id) { $0.recordLastMessage(message, winsTies: true) }
        if updated == nil {
            // The row went away while this message was on its way. A chat the user deleted starts again with it. A
            // room that was deleted does not come back for a straggler, and what was just written for it goes too:
            // without its row, no later cleanup would find it.
            guard conversation.type == .chat else {
                try? await transcripts.deleteTranscripts(for: conversation.id)
                return false
            }
            var created = conversation
            created.recordLastMessage(message, winsTies: true)
            try await store.upsertConversation(created)
        }

        try await setConversations(store.fetchConversations(for: accountID), for: accountID)

        await messagesChanged(in: conversation.id)
        return true
    }

    // MARK: - Copies

    /// Whether `conversation` stores a message the user sent, under the id its archive gave it or the one the user's
    /// sending device did, as `isStoredCopy` compares the two. In a chat with the account's own address, the copy the
    /// server delivered back is stored as received.
    func isStoredSent(_ ids: MessageIDs, in conversation: Conversation, accountID: UUID) async -> Bool {
        let isOwnChat = conversation.isDirectChat && conversation.jid == resolvedAccountJID(for: accountID)
        return await isStoredCopy(ids, in: conversation.id) { $0.isOutgoing || isOwnChat }
    }

    /// Whether `conversationID` stores a 1:1 message received from `jid`. When a `serverID` is present it is the *only*
    /// key — falling through to `(stanzaID, fromJID)` would mis-dedup against a stale archive entry whose `stanzaID`
    /// collides (e.g. a CLI peer that restarted and reset its sequential id counter). Fallback path only when no
    /// XEP-0359 stamp is present.
    func isStoredIncoming(serverID: String?, stanzaID: String?, from jid: BareJID, in conversationID: UUID) async -> Bool {
        if let serverID {
            return await isStored(serverID: serverID, in: conversationID)
        }
        guard let stanzaID else { return false }
        return await (try? transcripts.messageExists(stanzaID: stanzaID, fromJID: jid.description, as: nil, conversationID: conversationID)) ?? false
    }

    /// Whether `conversationID`, a room or a private chat with one of its occupants, stores a message that `sender` sent
    /// as `author` describes. The id its archive gave it finds it in either direction, since catch-up can have confirmed
    /// the user's own message under another occupant id. By its own id, only a stored message from the same sender is a
    /// copy, since another occupant can take the nickname and reuse a message id. The user's own echoes are told apart
    /// before this.
    func isStoredRoomMessage(_ ids: MessageIDs, from sender: String, as author: RoomAuthorIdentity?, in conversationID: UUID) async -> Bool {
        let roomSender = author.map(RoomSenderIdentity.init)
        return await isStoredCopy(ids, in: conversationID) { $0.isReceived(from: sender, as: roomSender) }
    }

    /// Whether `conversationID` stores a message under the archive's id, or one that `isCandidate` under the message's own.
    /// A client that starts its ids over gives one out again, so two messages whose archive ids differ are two, unless
    /// they were sent in the same second: Openfire archives a room message under another id than its live copy carries.
    func isStoredCopy(_ ids: MessageIDs, in conversationID: UUID, where isCandidate: (ChatMessage) -> Bool) async -> Bool {
        if let serverID = ids.serverID, await isStored(serverID: serverID, in: conversationID) { return true }
        guard let stanzaID = ids.stanzaID,
              let stored = try? await transcripts.findMessages(stanzaID: stanzaID, conversationID: conversationID) else { return false }
        return stored.contains {
            isCandidate($0)
                && (ids.serverID == nil || $0.serverID == nil || $0.timestamp.wholeSeconds == ids.sentTime.wholeSeconds)
        }
    }

    /// Whether `conversationID` stores a message, sent or received, under the id its archive gave it.
    func isStored(serverID: String, in conversationID: UUID) async -> Bool {
        await (try? transcripts.messageExists(serverID: serverID, conversationID: conversationID)) ?? false
    }
}
