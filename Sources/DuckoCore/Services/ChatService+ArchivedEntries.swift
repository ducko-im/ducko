import DuckoXMPP
import Foundation

/// Storing what an archive returns (XEP-0313), one entry after another.
extension ChatService {
    /// Stores the new messages among `archived`, a page of `conversation`'s older messages, and returns them oldest first,
    /// calls included, with the archive's corrections, retractions and reactions. Their senders are told apart, and their encrypted entries stored,
    /// as `read` tells.
    func convertAndDedup(
        archived: [ArchivedMessage],
        conversation: Conversation,
        read: ArchiveRead,
        accountJID: BareJID,
        accountID: UUID
    ) async throws -> (messages: [ChatMessage], amendments: [MessageAmendment]) {
        let isAboutCall = { (entry: ArchivedMessage) in Self.isAboutCall(entry.forwarded.message, among: [conversation]) }
        var newMessages = await olderCallRows(from: archived.filter(isAboutCall), missedSince: read.countsSince, accountID: accountID)
        var amendments: [MessageAmendment] = []
        for entry in archived where !isAboutCall(entry) {
            switch try await storeArchivedEntry(entry, in: conversation, read: read, accountJID: accountJID, accountID: accountID) {
            case let .stored(message): newMessages.append(message)
            case let .amendment(amendment): amendments.append(amendment)
            case .filledIn, .nothing: break
            }
        }
        return (newMessages.sorted { $0.timestamp < $1.timestamp }, amendments)
    }

    /// Stores `entry`, read from `conversation`'s archive as `read` tells, unless a copy of it is stored already. Every
    /// entry is known by the archive's id for it, which is the stanza-id the archive stamped (XEP-0313), so reading a
    /// range again adds nothing. An error is left out: it can repeat the message that failed, which its sender never wrote.
    func storeArchivedEntry(
        _ entry: ArchivedMessage, in conversation: Conversation, read: ArchiveRead, accountJID: BareJID, accountID: UUID
    ) async throws -> ArchivedEntryResult {
        let forwarded = entry.forwarded
        let message = forwarded.message
        guard message.messageType != .error else { return .nothing }
        let roomAuthor = archivedRoomAuthor(of: message, in: conversation, roomSupportsOccupantIDs: read.roomSupportsOccupantIDs, accountID: accountID)
        if MessageAmendment.isCarried(by: message) {
            let amendment = MessageAmendment(
                message, timestamp: forwarded.sentTime, delayedTime: forwarded.sentTime, roomAuthor: roomAuthor, in: conversation, isDecrypted: false
            )
            return amendment.map(ArchivedEntryResult.amendment) ?? .nothing
        }
        if message.carriesOnlyOMEMOKeys { return .nothing }
        let metadata = InboundMessageMetadata(message)
        let isEncrypted = message.isEncrypted
        guard let body = message.body ?? metadata.attachments.first?.url ?? (isEncrypted ? "" : nil) else { return .nothing }

        let isOwnRoomEntry = read.ownRoomIdentity?.isSender(of: message, author: roomAuthor) == true
        let archivedEntry = ArchivedEntry(
            forwarded: forwarded, body: isEncrypted ? "" : body, isEncrypted: isEncrypted,
            meta: resolveMessageMeta(forwarded: forwarded, conversation: conversation, isOwnRoomEntry: isOwnRoomEntry, accountJID: accountJID),
            roomAuthor: roomAuthor, serverID: entry.messageID, metadata: metadata,
            // One that did not decrypt, or has no OMEMO payload, shows its notice.
            undecryptableReason: message.unreadableEncryption
        )
        if read.isCatchUp, conversation.type == .groupchat, !isOwnRoomEntry,
           await confirmsOwnMessage(archivedEntry, read: read, in: conversation) {
            return .nothing
        }
        if isEncrypted {
            return try await storeArchivedEncryptedEntry(archivedEntry, read: read, in: conversation, accountJID: accountJID, accountID: accountID)
        }
        let row = await makeArchivedMessage(archivedEntry, in: conversation, accountJID: accountJID)
        let handling = handling(ofMessageSentAt: row.timestamp, read: read, accountID: accountID)
        let stored = try await runArrival(of: row, in: conversation, accountID: accountID, handling) { [self] in
            guard try await !archivedPlaintextExists(archivedEntry, in: conversation) else { return nil }
            try await transcripts.appendMessage(row)
            return StoredArrival(message: row)
        }
        return stored.map { .stored($0.message) } ?? .nothing
    }

    /// How a message sent at `sentTime` that `read` returned is taken up.
    func handling(ofMessageSentAt sentTime: Date, read: ArchiveRead, accountID: UUID) -> ArrivalHandling {
        ArrivalHandling(
            source: read.isCatchUp ? .catchUp : .olderHistory, counts: isMissed(sentAt: sentTime, since: read.countsSince, accountID: accountID)
        )
    }

    /// Whether `entry`, a room message that is not told apart as the user's, confirms a stored message of theirs. An
    /// encrypted one does so only when this device could not read it, since a device never encrypts for itself.
    private func confirmsOwnMessage(_ entry: ArchivedEntry, read: ArchiveRead, in conversation: Conversation) async -> Bool {
        if entry.isEncrypted {
            guard case .undecryptable = read.decrypted[entry.serverID] else { return false }
        }
        return await confirmOwnMessage(
            echoedBy: entry.metadata, ofEncrypted: entry.isEncrypted, body: entry.body, sentAt: entry.forwarded.sentTime,
            serverID: entry.serverID, in: conversation
        )
    }

    /// Whether a plaintext archive entry is stored already: under the archive's id for it, as the copy that
    /// `recordArchiveID` finds, or as a message this device sent to a room, which altered its text.
    private func archivedPlaintextExists(_ entry: ArchivedEntry, in conversation: Conversation) async throws -> Bool {
        if try await transcripts.messageExists(serverID: entry.serverID, conversationID: conversation.id) {
            return true
        }
        if try await recordArchiveID(onCopyOf: entry, in: conversation) != nil { return true }
        guard conversation.type == .groupchat, entry.meta.isOutgoing else { return false }
        return await recordAlteredCopy(entry.metadata, sentAt: entry.forwarded.sentTime, in: conversation)
    }
}
