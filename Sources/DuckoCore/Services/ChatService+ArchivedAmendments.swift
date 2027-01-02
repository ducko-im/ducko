import DuckoXMPP
import Foundation

/// A correction, retraction, moderation or reaction a message carries, whether that came live, in a carbon, inside an
/// encrypted message or from an archive. It is applied to the message it names and never stored as a message of its own.
struct MessageAmendment {
    enum Change {
        case correction(newBody: String, replyFallbackRange: Range<Int>?)
        case retraction
        /// A room's moderation, which names the message by the stanza-id the room assigned to it (XEP-0425).
        case moderation
        /// The sender's whole set of emoji on the message (XEP-0444).
        case reaction(emojis: [String])
    }

    let originalID: String
    let change: Change
    /// The ids of the message it came in, and what that carried beside the change.
    let metadata: InboundMessageMetadata
    let from: JID
    /// Who sent it in a room or a room's private chat, which tells whether it may change the message it names. Nil in a
    /// 1:1 chat.
    let roomAuthor: RoomAuthorIdentity?
    /// When it was made, which orders it among the corrections of one message: when the archive received it, when a carried
    /// one was sent, or when a live one arrived, unless a trusted delay names another time.
    let timestamp: Date
    /// The time a trusted delay or the archive names for it. Nil for one that arrived just now. A correction or reaction
    /// that did counts as its sender's newest.
    let delayedTime: Date?
    /// Whether it came inside an encrypted message.
    let isDecrypted: Bool
    /// The device that sent that message, when the user has not trusted it for encryption, which marks the message it
    /// changes.
    let untrustedDevice: OMEMOSenderDevice?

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
        untrustedDevice: OMEMOSenderDevice? = nil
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
            self.change = .reaction(emojis: reactions.emojis)
            self.originalID = targetID
        } else {
            return nil
        }
        self.metadata = InboundMessageMetadata(message)
        self.from = from
        // A carbon from any full address comes with one, whether or not that is an occupant.
        self.roomAuthor = conversation.isDirectChat ? nil : roomAuthor
        self.timestamp = timestamp
        self.delayedTime = delayedTime
        self.isDecrypted = isDecrypted
        self.untrustedDevice = untrustedDevice
    }

    /// The event a live amendment of `messageType` comes in, for consumers that show those. A correction's text has the
    /// key of any `aesgcm://` link hidden, as it is stored. The stanza it decrypted to can hold such a key too, so the event
    /// gets one with only the type and the sender.
    func event(messageType: XMPPMessage.MessageType) -> XMPPEvent {
        var stanza = XMPPMessage(type: messageType)
        stanza.from = from
        switch change {
        case let .correction(newBody, replyFallbackRange):
            let (newBody, replyFallbackRange) = EncryptedFileLink.hidingKeys(in: newBody, replyFallbackRange: replyFallbackRange)
            return .messageCorrected(
                originalID: originalID, newBody: newBody, replyFallbackRange: replyFallbackRange, from: from, messageType: messageType,
                message: stanza, roomAuthor: roomAuthor
            )
        case .retraction:
            return .messageRetracted(originalID: originalID, from: from, messageType: messageType, message: stanza, roomAuthor: roomAuthor)
        case .moderation:
            return .messageModerated(originalID: originalID, moderator: from.description, room: from.bareJID, reason: nil, message: stanza)
        case let .reaction(emojis):
            return .messageReacted(targetID: originalID, emojis: emojis, message: stanza, roomAuthor: roomAuthor)
        }
    }
}

/// What came of applying a correction, retraction or reaction.
enum AmendmentOutcome {
    /// It changed the message with this id.
    case applied(UUID)
    /// One that changes nothing, whatever else is read. It is older than the stored one, it is a copy of that one or of one
    /// sent from here, the sender of the reaction cannot be told apart, or its message is retracted already. Also one whose
    /// account was deleted before its turn.
    case ignored
    /// The message it names is not stored or could not be read, or the change could not be stored. Also a correction or
    /// retraction that may not change the message: its sender did not write that, or it came in the clear and the message is
    /// encrypted. Reading an archive tries it again once more of the archive is stored. One that came live or in a carbon is
    /// dropped, since the messages that arrived before it are stored already.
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
            switch await applyArchived(amendment, in: conversation, accountID: accountID) {
            case let .applied(amendedID): amendedIDs.insert(amendedID)
            case .ignored: break
            case .messageNotFound: waiting.append(amendment)
            }
        }
        return (waiting, amendedIDs)
    }

    /// Applies `amendment`, read from an archive, once what arrived live before is stored. An older live correction could
    /// otherwise come after it, and one that arrives counts as the newest. Never called from an operation of a queue.
    func applyArchived(
        _ amendment: MessageAmendment, in conversation: Conversation, accountID: UUID, publishesCount: Bool = true
    ) async -> AmendmentOutcome {
        // Read before the wait, since a disconnect meanwhile takes them away.
        let facts = sessionFacts(for: conversation.jid, accountID: accountID)
        await waitForArrivals(from: conversation.jid, accountID: accountID)
        return await apply(amendment, in: conversation, facts: facts, publishesCount: publishesCount)
    }

    /// Applies `amendment` in `conversation`, in one operation of its queue, so not called from there. `facts` is what the
    /// session told as the amendment came.
    func apply(
        _ amendment: MessageAmendment, in conversation: Conversation, facts: SessionFacts, publishesCount: Bool = true
    ) async -> AmendmentOutcome {
        let accountID = facts.accountID
        switch amendment.change {
        case let .correction(newBody, replyFallbackRange):
            return await applyCorrection(
                amendment, newBody: newBody, replyFallbackRange: replyFallbackRange, in: conversation, facts: facts
            )
        case .retraction:
            return await applyRetraction(amendment, in: conversation, facts: facts, publishesCount: publishesCount)
        case .moderation:
            let outcome = try? await recordModeration(
                of: amendment.originalID, in: conversation, accountID: accountID, timestamp: amendment.timestamp, publishesCount: publishesCount
            )
            return outcome ?? .messageNotFound
        case let .reaction(emojis):
            return await applyReaction(amendment, emojis: emojis, in: conversation, facts: facts)
        }
    }
}
