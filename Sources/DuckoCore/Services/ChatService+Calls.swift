import DuckoXMPP
import Foundation

/// A stored message that stands for a call.
struct CallRow {
    let messageID: UUID
    let conversationID: UUID
    /// The message, when this write added it.
    var added: ChatMessage?
    /// The message as it reads now, when this write made it a missed call.
    var missed: ChatMessage?
}

/// Calls in their chats: each is one message, which stays where it is from the first proposal to the end.
extension ChatService {
    // MARK: - Storing

    /// Stores `record`, what is known of `call`, as a message of the chat with its peer, or on the message that stands for the
    /// call already, as another process or an earlier run can have stored one. Nothing is announced. Nil when nothing could
    /// be stored, as for an account that was deleted.
    func storeCall(_ call: Call, _ record: CallRecord) async throws -> CallRow? {
        guard resolvedAccountJID(for: call.accountID) != nil else { return nil }
        let conversation = try await findOrCreateDirectConversation(for: call.peer, accountID: call.accountID)
        let message = ChatMessage(
            id: call.id, conversationID: conversation.id, serverID: call.serverID, fromJID: call.peer.description, body: record.summary,
            timestamp: call.startedAt, isOutgoing: call.direction == .outgoing, isDelivered: false, isEdited: false,
            type: conversation.type.rawValue, call: record
        )
        let handling = ArrivalHandling(source: call.source, counts: canCount(call), isSentHere: call.isPlacedHere)
        // Another process can store the call between looking and writing, which the write finds then.
        for _ in 0 ..< 2 {
            if let stored = await storedCall(record, in: conversation.id) {
                return try await updateCall(call, record, in: CallRow(messageID: stored.id, conversationID: conversation.id))
            }
            let arrival = try await runArrival(of: message, in: conversation, accountID: call.accountID, handling) { [self] in
                guard await storedCall(record, in: conversation.id) == nil else { return nil }
                try await transcripts.appendMessage(message)
                return StoredArrival(message: message)
            }
            if arrival != nil {
                return CallRow(messageID: message.id, conversationID: conversation.id, added: message, missed: record.isMissed ? message : nil)
            }
        }
        return nil
    }

    /// Writes `record`, what is known of `call` now, on the message that stands for it. A message that tells an outcome already
    /// keeps it, except on the device that is in the call, which goes on writing after it was answered.
    ///
    /// A call that turns out missed counts as unread in the same step, when the chat was not read past it. When the other
    /// side's proposal won a tie-break, the message changes sides. One that tells an outcome does not, since it then stands
    /// for an earlier call whose id the peer used again. Returns nil when the message was deleted, which stays so.
    func updateCall(_ call: Call, _ record: CallRecord, in row: CallRow) async throws -> CallRow? {
        let operation = enqueueOperation(in: row.conversationID, accountID: call.accountID) { [self] () -> CallRow? in
            guard let stored = try await transcripts.findMessage(id: row.messageID, conversationID: row.conversationID), let known = stored.call
            else { return nil }
            var row = CallRow(messageID: row.messageID, conversationID: row.conversationID)
            let isOutgoing = call.direction == .outgoing
            let changesSides = stored.isOutgoing != isOutgoing
            if !changesSides, stored.serverID == nil, let serverID = call.serverID {
                try await recordServerID(serverID, on: stored)
            }
            guard known.outcome == nil || (call.isAnsweredHere && !changesSides) else { return row }
            var changed = record
            changed.lostCallIDs += known.callIDs.filter { !record.has(callID: $0) }
            guard changed != known || changesSides else { return row }
            let amendment = TranscriptAmendment(
                action: .callChanged, targetMessageID: stored.id, body: changed.summary, serverID: changesSides ? call.serverID : nil, call: changed,
                isOutgoing: changesSides ? isOutgoing : nil
            )
            try await transcripts.appendAmendment(amendment, conversationID: row.conversationID)
            var message = stored
            message.apply(amendment)
            if changed.isMissed, !known.isMissed { row.missed = message }
            await recordChangedCall(message, counts: row.missed != nil && canCount(call))
            if changesSides, isOutgoing, !call.isPlacedHere, canCount(call) {
                await readUpToAnswer(message, in: row.conversationID)
            }
            if let serverID = amendment.serverID { queuePositionReadElsewhere(named: serverID, in: row.conversationID) }
            return row
        }
        return try await operation.value ?? nil
    }

    private func recordChangedCall(_ message: ChatMessage, counts: Bool) async {
        let newest = try? await transcripts.fetchMessages(for: message.conversationID, before: nil, limit: 1).first
        let updated = try? await store.updateConversation(message.conversationID) {
            // Dates alone cannot tell the call from a message of the same second.
            if newest?.id == message.id { $0.recordLastMessage(message, winsTies: true) }
            if counts { $0.countUnread(message) }
        }
        if let updated { updateCachedConversation(updated) }
        await messagesChanged(in: message.conversationID)
    }

    /// Records the archive's id for each of `proposals`, read from the archive, on the call stored for it without one. A call
    /// placed here has none until then.
    func recordArchiveIDs(of proposals: [CallArrival], accountID: UUID) async {
        guard !proposals.isEmpty, let conversations = try? await store.fetchConversations(for: accountID) else { return }
        for proposal in proposals {
            guard let serverID = proposal.serverID, let chat = conversations.directChat(with: proposal.peer, accountID: accountID) else { continue }
            let operation = enqueueOperation(in: chat.id, accountID: accountID) { [self] in
                // Each side picks its own ids, so the same one can name a call of the other direction.
                guard let stored = try await transcripts.findCall(proposal.message.id, conversationID: chat.id), stored.serverID == nil,
                      stored.call?.callID == proposal.message.id, stored.isOutgoing == proposal.isOwn else { return }
                try await recordServerID(serverID, on: stored)
            }
            _ = await operation.result
        }
    }

    /// Whether `call` can count as unread. One from the archive does when the account was here already, as any message does.
    private func canCount(_ call: Call) -> Bool {
        switch call.source {
        case .live: true
        case .catchUp: isMissed(sentAt: call.startedAt, since: .distantPast, accountID: call.accountID)
        case .olderHistory: false
        }
    }

    // MARK: - Looking Up

    /// The message in `conversationID` that stands for the call `record` tells of.
    private func storedCall(_ record: CallRecord, in conversationID: UUID) async -> ChatMessage? {
        for callID in record.callIDs {
            if let stored = try? await transcripts.findCall(callID, conversationID: conversationID) { return stored }
        }
        return nil
    }

    /// The messages that stand for those of `calls` that are stored.
    func storedCalls(_ calls: Set<CallService.CallKey>, accountID: UUID) async -> [ChatMessage] {
        guard !calls.isEmpty, let conversations = try? await store.fetchConversations(for: accountID) else { return [] }
        var stored: [ChatMessage] = []
        for call in calls {
            guard let chat = conversations.directChat(with: call.peer, accountID: accountID),
                  let message = try? await transcripts.findCall(call.callID, conversationID: chat.id) else { continue }
            stored.append(message)
        }
        return stored
    }

    // MARK: - Messages About Calls

    /// Whether `message` is about a call between two people, not from a room or one of its occupants.
    func isAboutCall(_ message: XMPPMessage, accountID: UUID) -> Bool {
        Self.isAboutCall(message, among: openConversations.filter { $0.accountID == accountID })
    }

    static func isAboutCall(_ message: XMPPMessage, among conversations: [Conversation]) -> Bool {
        guard CallMessage(message) != nil else { return false }
        return ![message.from, message.to].contains { $0.map { isRoom($0.bareJID, among: conversations) } == true }
    }

    /// Stores the calls that `archived`, call messages on a page of a chat's older messages, tell about, and returns their new
    /// messages. Those since `start` are left to the catch-up that still has to read them, so that it counts what was missed.
    func olderCallRows(from archived: [ArchivedMessage], missedSince start: Date?, accountID: UUID) async -> [ChatMessage] {
        let older = archived.filter { entry in
            start.map { entry.forwarded.sentTime.wholeSeconds < $0.wholeSeconds } ?? true
        }
        guard !older.isEmpty else { return [] }
        return await onOlderCallsRead?(older, accountID) ?? []
    }
}
