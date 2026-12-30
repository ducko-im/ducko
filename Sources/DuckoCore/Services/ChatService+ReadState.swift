import DuckoXMPP
import Foundation
import Logging

private let log = Logger(label: "im.ducko.core.chat")

/// What a `ChatQueue` puts in order.
enum ChatQueueKey: Hashable {
    /// What is stored in the conversation with this id, and the moves of its read position.
    case conversation(UUID)
    /// The messages and changes that arrive live from one side, in the order they arrived.
    case arrivals(ArrivalPeer)
}

/// Whose messages and changes wait in one line: a contact's, or a room's, whose private chats share its address.
struct ArrivalPeer: Hashable {
    let accountID: UUID
    let jid: BareJID
}

/// Operations handled one after another.
struct ChatQueue {
    /// Tells this queue apart from one put in its place after the account was deleted.
    let id = UUID()
    let accountID: UUID?
    /// The last operation queued.
    var tail: Task<Void, Never>?
    /// The operations queued and not yet ended, the running one included.
    var pending = 0
    /// The peer's resources that went offline while its messages waited here, each with its place among the arrivals. Such a
    /// message must not lock the chat to a resource that is gone.
    var goneResources: [String: UInt64] = [:]
}

/// The messages that arrive in a chat, its unread count and its read position are handled in one queue per chat, so a
/// message is never looked up and stored while another copy of it is, and the count follows the messages stored.
/// Reactions and corrections are stored in it too, the user's own included. So are the retractions that arrive, from another
/// of the user's devices too, and a moderator's. Messages this device sends and the retractions it sends are stored outside
/// it.
///
/// What arrives live waits in the queue of its `ArrivalPeer` before that, since the chat it belongs in is known only after
/// store reads. An operation there ends once its message or change is stored, so a change finds the message right before it.
/// It takes what the session tells from `SessionFacts`, since a disconnect or a rejoin can have taken that away by its turn.
///
/// Only the entry points queue. An operation in an arrivals queue may wait for one of its chat's queue. Apart from that, an
/// operation never waits for another one, nor for the network.
extension ChatService {
    // MARK: - Queue

    /// Runs `operation` on the conversation's queue, as `enqueueOperation(on:accountID:_:)` does.
    func enqueueOperation<T: Sendable>(
        in conversationID: UUID, accountID: UUID?, _ operation: @escaping @MainActor () async throws -> T
    ) -> Task<T?, any Error> {
        enqueueOperation(on: .conversation(conversationID), accountID: accountID, operation)
    }

    /// Runs `operation` on the queue `key` names, once the operations queued before it ended. It runs to its end
    /// even when its caller is cancelled or the account disconnects, since a message it stores may come from nowhere
    /// else. Nil when the account was deleted before it started.
    func enqueueOperation<T: Sendable>(
        on key: ChatQueueKey, accountID: UUID?, _ operation: @escaping @MainActor () async throws -> T
    ) -> Task<T?, any Error> {
        var queue = chatQueues[key] ?? ChatQueue(accountID: accountID)
        let previous = queue.tail
        let queueID = queue.id
        let task = Task { () async throws -> T? in
            await previous?.value
            defer { self.finishOperation(on: key, queueID: queueID) }
            guard self.chatQueues[key]?.id == queueID else { return nil }
            return try await operation()
        }
        queue.tail = Task { _ = await task.result }
        queue.pending += 1
        chatQueues[key] = queue
        return task
    }

    /// Ends one operation on the queue, which goes once none is left.
    private func finishOperation(on key: ChatQueueKey, queueID: UUID) {
        guard var queue = chatQueues[key], queue.id == queueID else { return }
        queue.pending -= 1
        chatQueues[key] = queue.pending == 0 ? nil : queue
    }

    /// Waits until what arrived from `peer` so far is stored, but not for what arrives meanwhile. Never called from an
    /// operation of a queue.
    func waitForArrivals(from peer: BareJID, accountID: UUID) async {
        await chatQueues[.arrivals(ArrivalPeer(accountID: accountID, jid: peer))]?.tail?.value
    }

    /// Waits until no operation is queued.
    func finishQueuedOperations() async {
        while let tail = chatQueues.values.first?.tail {
            await tail.value
        }
    }

    /// Waits until what is queued for the account now has ended, but not for what is queued meanwhile. Never called from an
    /// operation of a queue.
    func finishQueuedOperations(accountID: UUID) async {
        for tail in chatQueues.values.filter({ $0.accountID == accountID }).compactMap(\.tail) {
            await tail.value
        }
    }

    /// Drops the account's operations that have not started and waits for the ones that have, so nothing is stored for the
    /// account afterwards.
    func endQueuedOperations(accountID: UUID) async {
        while true {
            let tails = chatQueues.values.filter { $0.accountID == accountID }.compactMap(\.tail)
            guard !tails.isEmpty else { return }
            dropQueuedOperations(accountID: accountID)
            for tail in tails {
                await tail.value
            }
        }
    }

    /// Drops a deleted account's operations that have not started.
    func dropQueuedOperations(accountID: UUID) {
        chatQueues = chatQueues.filter { $0.value.accountID != accountID }
    }

    // MARK: - Reading Here

    /// Where the chat's unread messages start, once the messages now arriving in it are stored and counted: the first one,
    /// and how many of its newest messages reach back to it. Nil when nothing in it is unread. Messages that arrive after
    /// the call are not waited for, since under a steady flow of them that would never end.
    public func unreadStart(in conversationID: UUID) async -> (messageID: UUID, messageCount: Int)? {
        guard let accountID = openConversations.first(where: { $0.id == conversationID })?.accountID else { return nil }
        // On the queue, so no message is stored and counted between reading the count and the messages.
        let lookUp = enqueueOperation(in: conversationID, accountID: accountID) { [self] in
            // As stored, since catch-up publishes its counts only when it ends.
            try await messagesSinceUnreadStart(of: storedConversation(id: conversationID, accountID: accountID))
        }
        guard let messages = try? await lookUp.value, let start = messages.last else { return nil }
        return (start.id, messages.count)
    }

    /// The stored messages from the newest back to the first unread one, which comes last. Empty when nothing is unread.
    private func messagesSinceUnreadStart(of conversation: Conversation) async -> [ChatMessage] {
        guard conversation.unreadCount > 0 else { return [] }
        let position = conversation.readPosition
        let rows = await newestMessages(in: conversation.id, readingFirst: max(20, conversation.unreadCount)) { rows, isWhole in
            // The count can be higher than what is unread, since a notice filled in later counts twice.
            let later = rows.prefix { row in
                position.map { row.id != $0.messageID && row.timestamp.wholeSeconds >= $0.timestamp.wholeSeconds } ?? true
            }
            let received = later.indices.filter { later[$0].countsWhenReceived }
            if let start = received.dropFirst(conversation.unreadCount - 1).first { return start }
            // The read position was reached, and with nothing received after it, that is where to stop.
            if later.count < rows.count { return received.last ?? later.count }
            return isWhole ? received.last : nil
        }
        guard let rows, let start = rows.last, conversation.countsAsUnread(start) else { return [] }
        return rows
    }

    /// Stores `amendment`, which retracts `message`, unless it adds nothing, and returns whether it did. The message no longer
    /// counts when it was unread. Called within the conversation's queue. The count shows at once unless `publishesCount` is
    /// false, for a catch-up that publishes its counts when it ends.
    func storeRetraction(
        _ amendment: TranscriptAmendment, of message: ChatMessage, in conversationID: UUID, accountID: UUID, publishesCount: Bool
    ) async throws -> Bool {
        // A room repeats its retractions on join, as does an archive that is read again.
        let isNewlyMarked = amendment.isFromUntrustedDevice == true && !message.isFromUntrustedDevice
        guard !message.isRetracted || isNewlyMarked else { return false }
        var unread: [ChatMessage] = []
        if let conversation = try? await storedConversation(id: conversationID, accountID: accountID), conversation.countsAsUnread(message) {
            unread = await messagesSinceUnreadStart(of: conversation).filter(\.countsWhenReceived)
        }
        try await transcripts.appendAmendment(amendment, conversationID: conversationID)
        if unread.contains(where: { $0.id == message.id }) {
            let remaining = unread.count - 1
            // Not one less, since the count can be higher than what is unread.
            await updateUnreadCount(in: conversationID, publishes: publishesCount) { $0.unreadCount = min($0.unreadCount, remaining) }
        }
        await messagesChanged(in: conversationID)
        onMessagesSettled?(.retracted(messageID: message.id))
        return true
    }

    /// Stores `correction`, an edit of `message`, unless it adds nothing, and returns whether it did. Called within the
    /// conversation's queue. A room repeats its corrections on join, as does an archive that is read again.
    ///
    /// A retracted message takes none. Otherwise, one that `arrivedJustNow` is the newest, whatever the clocks say. Of the
    /// others, one older than the stored one adds nothing. Neither does one of the same second and text, unless it marks the
    /// message in a new way. An equal text of a later time is stored, since one made in between can still be read from the
    /// archive. Times compare to the second, the precision transcripts keep.
    func storeCorrection(
        _ correction: TranscriptAmendment, of message: ChatMessage, arrivedJustNow: Bool, in conversationID: UUID
    ) async throws -> Bool {
        guard !message.isRetracted else { return false }
        var correction = correction
        if let editedAt = message.editedAt {
            if !arrivedJustNow {
                guard correction.timestamp.wholeSeconds >= editedAt.wholeSeconds else { return false }
                let isNewlyMarked = (correction.isEncrypted == true && !message.isEncrypted)
                    || (correction.isFromUntrustedDevice == true && !message.isFromUntrustedDevice)
                let isCopy = correction.timestamp.wholeSeconds == editedAt.wholeSeconds && message.isEdited(like: correction)
                guard !isCopy || isNewlyMarked else { return false }
            }
            correction.timestamp = max(correction.timestamp, editedAt)
        }
        try await transcripts.appendAmendment(correction, conversationID: conversationID)
        await messagesChanged(in: conversationID)
        return true
    }

    /// Moves the read position to the newest of `loaded`, the messages a chat came into view with, oldest first, without
    /// waiting for it. A chat that shows no messages and still stores none has nothing unread.
    func queueReadPosition(atNewestOf loaded: [ChatMessage], in conversationID: UUID, accountID: UUID?) {
        _ = enqueueOperation(in: conversationID, accountID: accountID) { [self] in
            if let newest = loaded.last {
                await moveReadPosition(to: newest, in: conversationID, isReadHere: true)
            } else if try await transcripts.fetchMessages(for: conversationID, before: nil, limit: 1).isEmpty,
                      let updated = try await store.updateConversation(conversationID, { $0.unreadCount = 0 }) {
                updateCachedConversation(updated)
                onMessagesSettled?(.read(conversationID: conversationID, later: []))
            }
        }
    }

    /// Moves the read position to `target`, a stored message, unless it is at a newer one, and lowers the count to the
    /// messages after `target` that count when received. Called within the conversation's queue. A position already at `target` still
    /// lowers a count left behind. `isReadHere` tells that the chat was looked at in this app.
    func moveReadPosition(to target: ChatMessage, in conversationID: UUID, isReadHere: Bool) async {
        if let position = openConversations.first(where: { $0.id == conversationID })?.readPosition,
           position.timestamp.wholeSeconds > target.timestamp.wholeSeconds {
            return
        }
        guard let rows = await newestMessages(backTo: target.id, in: conversationID), let row = rows.last else { return }
        let later = rows.dropLast()
        let laterIDs = Set(later.map(\.id))
        let laterReceived = later.count(where: \.countsWhenReceived)
        let position = ReadPosition(messageID: row.id, timestamp: row.timestamp)
        do {
            let updated = try await store.updateConversation(conversationID) {
                if let current = $0.readPosition, laterIDs.contains(current.messageID) { return }
                $0.readPosition = position
                $0.unreadCount = min($0.unreadCount, laterReceived)
            }
            guard let updated, updated.readPosition == position else { return }
            updateCachedConversation(updated)
            onMessagesSettled?(.read(conversationID: conversationID, later: laterIDs))
            if isReadHere, let accountID = updated.accountID {
                onReadHere?(conversationID, accountID)
            }
        } catch {
            log.warning("Could not store how far a chat was read")
            log.debug("Could not store how far conversation \(conversationID) was read: \(error)")
        }
    }

    /// The stored messages from the newest back to the one with `messageID`, which comes last. Nil when it is not
    /// stored.
    private func newestMessages(backTo messageID: UUID, in conversationID: UUID) async -> [ChatMessage]? {
        await newestMessages(in: conversationID) { rows, _ in rows.firstIndex { $0.id == messageID } }
    }

    /// The stored messages from the newest back to the one at the index `last` picks, which comes last. Nil when it picks
    /// none. `last` is given the messages in that order and whether they are all the chat has, and again from the newest
    /// when more had to be read. What is looked for is mostly among the newest few.
    private func newestMessages(
        in conversationID: UUID, readingFirst firstLimit: Int = 20, backTo last: (_ rows: [ChatMessage], _ isWhole: Bool) -> Int?
    ) async -> [ChatMessage]? {
        var limit = firstLimit
        while let rows = try? await transcripts.fetchMessages(for: conversationID, before: nil, limit: limit) {
            let isWhole = rows.count < limit
            if let index = last(rows, isWhole) { return Array(rows[...index]) }
            guard !isWhole else { return nil }
            limit *= 4
        }
        return nil
    }

    // MARK: - Reading Elsewhere

    /// Moves the read position to `message`, which the user sent from another device, or to the one before it when it is a
    /// call. The call can still turn out to be the other side's, and missed, which counts only after the read position.
    /// Called within the conversation's queue.
    func readUpToAnswer(_ message: ChatMessage, in conversationID: UUID) async {
        let newestRead = if message.call == nil {
            message
        } else {
            await newestMessages(in: conversationID) { rows, _ in rows.indices.dropFirst().first { rows[$0 - 1].id == message.id } }?.last
        }
        guard let newestRead else { return }
        await moveReadPosition(to: newestRead, in: conversationID, isReadHere: false)
    }

    /// Keeps `positions`, read on the user's other devices or published from this one, as the latest ones of their
    /// chats, and moves each chat's read position to its message. A position whose message is not stored yet is tried
    /// again once it is, and when catch-up ends.
    func setReadElsewhere(_ positions: [DisplayedPosition], accountID: UUID) {
        guard !positions.isEmpty else { return }
        let told = Dictionary(positions.map { ($0.chat, $0) }) { $1 }
        positionsReadElsewhere[accountID, default: [:]].merge(told) { $1 }
        // Each is applied as told, since an older one can take the place of the kept one before that.
        startTask { await $0.apply(told, accountID: accountID) { _ in true } }
    }

    /// Moves the read position to the one kept from other devices, in each of the account's conversations `isIncluded`
    /// picks.
    func applyPositionsReadElsewhere(accountID: UUID, in isIncluded: (Conversation) -> Bool) async {
        await apply(positionsReadElsewhere[accountID] ?? [:], accountID: accountID, in: isIncluded)
    }

    private func apply(_ positions: [JID: DisplayedPosition], accountID: UUID, in isIncluded: (Conversation) -> Bool) async {
        guard !positions.isEmpty else { return }
        let conversations = await (try? store.fetchConversations(for: accountID)) ?? []
        let moves = conversations.filter(isIncluded).compactMap { conversation in
            position(among: positions, in: conversation).map { queueMove(to: $0, in: conversation) }
        }
        for move in moves {
            _ = await move.result
        }
    }

    /// Queues a move of the read position to the one kept from other devices, when the message it names is known by
    /// `serverID`.
    func queuePositionReadElsewhere(named serverID: String, in conversationID: UUID) {
        guard let conversation = openConversations.first(where: { $0.id == conversationID }),
              let position = positionReadElsewhere(in: conversation), position.stanzaID == serverID else { return }
        queueMove(to: position, in: conversation)
    }

    /// Moves the read position of the chat with `contact` to the message that a displayed marker (XEP-0333) from another of
    /// the user's devices names by `stanzaID`, the id the contact gave it. One that is not stored yet is read once it is,
    /// since a resumed stream can deliver it right before its marker. Not so for a marker that `isArchived`, which comes
    /// after its message in the archive too: what it names is not coming, and a later live marker can be waiting.
    func applyDisplayedMarkerSentElsewhere(
        naming stanzaID: String, inChatWith contact: BareJID, accountID: UUID, isArchived: Bool = false
    ) async {
        guard let conversation = await (try? store.fetchConversations(for: accountID))?.directChat(with: contact, accountID: accountID) else {
            if !isArchived { markedElsewhere[accountID, default: [:]][contact] = stanzaID }
            return
        }
        let move = enqueueOperation(in: conversation.id, accountID: accountID) { [self] in
            // A message the user sent can carry the same id.
            let named = try await transcripts.findMessages(stanzaID: stanzaID, conversationID: conversation.id).filter { !$0.isOutgoing }
            guard let message = named.max(by: { $0.timestamp < $1.timestamp }) else {
                if !isArchived { markedElsewhere[accountID, default: [:]][contact] = stanzaID }
                return
            }
            await moveReadPosition(to: message, in: conversation.id, isReadHere: false)
        }
        _ = await move.result
    }

    /// Whether `message`, just stored in `conversation`, is the one that a displayed marker from another of the user's
    /// devices named before. The marker is used up then.
    func takeMarkElsewhere(of message: ChatMessage, in conversation: Conversation) -> Bool {
        guard conversation.isDirectChat, !message.isOutgoing, let stanzaID = message.stanzaID, let accountID = conversation.accountID,
              markedElsewhere[accountID]?[conversation.jid] == stanzaID else { return false }
        markedElsewhere[accountID]?[conversation.jid] = nil
        return true
    }

    /// Queues a move of the read position to `position`, when its message is stored.
    @discardableResult
    private func queueMove(to position: DisplayedPosition, in conversation: Conversation) -> Task<Void?, any Error> {
        enqueueOperation(in: conversation.id, accountID: conversation.accountID) { [self] in
            guard let message = try await transcripts.findMessage(serverID: position.stanzaID, conversationID: conversation.id) else { return }
            await moveReadPosition(to: message, in: conversation.id, isReadHere: false)
        }
    }

    /// The latest position read on another device in `conversation`.
    func positionReadElsewhere(in conversation: Conversation) -> DisplayedPosition? {
        conversation.accountID.flatMap { positionsReadElsewhere[$0] }.flatMap { position(among: $0, in: conversation) }
    }

    /// The one of `positions` that is in `conversation`. One whose id was not assigned by the archive that holds the chat
    /// is none (XEP-0490).
    private func position(among positions: [JID: DisplayedPosition], in conversation: Conversation) -> DisplayedPosition? {
        guard let position = positions[conversation.chatAddress], position.assignedBy == archiveAddress(of: conversation) else { return nil }
        return position
    }

    /// Whose archive holds `conversation`, and so assigns its messages' server ids: the room, or the account.
    private func archiveAddress(of conversation: Conversation) -> BareJID? {
        switch conversation.type {
        case .groupchat: conversation.jid
        case .chat: conversation.accountID.flatMap(resolvedAccountJID(for:))
        }
    }

    // MARK: - Publishing

    /// The position to tell the user's other devices for a chat: its newest received message with a server id at or
    /// before the read position. Nil when there is none, or when the position kept from the server is at that message
    /// or a later one. One naming a message that is not stored counts as later until the chat's archive was read to its
    /// end on this connection, and as older after that, since the archive then no longer holds it.
    func positionToPublish(for conversationID: UUID) async -> DisplayedPosition? {
        guard let conversation = openConversations.first(where: { $0.id == conversationID }),
              let position = conversation.readPosition, let assignedBy = archiveAddress(of: conversation) else { return nil }
        while true {
            // Looked up before the messages, so a newer message it names is among them.
            let known = positionReadElsewhere(in: conversation)
            if let known {
                let isStored = await (try? transcripts.messageExists(serverID: known.stanzaID, conversationID: conversationID)) ?? false
                guard isStored || isReadToEnd(archiveOf: conversation) else { return nil }
            }
            let rows = await newestMessages(in: conversationID) { rows, _ in
                rows.firstIndex { $0.id == position.messageID }.flatMap { read in
                    rows[read...].firstIndex { !$0.isOutgoing && $0.serverID != nil }
                }
            }
            // Another position can have arrived meanwhile, which can be the later one.
            guard positionReadElsewhere(in: conversation) == known else { continue }
            guard let rows, let stanzaID = rows.last?.serverID else { return nil }
            if let known, rows.contains(where: { $0.serverID == known.stanzaID }) { return nil }
            return DisplayedPosition(chat: conversation.chatAddress, stanzaID: stanzaID, assignedBy: assignedBy)
        }
    }
}
