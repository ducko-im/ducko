import Foundation

public struct ChatMessage: Sendable, Identifiable, Equatable {
    public var id: UUID
    public var conversationID: UUID
    public var stanzaID: String?
    /// The origin-id of a room message the user sent from another device, when it is not the `stanzaID`: their client can
    /// use two, and the room can put an id of its own in the place of the `stanzaID`.
    public var originID: String?
    public var serverID: String?
    public var fromJID: String
    /// Who sent a room's message or a room's private message, beyond the nickname `fromJID` names. Nil for a 1:1
    /// message and for one this device sent.
    public var roomSender: RoomSenderIdentity?
    public var body: String
    public var htmlBody: String?
    public var timestamp: Date
    public var isOutgoing: Bool
    /// The session this message was sent in reports what the server received, so without proof that it arrived, it may
    /// be lost. It stays set once there is proof: `mayNotHaveBeenSent` weighs both.
    public var awaitsAcknowledgement: Bool
    /// The server confirmed that it has this outgoing message.
    public var isAcknowledged: Bool
    public var isDelivered: Bool
    /// The contact has read this outgoing message. Read implies delivered.
    public var isDisplayed: Bool
    public var isEdited: Bool
    public var editedAt: Date?
    public var type: String
    public var replyToID: String?
    /// The author of the message replied to, as the reply names them.
    public var replyToJID: String?
    /// The part of the body that quotes the message replied to, in Unicode scalars, for clients that show no reply.
    public var replyFallbackRange: Range<Int>?
    public var errorText: String?
    public var isRetracted: Bool
    public var retractedAt: Date?
    public var isEncrypted: Bool
    /// An encrypted message this device could not decrypt. It has no body: what it shows is `undecryptableNotice`.
    public var isUndecryptable: Bool
    /// Why an undecryptable message could not be decrypted, when more is known than that it failed.
    public var undecryptableReason: UndecryptableReason?
    /// A decrypted message from, or corrected or retracted from, a device the user has not trusted for encryption.
    public var isFromUntrustedDevice: Bool {
        isMarkedWithoutDevice || !untrustedDevices.isEmpty
    }

    /// The devices behind that mark: those that sent, corrected or retracted the message.
    private(set) var untrustedDevices: Set<OMEMOSenderDevice>
    /// Whether something marked the message without naming its device, as records from before devices were stored do, so
    /// trusting `untrustedDevices` says nothing about it.
    private(set) var isMarkedWithoutDevice: Bool
    public var attachments: [Attachment]
    /// What each person has on this message, one entry per person. An entry stays without emoji once its person removed
    /// them all.
    public internal(set) var reactions: [MessageReaction]
    var reactionOrder: ReactionOrder
    /// The call this message stands for. Such a message was never sent as one, so it has no `stanzaID` and nothing can
    /// correct, retract or answer it. Its body tells of the call in plain text.
    public var call: CallRecord?

    public init(
        id: UUID,
        conversationID: UUID,
        stanzaID: String? = nil,
        originID: String? = nil,
        serverID: String? = nil,
        fromJID: String,
        roomSender: RoomSenderIdentity? = nil,
        body: String,
        htmlBody: String? = nil,
        timestamp: Date,
        isOutgoing: Bool,
        awaitsAcknowledgement: Bool = false,
        isAcknowledged: Bool = false,
        isDelivered: Bool,
        isDisplayed: Bool = false,
        isEdited: Bool,
        editedAt: Date? = nil,
        type: String,
        replyToID: String? = nil,
        replyToJID: String? = nil,
        replyFallbackRange: Range<Int>? = nil,
        errorText: String? = nil,
        isRetracted: Bool = false,
        retractedAt: Date? = nil,
        isEncrypted: Bool = false,
        isUndecryptable: Bool = false,
        undecryptableReason: UndecryptableReason? = nil,
        isFromUntrustedDevice: Bool = false,
        untrustedDevice: OMEMOSenderDevice? = nil,
        attachments: [Attachment] = [],
        reactions: [MessageReaction] = [],
        call: CallRecord? = nil
    ) {
        self.id = id
        self.conversationID = conversationID
        self.stanzaID = stanzaID
        self.originID = originID
        self.serverID = serverID
        self.fromJID = fromJID
        self.roomSender = roomSender
        self.body = body
        self.htmlBody = htmlBody
        self.timestamp = timestamp
        self.isOutgoing = isOutgoing
        self.awaitsAcknowledgement = awaitsAcknowledgement
        self.isAcknowledged = isAcknowledged
        self.isDelivered = isDelivered
        self.isDisplayed = isDisplayed
        self.isEdited = isEdited
        self.editedAt = editedAt
        self.type = type
        self.replyToID = replyToID
        self.replyToJID = replyToJID
        self.replyFallbackRange = replyFallbackRange
        self.errorText = errorText
        self.isRetracted = isRetracted
        self.retractedAt = retractedAt
        self.isEncrypted = isEncrypted
        self.isUndecryptable = isUndecryptable
        self.undecryptableReason = undecryptableReason
        self.untrustedDevices = untrustedDevice.map { [$0] } ?? []
        self.isMarkedWithoutDevice = isFromUntrustedDevice && untrustedDevice == nil
        self.attachments = attachments
        self.reactions = reactions
        self.reactionOrder = ReactionOrder(reactions)
        self.call = call
    }

    /// Marks the message as sent or changed by `device`, which the user has not trusted for encryption, or by one that is
    /// not known when it is nil.
    mutating func markUntrusted(by device: OMEMOSenderDevice?) {
        if let device {
            untrustedDevices.insert(device)
        } else {
            isMarkedWithoutDevice = true
        }
    }

    /// Takes the mark off, for a message shown once every device behind it is trusted. What is stored keeps it. A
    /// message that something marked without naming its device stays marked.
    mutating func removeUntrustedMark() {
        untrustedDevices = []
    }

    /// The device a record of this message names beside its mark. Nil unless it is the only one behind the mark, so a
    /// record never names fewer devices than marked the message.
    var soleUntrustedDevice: OMEMOSenderDevice? {
        !isMarkedWithoutDevice && untrustedDevices.count == 1 ? untrustedDevices.first : nil
    }

    /// The id by which a copy of the user's own room message finds it.
    var originOrStanzaID: String? {
        originID ?? stanzaID
    }

    /// Whether this message is one a user has to read: received, not retracted, and not a call that needs no attention.
    public var countsWhenReceived: Bool {
        !isOutgoing && !isRetracted && call?.isMissed != false
    }

    /// How far an outgoing message is known to have come.
    public enum DeliveryState: Sendable {
        case sent, delivered, read
    }

    /// The furthest this outgoing message is known to have come, or nil when nothing proves that it reached the server.
    /// Nil for a received message and for a call.
    public var deliveryState: DeliveryState? {
        guard isOutgoing, call == nil else { return nil }
        if isDisplayed { return .read }
        if isDelivered { return .delivered }
        return isAcknowledged || serverID != nil ? .sent : nil
    }

    /// Whether this outgoing message may be lost: its acknowledgement is missing and nothing else proves that it
    /// arrived. This also holds while the message is still on its way, so what is shown is asked of `sendState(live:)`. A
    /// failed message says so itself.
    public var mayNotHaveBeenSent: Bool {
        isOutgoing && awaitsAcknowledgement && deliveryState == nil && errorText == nil && !isRetracted
    }

    /// What a message that `mayNotHaveBeenSent` is marked with.
    public static let unconfirmedNotice = "This message may not have been sent"

    /// What a retracted message shows in place of its text.
    public static let retractedNotice = "This message was retracted"

    /// What an undecryptable message shows in place of its text.
    public var undecryptableNotice: String {
        (undecryptableReason ?? .decryptionFailed).text
    }

    /// What the message reads as wherever one line stands for it — a conversation's last-message preview, a
    /// notification. A file received directly arrives with no text, and a shared one with its link as its only text, so
    /// the file's name is what either says.
    public var previewText: String {
        if isUndecryptable { return undecryptableNotice }
        if let file = attachments.linked(by: hidingReplyFallback().body) { return file.displayFileName }
        return body.isEmpty ? attachments.first?.displayFileName ?? "" : body
    }

    /// Whether the body only repeats an attachment's link, as a shared file's message does, so the attachment stands
    /// for the text.
    public var bodyIsAttachmentLink: Bool {
        attachments.areLinked(by: body)
    }

    /// Whether the user can correct this message: one they sent under a stanza id for the correction to name, not
    /// retracted, with text of its own rather than a shared file's link.
    public var isEditable: Bool {
        isOutgoing && !isRetracted && stanzaID != nil && !bodyIsAttachmentLink
    }

    /// Whether a search for `query` finds this message: in its text or in the name of a file attached to it, ignoring
    /// case and diacritics. A received file's message carries no body, so its name is reachable only through its
    /// attachment. A retracted message is never found.
    public func matchesSearch(_ query: String) -> Bool {
        guard !isRetracted else { return false }
        return SearchableText(body).contains(query)
            || attachments.contains { SearchableText($0.displayFileName).contains(query) }
    }

    /// The file this account sent directly from this device, or nil for any other message. An upload has none: its file is the
    /// attachment's `sentFile`.
    public var directlySentFileURL: URL? {
        guard isOutgoing else { return nil }
        return attachments.lazy.compactMap(\.localFileURL).first
    }

    /// Whether this message was received from the same sender as a message received from `fromJID` as `roomSender`.
    /// Both must share the nickname or address, and the occupant id where both carry one, since another of a room's
    /// occupants can take the nickname and reuse a message id.
    public func isReceived(from fromJID: String, as roomSender: RoomSenderIdentity?) -> Bool {
        guard !isOutgoing, self.fromJID == fromJID else { return false }
        guard let occupantID = self.roomSender?.occupantID, let otherOccupantID = roomSender?.occupantID else { return true }
        return occupantID == otherOccupantID
    }

    /// Creates a display-only message for CLI output formatting.
    public static func displayPlaceholder(
        fromJID: String,
        body: String,
        type: String = "chat",
        replyToID: String? = nil
    ) -> ChatMessage {
        ChatMessage(
            id: UUID(),
            conversationID: UUID(),
            fromJID: fromJID,
            body: body,
            timestamp: Date(),
            isOutgoing: true,
            isDelivered: false,
            isEdited: false,
            type: type,
            replyToID: replyToID
        )
    }
}
