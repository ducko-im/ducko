/// Domain events emitted by ``XMPPClient`` for consumption by higher layers.
public enum XMPPEvent: Sendable {
    case connected(FullJID)
    case streamResumed(FullJID)
    case disconnected(DisconnectReason)
    case authenticationFailed(AuthenticationFailure)
    /// The server offered only PLAIN to an account that does not allow it, so the sign-in was refused before the password
    /// went out.
    case plainSignInRefused
    case messageReceived(XMPPMessage)
    case presenceReceived(XMPPPresence)
    case iqReceived(XMPPIQ)
    case rosterUpdated(RosterUpdate)
    case presenceUpdated(from: JID, presence: XMPPPresence)
    case presenceSubscriptionRequest(from: BareJID)
    case presenceSubscriptionApproved(from: BareJID)
    case presenceSubscriptionRevoked(from: BareJID)
    case messageCarbonReceived(ForwardedMessage)
    case messageCarbonSent(ForwardedMessage)
    case archivedMessagesLoaded([ArchivedMessage], fin: MAMFin)
    /// `messageType` tells a room's chat state (`groupchat`) from one in a 1:1 or a room's private chat.
    case chatStateChanged(from: JID, state: ChatState, messageType: XMPPMessage.MessageType)
    /// The server acknowledged a message with a body or an encrypted payload through stream management (XEP-0198), so it
    /// has the message.
    case messageAcknowledged(messageID: String)
    case deliveryReceiptReceived(messageID: String, from: JID)
    case chatMarkerReceived(messageID: String, type: ChatMarkerType, from: JID)
    /// `messageType` tells a room's correction (`groupchat`) from one in a 1:1 or a room's private chat.
    /// `replyFallbackRange` is the part of `newBody` that quotes the message a corrected reply answers. `message` is the
    /// stanza the correction came in, and `roomAuthor` is who sent a room's or a room private chat's correction, as the
    /// stanza showed it.
    case messageCorrected(
        originalID: String, newBody: String, replyFallbackRange: Range<Int>?, from: JID, messageType: XMPPMessage.MessageType,
        message: XMPPMessage, roomAuthor: RoomAuthorIdentity? = nil
    )
    /// `originalID` is the room's stanza-id of the message for a `groupchat` retraction, else the message's own id.
    /// `message` is the stanza the retraction came in, and `roomAuthor` is who sent a room's or a room private chat's
    /// retraction, as the stanza showed it.
    case messageRetracted(
        originalID: String, from: JID, messageType: XMPPMessage.MessageType, message: XMPPMessage, roomAuthor: RoomAuthorIdentity? = nil
    )
    /// `emojis` is the sender's whole set of reactions to the message, so an empty one removes them. `targetID` names the
    /// message as a retraction's `originalID` does. `message` is the stanza the set came in, and `roomAuthor` is who sent
    /// a room's or a room private chat's reaction, as the stanza showed it.
    case messageReacted(targetID: String, emojis: [String], message: XMPPMessage, roomAuthor: RoomAuthorIdentity? = nil)
    /// `message` is the stanza the moderation came in.
    case messageModerated(originalID: String, moderator: String, room: BareJID, reason: String?, message: XMPPMessage)
    case messageError(messageID: String?, from: JID, error: XMPPStanzaError)

    // MUC (XEP-0045)
    case roomJoined(room: BareJID, occupancy: RoomOccupancy, isNewlyCreated: Bool)
    case roomOccupantJoined(room: BareJID, occupant: RoomOccupant)
    /// A present occupant's presence changed what the room reports about them, such as their role or affiliation.
    case roomOccupantUpdated(room: BareJID, occupant: RoomOccupant)
    /// `isSelf` tells the user's own departure, as the room confirmed it, from another occupant's.
    case roomOccupantLeft(room: BareJID, occupant: RoomOccupant, reason: OccupantLeaveReason?, isSelf: Bool)
    /// `isSelf` tells the user's own nickname change, as the room confirmed it, from another occupant's.
    case roomOccupantNickChanged(room: BareJID, oldNickname: String, occupant: RoomOccupant, isSelf: Bool)
    case roomSubjectChanged(room: BareJID, subject: String?, setter: JID?)
    case roomInviteReceived(RoomInvite)
    /// An invitation the user sent to `invitee` came back undelivered or refused.
    case roomInviteBounced(room: BareJID, invitee: BareJID, error: XMPPStanzaError)
    case roomMessageReceived(XMPPMessage, author: RoomAuthorIdentity? = nil)
    case mucPrivateMessageReceived(XMPPMessage, author: RoomAuthorIdentity? = nil)
    case roomDestroyed(room: BareJID, reason: String?, alternateVenue: BareJID?)
    case mucSelfPingFailed(room: BareJID, reason: MUCSelfPingFailure)
    /// The room refused a join, which asked for `nickname`. A presence error without an `<error>` child arrives as an
    /// undefined condition.
    case roomJoinRefused(room: BareJID, nickname: String?, error: XMPPStanzaError)

    // Jingle File Transfer (XEP-0166/0234). A session's events carry the id this side gave its offer, which names the
    // session apart from a later one reusing its sid.
    case jingleFileTransferReceived(JingleFileOffer)
    case jingleFileTransferCompleted(sid: String, offerID: String, transport: JingleTransportKind)
    case jingleFileTransferFailed(sid: String, offerID: String, reason: JingleTransferFailureReason)
    case jingleFileTransferProgress(sid: String, offerID: String, bytesTransferred: Int64, totalBytes: Int64, bytesPerSecond: Double?)
    case jingleChecksumReceived(sid: String, checksum: JingleChecksumInfo)

    /// Calls (XEP-0167). The messages of XEP-0353 arrive as `messageReceived` and the carbon events.
    case callSessionChanged(CallSessionEvent)

    // PEP (XEP-0163)
    case pepItemsPublished(from: BareJID, node: String, items: [PEPItem])
    case pepItemsRetracted(from: BareJID, node: String, itemIDs: [String])

    /// Avatar (XEP-0153 vCard-Based Avatars). `from` is the sending resource, so another resource of the account can be
    /// told from this one.
    case vcardAvatarHashReceived(from: JID, hash: String?)

    // Blocking (XEP-0191). An entry with a resource blocks only that device of the contact.
    case blockListLoaded([JID])
    case contactBlocked(JID)
    case contactUnblocked(JID)

    // OMEMO (XEP-0384)

    /// `version` is the OMEMO version whose device list `devices` is.
    case omemoDeviceListReceived(jid: BareJID, devices: [UInt32], version: OMEMOWireFormat)
    /// `message` is the stanza as received. A message that carries only key material, or one this device read before,
    /// is not reported. `roomAuthor` is who sent a room's or a room private chat's message, as its outer stanza showed it.
    case omemoEncryptedMessageReceived(message: XMPPMessage, outcome: OMEMOReceiveOutcome, roomAuthor: RoomAuthorIdentity? = nil)
    /// `version` is the OMEMO version the session speaks, and the form of `identityKey`. `consumedPreKeyID` names the
    /// one-time pre-key of this device that a contact's key exchange used up, or nil when this device started the session.
    case omemoSessionEstablished(jid: BareJID, deviceID: UInt32, version: OMEMOWireFormat, identityKey: [UInt8], consumedPreKeyID: UInt32?)
    case omemoSessionAdvanced(jid: BareJID, deviceID: UInt32)
    /// Per-message diagnostic: an OMEMO send completed with at least one recipient device skipped (missing bundle).
    /// Fires for peer AND own devices. The outgoing stanza ID is omitted because encrypt runs before the stanza is built —
    /// correlate by `conversation` + temporal proximity.
    case omemoRecipientsPartial(conversation: BareJID, droppedDevices: [DroppedOMEMORecipient])
    /// The outcome of one attempt to set up this device's encryption on this connection.
    case omemoSetupChanged(OMEMOSetupStatus)

    /// OOB IQ (XEP-0066)
    case oobIQOfferReceived(OOBIQOffer)
}

/// Reason the client disconnected.
public enum DisconnectReason: Sendable {
    case requested
    case streamError(XMPPStreamError?, text: String?)
    case connectionLost(String)
    case redirect(host: String, port: UInt16?)
    /// A step after sign-in failed with this error, so the session ended and cannot be resumed.
    case setupFailed(any Error)
}

/// Reason for MUC self-ping failure per XEP-0410.
public enum MUCSelfPingFailure: Sendable {
    case notJoined
    case nickChanged(String)
}

/// Chat state notification per XEP-0085.
public enum ChatState: String, Sendable, CaseIterable {
    case active
    case composing
    case paused
    case inactive
    case gone
}

/// Chat marker type per XEP-0333.
public enum ChatMarkerType: String, Sendable, CaseIterable {
    case received
    case displayed
    case acknowledged
}

/// An incoming OOB IQ file offer per XEP-0066 §3 (IQ-based).
public struct OOBIQOffer: Sendable {
    /// The id this side gave the offer, which accepting or rejecting it takes. `id` is the sender's stanza id, which
    /// another sender can use too.
    public let offerID: String
    public let id: String
    public let from: JID
    public let url: String
    public let desc: String?

    public init(offerID: String, id: String, from: JID, url: String, desc: String?) {
        self.offerID = offerID
        self.id = id
        self.from = from
        self.url = url
        self.desc = desc
    }
}

/// A random id this side gives an offer it received. The ids on the wire are chosen by peers, so two offers, whether
/// from different peers or of different kinds, can carry the same one.
func makeOfferID() -> String {
    hexString((0 ..< 8).map { _ in UInt8.random(in: .min ... .max) })
}
