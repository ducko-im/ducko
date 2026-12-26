import DuckoXMPP
import Foundation

/// A correction, retraction or reaction a message carries, found in an archive or in a carbon or decrypted message, or for
/// a reaction also in a live one. It is applied to the message it names, with the rules a live one follows, and never
/// stored as a message of its own.
struct MessageAmendment {
    enum Change {
        case correction(newBody: String, replyFallbackRange: Range<Int>?)
        case retraction
        /// A room's moderation, which names the message by the stanza-id the room assigned to it (XEP-0425).
        case moderation
        /// The sender's whole set of emoji on the message (XEP-0444), which came in `message`.
        case reaction(emojis: [String], message: XMPPMessage)
    }

    let originalID: String
    let change: Change
    let from: JID
    /// Who sent it in a room or a room's private chat, which tells whether it may change the message it names. Nil in a
    /// 1:1 chat.
    let roomAuthor: RoomAuthorIdentity?
    /// When it was made, which orders it among the corrections of one message: when the archive received it, or when
    /// a carried one was sent.
    let timestamp: Date
    /// The time a trusted delay or the archive names for it. Nil for one that arrived just now. A reaction that did counts
    /// as its sender's newest.
    let delayedTime: Date?
    /// Whether it came inside an encrypted message.
    let isDecrypted: Bool
    /// Whether that message came from a device the user has not trusted for encryption, which marks the message it
    /// changes.
    let isFromUntrustedDevice: Bool

    var sender: AmendmentSender {
        AmendmentSender(from: from, roomAuthor: roomAuthor)
    }

    /// Whether an archived `message` carries a correction, retraction or reaction, so it is not stored as a message even when it
    /// cannot be applied. An encrypted message carries them inside its encryption.
    static func isCarried(by message: XMPPMessage) -> Bool {
        !message.isEncrypted && message.carriesAmendment
    }

    /// The amendment `message`, made at `timestamp`, makes in `conversation`, where `roomAuthor` sent it in a room or a
    /// room's private chat. `delayedTime` is nil when it arrived just now. `isDecrypted` tells that `message` is what an
    /// encrypted one decrypted to.
    ///
    /// Returns nil when `message` names no message to change, and for a moderation that does not come from the room itself.
    init?(
        _ message: XMPPMessage, timestamp: Date, delayedTime: Date? = nil, roomAuthor: RoomAuthorIdentity?, in conversation: Conversation, isDecrypted: Bool,
        isFromUntrustedDevice: Bool = false
    ) {
        guard let from = message.from else { return nil }
        if let retract = message.element.child(named: "retract", namespace: XMPPNamespaces.messageRetract) {
            guard let originalID = retract.attribute("id") else { return nil }
            if retract.child(named: "moderated", namespace: XMPPNamespaces.messageModerate) != nil {
                guard conversation.type == .groupchat, from == .bare(conversation.jid) else { return nil }
                self.change = .moderation
            } else {
                self.change = .retraction
            }
            self.originalID = originalID
        } else if let replace = message.element.child(named: "replace", namespace: XMPPNamespaces.messageCorrect),
                  let originalID = replace.attribute("id"), let newBody = message.body {
            self.change = .correction(newBody: newBody, replyFallbackRange: message.replyFallbackRange(in: newBody))
            self.originalID = originalID
        } else if let reactions = message.reactions, let targetID = reactions.targetID {
            self.change = .reaction(emojis: reactions.emojis, message: message)
            self.originalID = targetID
        } else {
            return nil
        }
        self.from = from
        // A carbon from any full address comes with one, whether or not that is an occupant.
        self.roomAuthor = conversation.isDirectChat ? nil : roomAuthor
        self.timestamp = timestamp
        self.delayedTime = delayedTime
        self.isDecrypted = isDecrypted
        self.isFromUntrustedDevice = isFromUntrustedDevice
    }

    /// The event a live amendment of `messageType` comes in, for consumers that show those. A correction's text has the
    /// key of any `aesgcm://` link hidden, as it is stored.
    func event(messageType: XMPPMessage.MessageType) -> XMPPEvent {
        switch change {
        case let .correction(newBody, replyFallbackRange):
            let (newBody, replyFallbackRange) = EncryptedFileLink.hidingKeys(in: newBody, replyFallbackRange: replyFallbackRange)
            return .messageCorrected(
                originalID: originalID, newBody: newBody, replyFallbackRange: replyFallbackRange, from: from, messageType: messageType, roomAuthor: roomAuthor
            )
        case .retraction:
            return .messageRetracted(originalID: originalID, from: from, messageType: messageType, roomAuthor: roomAuthor)
        case .moderation:
            return .messageModerated(originalID: originalID, moderator: from.description, room: from.bareJID, reason: nil)
        case let .reaction(emojis, message):
            return .messageReacted(targetID: originalID, emojis: emojis, message: message, roomAuthor: roomAuthor)
        }
    }
}

/// What came of applying a correction, retraction or reaction.
enum AmendmentOutcome {
    /// It changed the message with this id.
    case applied(UUID)
    /// A reaction that changes nothing, whatever else is read. It is older than its sender's stored one, it is a copy of
    /// that one or of one sent from here, its sender cannot be told apart, or its message is retracted.
    case ignored
    /// The message it names is not stored or could not be read, or for a correction or retraction, is not one its sender
    /// may change. Also a reaction that could not be stored. Reading an archive tries it again once more of the archive is
    /// stored. One that came live or in a carbon is dropped.
    case messageNotFound
}

extension ChatService {
    /// Applies `amendments` in `conversation` oldest first, so the newest correction of a message is the text it keeps.
    /// Returns the ones whose message was not found, and the ids of the messages the others changed.
    @discardableResult
    func applyArchivedAmendments(
        _ amendments: [MessageAmendment], in conversation: Conversation, accountID: UUID
    ) async -> (waiting: [MessageAmendment], amendedIDs: Set<UUID>) {
        var waiting: [MessageAmendment] = []
        var amendedIDs: Set<UUID> = []
        for amendment in amendments.sorted(by: { $0.timestamp < $1.timestamp }) {
            switch await apply(amendment, in: conversation, accountID: accountID) {
            case let .applied(amendedID): amendedIDs.insert(amendedID)
            case .ignored: break
            case .messageNotFound: waiting.append(amendment)
            }
        }
        return (waiting, amendedIDs)
    }

    /// Applies `amendment` in `conversation`. Not called from the conversation's queue, which a reaction waits for.
    func apply(_ amendment: MessageAmendment, in conversation: Conversation, accountID: UUID) async -> AmendmentOutcome {
        let amendedID: UUID?
        switch amendment.change {
        case let .correction(newBody, replyFallbackRange):
            amendedID = await applyCorrection(
                originalID: amendment.originalID, newBody: newBody, replyFallbackRange: replyFallbackRange, by: amendment.sender,
                in: conversation, accountID: accountID, timestamp: amendment.timestamp, isDecrypted: amendment.isDecrypted,
                isFromUntrustedDevice: amendment.isFromUntrustedDevice
            )
        case .retraction:
            amendedID = await applyRetraction(
                originalID: amendment.originalID, by: amendment.sender, in: conversation, accountID: accountID,
                timestamp: amendment.timestamp, isDecrypted: amendment.isDecrypted, isFromUntrustedDevice: amendment.isFromUntrustedDevice
            )
        case .moderation:
            amendedID = await applyModeration(amendment, in: conversation)
        case let .reaction(emojis, message):
            return await applyReaction(amendment, emojis: emojis, carriedBy: message, in: conversation, accountID: accountID)
        }
        return amendedID.map(AmendmentOutcome.applied) ?? .messageNotFound
    }

    private func applyModeration(_ amendment: MessageAmendment, in conversation: Conversation) async -> UUID? {
        guard let original = try? await transcripts.findMessage(serverID: amendment.originalID, conversationID: conversation.id) else {
            return nil
        }
        try? await transcripts.appendAmendment(
            TranscriptAmendment(action: .retract, targetMessageID: original.id, targetServerID: amendment.originalID, timestamp: amendment.timestamp),
            conversationID: conversation.id
        )
        await messagesChanged(in: conversation.id)
        return original.id
    }
}
