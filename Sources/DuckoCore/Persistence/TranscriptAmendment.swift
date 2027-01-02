import Foundation

public struct TranscriptAmendment: Sendable {
    public enum Action: String, Sendable, Codable {
        case edit, retract, delivery, displayed, error
        /// Records that the server has a message this device sent.
        case acknowledged
        /// Fills in the text of a message stored as undecryptable, once another copy of it was decrypted.
        case decrypted
        /// Records `serverID` on a message stored before the server assigned one, such as the user's own room message
        /// once the room echoes it.
        case serverIDAssigned
        /// Records the emoji one person now has on the message.
        case react
        /// Records what became of the call a message stands for. With `isOutgoing`, the other side's proposal won a tie-break,
        /// and the message stands for that one, under its `serverID`.
        case callChanged
    }

    public var action: Action
    /// Locally-resolved message UUID; preferred over `targetStanzaID`,
    /// which collides within a per-day JSONL file when two senders
    /// use the same stanza ID. Optional for back-compat with older
    /// records and carbon/MAM paths that only know the stanzaID.
    public var targetMessageID: UUID?
    public var targetStanzaID: String?
    public var targetServerID: String?
    public var timestamp: Date
    public var body: String?
    public var htmlBody: String?
    /// The part of an `edit`'s or `decrypted`'s body that quotes the message a reply answers. Nil clears it.
    public var replyFallbackRange: Range<Int>?
    /// The message a `decrypted` one or an encrypted `edit` replies to, which only the encryption names. That of an `edit`
    /// replaces only what a message that came in the clear named.
    public var replyToID: String?
    public var replyToJID: String?
    /// The files a `decrypted` message carries, which only its encryption names. Also those of an encrypted `edit`, which
    /// replace what a message that came in the clear carried.
    public var attachments: [Attachment]?
    /// Whether an `edit` came or went out encrypted. The whole message then counts as encrypted.
    public var isEncrypted: Bool?
    /// Whether a `decrypted` message, or an encrypted `edit` or `retract`, came from a device the user has not trusted for
    /// encryption.
    public var isFromUntrustedDevice: Bool?
    /// That device. Nil in a record from before devices were stored.
    public var untrustedDevice: OMEMOSenderDevice?
    public var errorText: String?
    /// The server ID a `serverIDAssigned` amendment records, or a `callChanged` one with `isOutgoing`.
    public var serverID: String?
    /// What a `react` amendment records.
    public var reaction: MessageReaction?
    /// What a `callChanged` amendment makes of the message's call. Its `body` tells the same in plain text.
    public var call: CallRecord?
    /// Whose call it is from here on, when a `callChanged` amendment changes that.
    public var isOutgoing: Bool?

    public init(
        action: Action,
        targetMessageID: UUID? = nil,
        targetStanzaID: String? = nil,
        targetServerID: String? = nil,
        timestamp: Date = Date(),
        body: String? = nil,
        htmlBody: String? = nil,
        replyFallbackRange: Range<Int>? = nil,
        replyToID: String? = nil,
        replyToJID: String? = nil,
        attachments: [Attachment]? = nil,
        isEncrypted: Bool? = nil,
        isFromUntrustedDevice: Bool? = nil,
        untrustedDevice: OMEMOSenderDevice? = nil,
        errorText: String? = nil,
        serverID: String? = nil,
        reaction: MessageReaction? = nil,
        call: CallRecord? = nil,
        isOutgoing: Bool? = nil
    ) {
        self.action = action
        self.targetMessageID = targetMessageID
        self.targetStanzaID = targetStanzaID
        self.targetServerID = targetServerID
        self.timestamp = timestamp
        self.body = body
        self.htmlBody = htmlBody
        self.replyFallbackRange = replyFallbackRange
        self.replyToID = replyToID
        self.replyToJID = replyToJID
        self.attachments = attachments
        self.isEncrypted = isEncrypted
        self.isFromUntrustedDevice = untrustedDevice == nil ? isFromUntrustedDevice : true
        self.untrustedDevice = untrustedDevice
        self.errorText = errorText
        self.serverID = serverID
        self.reaction = reaction
        self.call = call
        self.isOutgoing = isOutgoing
    }
}

package extension TranscriptAmendment {
    /// Fills in `placeholder`, stored as undecryptable, from `copy`, a decrypted copy of the same message.
    static func decrypted(_ placeholder: ChatMessage, as copy: ChatMessage) -> TranscriptAmendment {
        TranscriptAmendment(
            action: .decrypted, targetMessageID: placeholder.id, timestamp: Date(), body: copy.body, htmlBody: copy.htmlBody,
            replyFallbackRange: copy.replyFallbackRange, replyToID: copy.replyToID, replyToJID: copy.replyToJID,
            attachments: copy.attachments, isFromUntrustedDevice: copy.isFromUntrustedDevice, untrustedDevice: copy.soleUntrustedDevice
        )
    }
}

package extension ChatMessage {
    /// Whether the message was edited already and shows the text of `edit`, with the same quote.
    func isEdited(like edit: TranscriptAmendment) -> Bool {
        isEdited && body == edit.body && replyFallbackRange == edit.replyFallbackRange
    }

    /// Whether `amendment` marks the message in a way it is not marked yet.
    func isNewlyMarked(by amendment: TranscriptAmendment) -> Bool {
        guard amendment.isFromUntrustedDevice == true else { return false }
        return amendment.untrustedDevice.map { !untrustedDevices.contains($0) } ?? !isMarkedWithoutDevice
    }

    mutating func apply(_ amendment: TranscriptAmendment) {
        switch amendment.action {
        case .edit:
            // A correction older than the one applied already, such as one read from the archive later, is stale. A retracted
            // message stays without text.
            guard let body = amendment.body, !isRetracted, editedAt.map({ amendment.timestamp >= $0 }) ?? true else { return }
            self.body = body
            htmlBody = amendment.htmlBody
            replyFallbackRange = amendment.replyFallbackRange
            isEdited = true
            editedAt = amendment.timestamp
            if amendment.isEncrypted == true, !isEncrypted {
                isEncrypted = true
                // What came in the clear beside the text must not show as encrypted.
                attachments = amendment.attachments ?? []
                replyToID = amendment.replyToID
                replyToJID = amendment.replyToJID
            }
            markDevice(of: amendment)
        case .retract:
            isRetracted = true
            retractedAt = amendment.timestamp
            body = ""
            htmlBody = nil
            attachments = []
            removeReactions()
            markDevice(of: amendment)
        case .acknowledged:
            isAcknowledged = true
        case .delivery:
            isDelivered = true
        case .displayed:
            isDelivered = true
            isDisplayed = true
        case .error:
            errorText = amendment.errorText
        case .decrypted:
            applyDecrypted(amendment)
        case .serverIDAssigned:
            guard serverID == nil else { return }
            serverID = amendment.serverID
        case .react:
            guard let reaction = amendment.reaction else { return }
            apply(reaction)
        case .callChanged:
            guard call != nil, let changed = amendment.call else { return }
            call = changed
            body = amendment.body ?? ""
            guard let isOutgoing = amendment.isOutgoing else { return }
            self.isOutgoing = isOutgoing
            isDelivered = !isOutgoing
            serverID = amendment.serverID
        }
    }

    /// Marks the message once a device the user has not trusted sent or changed it. A change from a trusted one keeps the mark, since
    /// the message or its files can still be the other device's.
    private mutating func markDevice(of amendment: TranscriptAmendment) {
        if amendment.isFromUntrustedDevice == true {
            markUntrusted(by: amendment.untrustedDevice)
        }
    }

    /// Applies a `decrypted` amendment, so the message reads as its decrypted copy. A retraction keeps it gone, and a
    /// correction's text is the newer one.
    private mutating func applyDecrypted(_ amendment: TranscriptAmendment) {
        isUndecryptable = false
        undecryptableReason = nil
        // A notice has no mark, so one that is set tells of the device that changed the message since.
        markDevice(of: amendment)
        guard !isRetracted else { return }
        replyToID = amendment.replyToID
        replyToJID = amendment.replyToJID
        attachments = amendment.attachments ?? []
        guard !isEdited else { return }
        body = amendment.body ?? ""
        htmlBody = amendment.htmlBody
        replyFallbackRange = amendment.replyFallbackRange
    }
}
