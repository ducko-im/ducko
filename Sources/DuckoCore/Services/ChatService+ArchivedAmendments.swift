import DuckoXMPP
import Foundation

/// A correction or retraction a message carries, found in an archive or in a carbon or decrypted message. It is applied
/// to the message it names, with the rules a live one follows, and never stored as a message of its own.
struct MessageAmendment {
    enum Change {
        case correction(newBody: String, replyFallbackRange: Range<Int>?)
        case retraction
        /// A room's moderation, which names the message by the stanza-id the room assigned to it (XEP-0425).
        case moderation
    }

    let originalID: String
    let change: Change
    let from: JID
    /// Who sent it in a room or a room's private chat, which tells whether it may change the message it names.
    let roomAuthor: RoomAuthorIdentity?
    /// When it was made, which orders it among the corrections of one message: when the archive received it, or when
    /// a carried one was sent.
    let timestamp: Date
    /// Whether it came inside an encrypted message.
    let isDecrypted: Bool
    /// Whether that message came from a device the user has not trusted for encryption, which marks the message it
    /// changes.
    let isFromUntrustedDevice: Bool

    var sender: AmendmentSender {
        AmendmentSender(from: from, roomAuthor: roomAuthor)
    }

    /// Whether an archived `message` carries a correction or retraction, so it is not stored as a message even when it
    /// cannot be applied. An encrypted message carries them inside its encryption.
    static func isCarried(by message: XMPPMessage) -> Bool {
        !message.isEncrypted && message.carriesAmendment
    }

    /// The amendment `message`, made at `timestamp`, makes in `conversation`, where `roomAuthor` sent it in a room or a
    /// room's private chat. `isDecrypted` tells that `message` is what an encrypted one decrypted to. Nil when it names no
    /// message, and for a moderation that does not come from the room itself.
    init?(
        _ message: XMPPMessage, timestamp: Date, roomAuthor: RoomAuthorIdentity?, in conversation: Conversation, isDecrypted: Bool,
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
        } else {
            return nil
        }
        self.from = from
        self.roomAuthor = roomAuthor
        self.timestamp = timestamp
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
        }
    }
}

extension ChatService {
    /// Applies `amendments` in `conversation` oldest first, so the newest correction of a message is the text it keeps.
    /// Returns the ones not applied, such as those whose message is not stored yet, and the ids of the messages the
    /// others changed.
    @discardableResult
    func applyArchivedAmendments(
        _ amendments: [MessageAmendment], in conversation: Conversation, accountID: UUID
    ) async -> (unapplied: [MessageAmendment], amendedIDs: Set<UUID>) {
        var unapplied: [MessageAmendment] = []
        var amendedIDs: Set<UUID> = []
        for amendment in amendments.sorted(by: { $0.timestamp < $1.timestamp }) {
            if let amendedID = await apply(amendment, in: conversation, accountID: accountID) {
                amendedIDs.insert(amendedID)
            } else {
                unapplied.append(amendment)
            }
        }
        return (unapplied, amendedIDs)
    }

    /// Applies `amendment` in `conversation`, and returns the id of the message it changed.
    func apply(_ amendment: MessageAmendment, in conversation: Conversation, accountID: UUID) async -> UUID? {
        switch amendment.change {
        case let .correction(newBody, replyFallbackRange):
            await applyCorrection(
                originalID: amendment.originalID, newBody: newBody, replyFallbackRange: replyFallbackRange, by: amendment.sender,
                in: conversation, accountID: accountID, timestamp: amendment.timestamp, isDecrypted: amendment.isDecrypted,
                isFromUntrustedDevice: amendment.isFromUntrustedDevice
            )
        case .retraction:
            await applyRetraction(
                originalID: amendment.originalID, by: amendment.sender, in: conversation, accountID: accountID,
                timestamp: amendment.timestamp, isDecrypted: amendment.isDecrypted, isFromUntrustedDevice: amendment.isFromUntrustedDevice
            )
        case .moderation:
            await applyModeration(amendment, in: conversation)
        }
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
