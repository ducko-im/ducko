import DuckoXMPP
import Foundation
import Logging

private let log = Logger(label: "im.ducko.core.chat")

/// What an encrypted message holds for the transcript: the message as its sender wrote it, or why it cannot be read.
enum EncryptedContent {
    /// `message` carries the received stanza's attributes and the encrypted elements. `sentTime` is the envelope's
    /// `time` affix. `isFromUntrustedDevice` marks a message from a device the user has not trusted for encryption.
    case decrypted(XMPPMessage, sentTime: String?, isFromUntrustedDevice: Bool)
    case undecryptable(UndecryptableReason)
    /// An archived copy of a message this device read before, which shows nothing.
    case alreadyRead

    init(_ outcome: OMEMOReceiveOutcome, isFromUntrustedDevice: Bool = false) {
        switch outcome {
        case let .decrypted(decrypted):
            self = .decrypted(decrypted.message, sentTime: decrypted.sentTime, isFromUntrustedDevice: isFromUntrustedDevice)
        case let .undecryptable(reason):
            self = switch reason {
            case .decryptionFailed: .undecryptable(.decryptionFailed)
            case .notForThisDevice: .undecryptable(.notForThisDevice)
            case .mismatchedEnvelope: .undecryptable(.mismatchedEnvelope)
            case .untrustedDevice: .undecryptable(.untrustedDevice)
            case .changedIdentityKey: .undecryptable(.changedIdentityKey)
            case .senderHidden: .undecryptable(.senderHidden)
            }
        case .alreadyRead:
            self = .alreadyRead
        }
    }
}

/// Where an encrypted message came from: live, or forwarded by a carbon (XEP-0280) that another of the user's devices
/// sent (`isOutgoing`) or received at `sentTime`.
enum EncryptedMessageOrigin {
    case live
    case carbon(isOutgoing: Bool, sentTime: Date)
}

extension ChatService {
    /// How far an envelope's `time` may be from when its message was sent (XEP-0420).
    private static let envelopeTimeTolerance: TimeInterval = 60 * 60

    /// Files an encrypted message: a decrypted one as its sender wrote it, an amendment on the message it names, and
    /// one that cannot be read as a notice. Elements next to the encrypted payload are outside the encryption, so only
    /// the stanza's ids, delay and addresses are read from it. `roomAuthor` is who sent a live room or room private
    /// message, as the room's module saw its stanza. `roomArrival` is how a room message arrived and `directArrival` how
    /// any other live one did, read when it did. Without it, that is read now.
    func receiveEncryptedMessage(
        _ stanza: XMPPMessage, content: EncryptedContent, origin: EncryptedMessageOrigin, roomAuthor: RoomAuthorIdentity? = nil,
        roomArrival: RoomArrival? = nil, directArrival: DirectArrival? = nil, accountID: UUID
    ) async {
        if stanza.messageType == .groupchat {
            guard case .live = origin, let room = stanza.from?.bareJID else { return }
            let roomArrival = roomArrival ?? self.roomArrival(of: stanza, in: room, accountID: accountID)
            await receiveEncryptedRoomMessage(stanza, content: content, roomAuthor: roomAuthor, roomArrival: roomArrival, accountID: accountID)
        } else {
            await receiveEncryptedChatMessage(
                stanza, content: content, origin: origin, directArrival: directArrival, roomAuthor: roomAuthor, accountID: accountID
            )
        }
    }

    /// Shows a live encrypted message without an OMEMO payload as a notice, since its body is at most the sender's
    /// fallback text (XEP-0380): a room message when `inRoom`, else a chat or private message. A headline, which is
    /// otherwise not kept, has its notice kept in the chat with its sender. Returns whether `message` was shown as a
    /// notice. `roomAuthor` is who sent a room message.
    func showsEncryptionNotice(for message: XMPPMessage, inRoom: Bool, roomAuthor: RoomAuthorIdentity? = nil, accountID: UUID) async -> Bool {
        let types: [XMPPMessage.MessageType?] = inRoom ? [.groupchat] : [.chat, .normal, .headline, nil]
        guard let reason = message.unreadableEncryption, types.contains(message.messageType) else { return false }
        await receiveEncryptedMessage(message, content: .undecryptable(reason), origin: .live, roomAuthor: roomAuthor, accountID: accountID)
        return true
    }

    /// Files a live encrypted room message. The room echoes the user's own messages, and the sending device never
    /// encrypts for itself. An undecryptable echo of a row this device stored therefore only records on that row that
    /// the room has the message, and one of anything else this device sent, such as a correction, stores nothing.
    private func receiveEncryptedRoomMessage(
        _ stanza: XMPPMessage, content received: EncryptedContent, roomAuthor: RoomAuthorIdentity?, roomArrival: RoomArrival, accountID: UUID
    ) async {
        guard case let .full(occupant) = stanza.from else { return }
        let room = occupant.bareJID
        let metadata = InboundMessageMetadata(stanza)
        let serverID = trustedServerID(in: metadata, trustedBy: roomStanzaIDAuthority(room, accountID: accountID))
        let sentTime = roomArrival.sentTime
        let isOwn = await isOwnRoomEcho(
            stanza, ofEncrypted: true, body: "", author: roomAuthor, sentAt: roomArrival.stampedTime, accountID: accountID
        )
        // One the user sent from another device shows its notice, unless a copy of it is stored already.
        if isOwn, case .undecryptable = received {
            if let ownRow = await ownRow(
                echoedBy: metadata, ofEncrypted: true, body: "", sentAt: roomArrival.stampedTime, in: room, accountID: accountID
            ) {
                try? await recordEcho(of: ownRow, serverID: serverID)
                return
            }
            if await omemoService?.isSentByThisDevice(stanza, accountID: accountID) == true { return }
        }
        let content = checkingTime(of: received, sentAt: sentTime)
        if case let .decrypted(message, _, isFromUntrustedDevice) = content,
           await applyAmendment(
               carriedBy: message, chatWith: .full(occupant), sentAt: sentTime, delayedTime: roomArrival.delayedTime, roomAuthor: roomAuthor,
               isDecrypted: true, isFromUntrustedDevice: isFromUntrustedDevice, accountID: accountID
           ) {
            return
        }
        // A message claiming to come from a room the user has no conversation with creates none.
        guard let conversation = try? await store.fetchConversation(jid: room.description, type: .groupchat, accountID: accountID, importSourceJID: nil)
        else { return }
        // Only a message this device could not read can be its own, since it never encrypts for itself.
        if roomArrival.isJoinHistory, !isOwn, case .undecryptable = received, let serverID,
           await confirmOwnMessage(echoedBy: metadata, ofEncrypted: true, body: "", sentAt: sentTime, serverID: serverID, in: conversation) {
            return
        }
        let arrival = EncryptedArrival(
            stanza: stanza, content: content, sender: occupant.resourcePart, roomSender: roomAuthor.map(RoomSenderIdentity.init), isOutgoing: isOwn,
            sentTime: sentTime, isReplayed: roomArrival.isJoinHistory, counts: roomArrival.counts
        )
        let outcome = await ingestEncryptedMessage(arrival, in: conversation, accountID: accountID)
        await takeUpEncryptedMessage(arrival, storedAs: outcome, in: conversation, accountID: accountID)
    }

    /// A 1:1 message or a room's private message, live or from a carbon, filed in the chat with its peer: the recipient
    /// of a sent carbon, else the sender. A live private message's sender is `roomAuthor`, and a carbon's is read from
    /// the forwarded stanza. A copy of what this device sent, which it cannot read, stores nothing.
    private func receiveEncryptedChatMessage(
        _ stanza: XMPPMessage, content: EncryptedContent, origin: EncryptedMessageOrigin, directArrival: DirectArrival? = nil,
        roomAuthor liveRoomAuthor: RoomAuthorIdentity?, accountID: UUID
    ) async {
        // Captured before the first wait, so the resource lock learned below advances in arrival order.
        let lockSequence = nextLockSequence()
        let isSentCarbon = if case .carbon(isOutgoing: true, _) = origin { true } else { false }
        guard let peer = isSentCarbon ? stanza.to : stanza.from else { return }
        let arrived = switch origin {
        case .live: directArrival ?? self.directArrival(of: stanza, accountID: accountID)
        case let .carbon(_, sentTime): DirectArrival(sentTime: sentTime, isHeld: false)
        }
        let sentTime = arrived.sentTime
        let roomAuthor = switch origin {
        case .live: liveRoomAuthor
        case .carbon: carbonRoomAuthor(of: stanza, chatWith: peer, accountID: accountID)
        }
        let content = checkingTime(of: content, sentAt: sentTime)
        if case let .decrypted(message, _, isFromUntrustedDevice) = content,
           await applyAmendment(
               carriedBy: message, chatWith: peer, sentAt: sentTime, delayedTime: arrived.delayedTime, roomAuthor: roomAuthor,
               isDecrypted: true, isFromUntrustedDevice: isFromUntrustedDevice, accountID: accountID
           ) {
            return
        }
        guard let chat = await chat(with: peer, accountID: accountID) else { return }
        let isOutgoing = switch origin {
        case .live: isOwnMessage(from: peer, accountID: accountID)
        case let .carbon(isOutgoing, _): isOutgoing
        }
        if isOutgoing, case .undecryptable = content, await omemoService?.isSentByThisDevice(stanza, accountID: accountID) == true { return }
        let arrival = EncryptedArrival(
            stanza: stanza, content: content, sender: chat.occupant?.resourcePart ?? peer.bareJID.description,
            roomSender: chat.occupant == nil ? nil : roomAuthor.map(RoomSenderIdentity.init), isOutgoing: isOutgoing, sentTime: sentTime,
            isHeld: arrived.isHeld
        )
        let outcome = await ingestEncryptedMessage(arrival, in: chat.conversation, accountID: accountID)
        await takeUpEncryptedMessage(arrival, storedAs: outcome, in: chat.conversation, accountID: accountID)
        // Only a new message from the contact that this device could read says something about them. A copy already
        // stored, as a stanza re-sent after a resume is, says nothing new, and a failed decrypt must not steer routing.
        guard let outcome, outcome != .duplicate, !isOutgoing, case let .decrypted(message, _, _) = content else { return }
        learnChatStateUse(of: chat.occupant.map(ChatRecipient.occupant) ?? .contact(peer.bareJID), uses: message.chatState != nil, accountID: accountID)
        guard chat.occupant == nil, case .live = origin, let from = stanza.from else { return }
        learnResourceLock(from: from, accountID: accountID, sequence: lockSequence)
    }

    /// A decrypted message whose envelope is stamped more than an hour off when it was sent is not trusted (XEP-0420),
    /// so a replayed old message cannot pass for a new one.
    func checkingTime(of content: EncryptedContent, sentAt sentTime: Date) -> EncryptedContent {
        guard case let .decrypted(_, stamp?, _) = content else { return content }
        guard let time = Date(xmppTimestamp: stamp), abs(time.timeIntervalSince(sentTime)) <= Self.envelopeTimeTolerance else {
            log.warning("Encrypted message stamped at another time than it was sent")
            return .undecryptable(.mismatchedEnvelope)
        }
        return content
    }

    /// Whether a chat message from `from` is the user's own, sent from this or another of their devices. A room's
    /// messages are told apart by `isOwnRoomEcho`.
    func isOwnMessage(from: JID, accountID: UUID) -> Bool {
        from.bareJID == resolvedAccountJID(for: accountID)
    }

    /// Stores an encrypted message unless a copy of it is stored already, and gives a new one the attention a received
    /// message gets. Returns nil when there is nothing to store or the message could not be stored.
    @discardableResult
    func ingestEncryptedMessage(_ arrival: EncryptedArrival, in conversation: Conversation, accountID: UUID) async -> EncryptedMessageStoreOutcome? {
        guard let message = await transcriptRow(for: arrival, in: conversation, accountID: accountID) else { return nil }
        do {
            let handling = ArrivalHandling(source: .live, counts: arrival.counts, isReplayed: arrival.isReplayed, isHeld: arrival.isHeld)
            let stored = try await runArrival(of: message, in: conversation, accountID: accountID, handling) { [self] in
                try await storedArrival(of: message, as: transcripts.storeEncryptedMessage(message, fromArchive: false))
            }
            guard let stored else { return .duplicate }
            await announce(stored, in: conversation, isQuiet: arrival.isReplayed)
            return stored.outcome
        } catch {
            log.warning("Could not store an encrypted message")
            log.debug("Could not store an encrypted message: \(error)")
            return nil
        }
    }

    /// The row `message` reads as after it was stored with `outcome`, or nil when a copy was stored already.
    func storedArrival(of message: ChatMessage, as outcome: EncryptedMessageStoreOutcome) async -> StoredArrival? {
        switch outcome {
        case .inserted:
            return StoredArrival(message: message)
        case let .upgraded(placeholderID, timestamp):
            // The undecryptable copy now reads as this message, which is new to the user. The row is read back, because
            // a correction that reached the copy first keeps its text.
            var filledIn = message
            filledIn.id = placeholderID
            filledIn.timestamp = timestamp
            let stored = try? await transcripts.findMessage(id: placeholderID, conversationID: message.conversationID)
            return StoredArrival(message: stored ?? filledIn, outcome: outcome)
        case .duplicate:
            return nil
        }
    }

    /// The row an encrypted message is stored as: its ids from the stanza, the rest from what was encrypted. Nil for a
    /// decrypted message without a body or attachment, which carried only a chat state, a receipt or a marker.
    private func transcriptRow(for arrival: EncryptedArrival, in conversation: Conversation, accountID: UUID) async -> ChatMessage? {
        let metadata = InboundMessageMetadata(arrival.stanza)
        var message = ChatMessage(
            id: UUID(),
            conversationID: conversation.id,
            stanzaID: metadata.stanzaID,
            originID: metadata.storedOriginID(in: conversation, isOutgoing: arrival.isOutgoing),
            serverID: trustedServerID(
                in: metadata,
                trustedBy: conversation.type == .groupchat
                    ? roomStanzaIDAuthority(conversation.jid, accountID: accountID)
                    : accountStanzaIDAuthority(accountID: accountID)
            ),
            fromJID: arrival.sender,
            roomSender: arrival.roomSender,
            body: "",
            timestamp: arrival.sentTime,
            isOutgoing: arrival.isOutgoing,
            isDelivered: false,
            isEdited: false,
            type: conversation.type == .groupchat ? "groupchat" : "chat",
            isEncrypted: true
        )
        switch arrival.content {
        case let .decrypted(decrypted, _, isFromUntrustedDevice):
            return await decryptedRow(message, reading: decrypted, isFromUntrustedDevice: isFromUntrustedDevice, in: conversation, accountID: accountID)
        case let .undecryptable(reason):
            message.isUndecryptable = true
            message.undecryptableReason = reason
            return message
        case .alreadyRead:
            return nil
        }
    }

    /// `row`, an encrypted message's row with its ids, filled from `decrypted`, the message its sender encrypted: the
    /// filtered body, the reply, the attachments and whether its device is trusted. A body that shares an encrypted file
    /// (XEP-0454) becomes the file's attachment and leaves no text, and the key of any other `aesgcm://` link the body
    /// mentions is hidden. Nil for a message without a body or attachment.
    func decryptedRow(
        _ row: ChatMessage, reading decrypted: XMPPMessage, isFromUntrustedDevice: Bool, in conversation: Conversation, accountID: UUID
    ) async -> ChatMessage? {
        let inner = InboundMessageMetadata(decrypted)
        guard let received = decrypted.body ?? inner.attachments.first?.url else { return nil }
        let body: String
        let replyFallbackRange: Range<Int>?
        var attachments = inner.attachments
        if let sharedFile = EncryptedFileLink(body: received) {
            (body, replyFallbackRange) = ("", nil)
            attachments = [sharedFile.attachment()] + attachments.filter { $0.url != received }
        } else {
            (body, replyFallbackRange) = EncryptedFileLink.hidingKeys(in: received, replyFallbackRange: inner.replyFallbackRange(in: decrypted.body))
        }
        let filtered = await filterBody(
            body, direction: row.isOutgoing ? .outgoing : .incoming, accountID: accountID, fallback: conversation.jid,
            isUnstyled: decrypted.isUnstyled, isEncrypted: true, attachments: attachments, replyFallbackRange: replyFallbackRange
        )
        var message = row
        message.body = filtered.body
        message.htmlBody = filtered.htmlBody
        message.replyToID = inner.replyToID
        message.replyToJID = inner.replyToJID
        message.replyFallbackRange = replyFallbackRange
        message.attachments = attachments
        message.isFromUntrustedDevice = isFromUntrustedDevice
        message.isUndecryptable = false
        message.undecryptableReason = nil
        return message
    }
}

extension XMPPMessage {
    /// Why an encrypted message without an OMEMO payload is shown only as a notice: it is encrypted with another
    /// method, or it names OMEMO but carries no payload to decrypt. Nil for any other message.
    var unreadableEncryption: UndecryptableReason? {
        guard isEncrypted, !carriesOMEMOPayload else { return nil }
        return otherEncryptionMethod.map { .otherMethod(name: $0.name) } ?? .decryptionFailed
    }
}

/// An encrypted message on its way to the transcript: the stanza it came in, what it holds, and who sent it when.
struct EncryptedArrival {
    let stanza: XMPPMessage
    let content: EncryptedContent
    /// What the row names as its sender: the contact's bare JID, or the occupant's nickname in a room or its private
    /// chat.
    let sender: String
    /// Who sent a room's or a room's private message, beyond the nickname `sender` names.
    var roomSender: RoomSenderIdentity?
    let isOutgoing: Bool
    let sentTime: Date
    /// Room history replayed on join, which draws no attention.
    var isReplayed = false
    /// Whether the account's server kept it while the user was away, as `DirectArrival` tells.
    var isHeld = false
    /// Whether it can count as unread.
    var counts = true
}
