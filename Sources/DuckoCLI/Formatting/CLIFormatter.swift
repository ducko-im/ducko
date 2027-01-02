import DuckoCore
import DuckoXMPP
import Foundation

protocol CLIFormatter: Sendable {
    /// `liveSendState` is what `ChatService` knows of a message this process sent, ahead of what is stored.
    func formatMessage(_ message: ChatMessage, accountJID: BareJID?, liveSendState: ChatService.LiveSendState?) -> String
    func formatNote(_ note: TimelineNote, contactName: String) -> String
    /// The line that introduces one day of one conversation in the results of a search over all conversations.
    func formatSearchDay(jid: JID, day: Date, matchCount: Int) -> String
    func formatEmptyResult(_ result: CLIEmptyResult) -> String
    func formatCommandResult(_ result: CLICommandResult) -> String
    /// A REPL line saying a command was typed wrong: its usage, or that the command or preference is unknown. JSON
    /// prints it as an `error` record.
    func formatUsageError(_ line: String) -> String
    func formatHelp(_ text: String) -> String
    func formatRosterCommand(_ outcome: RosterCommandOutcome) -> String
    func formatAccount(_ account: Account) -> String
    func formatPresence(jid: BareJID, status: String, message: String?) -> String
    /// `conversation` is the contact's direct chat on the contact's account, when there is one.
    func formatContactWithPresence(_ contact: Contact, presence: PresenceService.PresenceStatus?, idleSince: Date?, conversation: Conversation?) -> String
    func formatGroupHeader(_ group: ContactGroup) -> String
    func formatError(_ error: any Error) -> String
    /// `isFromUntrustedDevice` marks a correction, retraction or reaction that came encrypted from a device the user has not trusted.
    func formatEvent(_ event: XMPPEvent, isFromUntrustedDevice: Bool, accountID: UUID) -> String?
    /// An encrypted message as it was stored on arrival in `conversation`, printed the way `history` prints a stored
    /// message, except that a `/me` line the user sent from another device names the row's sender address rather than
    /// the account's. A room's message names its sender as a room line does, `room/nick`, after `[PM]` in a private chat.
    func formatEncryptedMessage(_ message: ChatMessage, in conversation: Conversation, accountID: UUID) -> String
    /// A note about encryption as it was stored in `conversation`, printed the way `history` prints it, except that it names
    /// the chat by its address and a room's occupant as a room line does.
    func formatLiveNote(_ note: TimelineNote, in conversation: Conversation, accountID: UUID) -> String
    /// The warning that `message`, sent in `conversation`, may be lost: its session ended without a sign that the server
    /// has it.
    func formatUnconfirmedSend(_ message: ChatMessage, in conversation: Conversation, accountID: UUID) -> String
    /// The warning that the people in `leftOut` cannot read a message just sent in `conversation`. The human-readable formats
    /// name the command that trusts a device with `suggestsTrusting`.
    func formatDevicesLeftOut(_ leftOut: LeftOutDevices, in conversation: Conversation, suggestsTrusting: Bool, accountID: UUID) -> String
    /// `jid` is `room/nick` for an occupant typing in a room, and a bare address otherwise.
    func formatTypingIndicator(from jid: JID, state: ChatState) -> String?
    func formatRoom(_ room: DiscoveredRoom) -> String
    func formatRoomParticipant(_ participant: RoomParticipant) -> String
    func formatRoomParticipantGroupHeader(_ group: RoomParticipantGroup) -> String
    func formatAffiliationGroupHeader(_ affiliation: RoomAffiliation, count: Int) -> String
    func formatAffiliation(_ item: RoomAffiliationItem) -> String
    /// The note that names the affiliation lists a room refused to show, printed after the lists it did show.
    func formatRefusedAffiliationLists(_ affiliations: [RoomAffiliation], room: String) -> String
    func formatTransferProgress(fileName: String, fileSize: Int64, progress: Double) -> String
    func formatFileMessage(fileName: String, url: String, fileSize: Int64?) -> String
    func formatTransfer(_ transfer: FileTransferService.ActiveTransfer) -> String
    /// An open call, on this or another of the user's devices.
    func formatCall(_ call: Call) -> String
    func formatBookmark(_ bookmark: RoomBookmark) -> String
    /// A room the user keeps in the contact list.
    func formatListedRoom(_ conversation: Conversation) -> String
    func formatBlockListEntry(_ entry: BlockListEntry) -> String
    func formatProfile(_ profile: ProfileInfo) -> String
    func formatTLSInfo(_ info: TLSInfo) -> String
    func formatServerInfo(_ info: ServerInfo) -> String
    func formatDataForm(_ form: DataFormInfo) -> String
    func formatRegistrationForm(_ form: RegistrationFormInfo) -> String
    func formatSearchedChannel(_ channel: SearchedChannel) -> String
    func formatOMEMOFingerprint(_ fingerprint: String) -> String
    func formatOMEMODevice(_ device: OMEMODeviceInfo) -> String
    /// `fingerprint` is that of the key an approval holds for, or nil for a refusal.
    func formatOMEMOTrustChange(jid: String, deviceID: UInt32, trustLevel: OMEMOTrustLevel, fingerprint: String?) -> String
    func formatOMEMOSessionReset(_ report: OMEMOSessionResetReport) -> String
}

extension CLIFormatter {
    func formatEvent(_ event: XMPPEvent, accountID: UUID) -> String? {
        formatEvent(event, isFromUntrustedDevice: false, accountID: accountID)
    }
}

enum CLIEmptyResult {
    case accounts
    case roster(accountID: UUID)
    case bookmarks(accountID: UUID)
    case blockList(accountID: UUID)
    case rooms
    case roomParticipants(room: String)
    case channels
    case messages
    case omemoIdentity(accountID: UUID)
    /// `isListed` is false when the device lists couldn't be read and nothing is stored, which says nothing about
    /// whether the contact uses encryption.
    case omemoDevices(jid: String, accountID: UUID, isListed: Bool)
    case onlineContacts
    case transfers
    case calls(accountID: UUID)
    case affiliations(RoomAffiliation, room: String)
    case allAffiliations(room: String)
    case roomConfig(room: String)
    case connectionInfo
    case ownAvatar
    case avatar(jid: String)
    case recentMessage(RecentMessagePurpose)
    case moderatableMessage
    case pins(accountID: UUID)

    /// The command that looked for the message, which JSON reports as `purpose`.
    enum RecentMessagePurpose: String {
        case retract, edit, reply, react
    }

    var message: String {
        switch self {
        case .accounts: "No accounts configured."
        case .roster: "No contacts in roster."
        case .bookmarks: "No bookmarks."
        case .blockList: "No blocked addresses."
        case .rooms: "No rooms found."
        case .roomParticipants: "No participants in room."
        case .channels: "No channels found."
        case .messages: "No messages found."
        case .omemoIdentity: "No OMEMO identity found."
        case let .omemoDevices(jid, _, isListed):
            isListed ? "No known OMEMO devices for \(jid)." : "The OMEMO devices of \(jid) can't be listed right now."
        case .onlineContacts: "No contacts online."
        case .transfers: "No active transfers."
        case .calls: "No open calls."
        case .affiliations(.outcast, _): "No banned addresses."
        case let .affiliations(affiliation, _): "No \(affiliationListName(affiliation).lowercased())."
        case .allAffiliations: "No affiliations."
        case .roomConfig: "No configuration fields."
        case .connectionInfo: "No TLS connection info available."
        case .ownAvatar: "No avatar set."
        case let .avatar(jid): "No avatar found for \(jid)."
        case .recentMessage(.retract): "No recent outgoing message to retract."
        case .recentMessage(.edit): "No recent outgoing message to edit."
        case .recentMessage(.reply): "No recent incoming message to reply to."
        case .recentMessage(.react): "No recent message that takes a reaction."
        case .moderatableMessage: "No moderatable message found."
        case .pins: "No pinned contacts or rooms."
        }
    }
}

/// What the human-readable formatters print when a sign-in is refused because the server offered only PLAIN. A command
/// whose own connect is refused follows it with a hint on standard error.
let plainSignInRefusedLine = XMPPClientError.plainSignInRefusedDescription

/// Names a refused password or an unknown account instead of echoing the server's text, as the error a failed connect
/// ends with does.
func authenticationFailedLine(_ failure: AuthenticationFailure) -> String {
    let reason = switch AccountService.passwordRejection(XMPPClientError.authenticationFailed(failure)) {
    case .wrongPassword: "the password is wrong"
    case .unknownAccount: "there's no such account on this server"
    case nil: failure.message.collapsedToOneLine ?? ""
    }
    return "authentication failed: \(reason)"
}

/// The markers the human-readable formatters print after a contact or a listed room, without their brackets.
func conversationMarkers(isPinned: Bool, isMuted: Bool, isBlocked: Bool) -> [String] {
    [isPinned ? "pinned" : nil, isMuted ? "muted" : nil, isBlocked ? "blocked" : nil].compactMap(\.self)
}

/// An account's sign-in settings as the human-readable formatters list them.
func accountSecurityText(_ account: Account) -> String {
    let tls = "TLS: \(account.requireTLS ? "required" : "optional")"
    switch account.signInMethod {
    case .password:
        return "Sign-in: password, PLAIN: \(account.allowsPLAIN ? "allowed" : "refused"), \(tls)"
    case .browser:
        return "Sign-in: browser, \(tls)"
    }
}

/// The line the human-readable formatters print for a message that may not have been sent, with its text on one line.
func unconfirmedSendLine(_ message: ChatMessage, in conversation: Conversation) -> String {
    "\(ChatMessage.unconfirmedNotice) to \(conversation.chatAddress): \(senderLineText(message).collapsedToOneLine ?? "")"
}

/// What a message's sender line says after the sender: the body as it is, a shared file's link included. A file received
/// directly has no body, so the line names the file rather than reading as empty.
func senderLineText(_ message: ChatMessage) -> String {
    message.body.isEmpty ? message.previewText : message.body
}

/// `message` with its sender written as a room line names them: `room/nick` in a room, after `[PM]` in a room's private
/// chat. A 1:1 message stays as it is.
func namingRoomSender(of message: ChatMessage, in conversation: Conversation) -> ChatMessage {
    var named = message
    if conversation.type == .groupchat {
        named.fromJID = "\(conversation.jid)/\(message.fromJID)"
    } else if conversation.occupantNickname != nil {
        named.fromJID = "[PM] \(conversation.chatAddress)"
    }
    return named
}

/// `note` with the occupant it is about written as `namingRoomSender` writes a message's sender.
func namingRoomSubject(of note: TimelineNote, in conversation: Conversation) -> TimelineNote {
    guard let subject = note.subject else { return note }
    var named = note
    if conversation.type == .groupchat {
        named.subject = "\(conversation.jid)/\(subject)"
    } else if conversation.occupantNickname != nil {
        named.subject = "[PM] \(conversation.chatAddress)"
    }
    return named
}

func jingleProgressState(bytesTransferred: Int64, totalBytes: Int64) -> (progress: Double, state: String) {
    let progress = Double(bytesTransferred) / Double(totalBytes)
    let state = progress < 1.0 ? "transferring" : "finishing"
    return (progress, state)
}

/// A direct transfer's rate and time left as the human-readable formatters append them to its progress, or nothing
/// while the rate is not known.
func transferRateSuffix(_ rate: TransferRate?) -> String {
    rate.map { " · \($0.displayText)" } ?? ""
}

/// The line the human-readable formatters print for a setup attempt's outcome.
func omemoSetupLine(_ status: OMEMOSetupStatus) -> String {
    switch status {
    case .complete: "OMEMO: this device's encryption setup is complete"
    case .incomplete: "OMEMO: this device's encryption setup is incomplete; encrypted replies may not reach it"
    case let .refused(condition): "OMEMO: the server refused this device's encryption keys: \(condition.displayText)"
    }
}

/// The line the human-readable formatters print, after their `error:` marker, for a join the room refused.
func roomJoinRefusedLine(room: BareJID, error: XMPPStanzaError) -> String {
    "\(room): \(RoomJoinRefusal(error, attemptedNickname: nil).displayText)"
}

/// A data form field's values as one line of text, with a text-private value hidden.
func dataFormValueText(_ field: RoomConfigField) -> String {
    hidesDataFormValue(field) ? obscuredDataFormValue : field.values.joined(separator: ", ")
}

/// Whether output shows `obscuredDataFormValue` in place of the field's value: a text-private field that has one.
func hidesDataFormValue(_ field: RoomConfigField) -> Bool {
    field.type == "text-private" && field.values.contains { !$0.isEmpty }
}

/// Shown in place of a text-private field's value or a legacy registration password.
let obscuredDataFormValue = "********"

/// The label of a CAPTCHA challenge's field: its question or instruction, else its type.
func captchaChallengeLabel(_ challenge: CaptchaChallenge, in form: RegistrationFormInfo) -> String {
    form.dataForm.fields.first { $0.id == challenge.fieldID }?.displayLabel ?? challenge.variable
}

/// What output says about a CAPTCHA challenge beyond its field: where its image is, and whether Ducko can play it.
func captchaChallengeNotes(_ challenge: CaptchaChallenge) -> [String] {
    var notes: [String] = []
    switch challenge.image {
    case .inline: notes.append("image sent with the form")
    case let .link(url): notes.append("image at \(url.absoluteString)")
    case .unavailable: notes.append("Ducko couldn't display the image")
    case nil: break
    }
    if !challenge.isPlayable { notes.append("Ducko can't play this challenge, use the web page") }
    return notes
}

/// Shown when Ducko can't answer the server's CAPTCHA.
let captchaUnanswerableNote = "Ducko can't answer this server's challenge."

/// A legacy registration field's value as output shows it, with the password obscured.
func registrationFieldValueText(_ field: RegistrationField) -> String {
    field.isSecret && !field.value.isEmpty ? obscuredDataFormValue : field.value
}

func omemoFingerprintText(_ device: OMEMODeviceInfo) -> String {
    device.fingerprint.isEmpty ? "(no fingerprint)" : OMEMODeviceInfo.formatFingerprint(device.fingerprint)
}

/// The OMEMO versions in `versions`, OMEMO 2 first, in the order every format lists them.
func orderedOMEMOVersions(_ versions: Set<OMEMOWireFormat>) -> [OMEMOWireFormat] {
    OMEMOWireFormat.allCases.filter(versions.contains)
}

/// An OMEMO version as the human-readable formats name it.
func omemoVersionName(_ version: OMEMOWireFormat) -> String {
    switch version {
    case .omemo2: "OMEMO 2"
    case .legacy: "legacy"
    }
}

/// The versions a device speaks, after a separator, or nothing when no device list is known.
func omemoVersionsSuffix(_ versions: Set<OMEMOWireFormat>) -> String {
    versions.isEmpty ? "" : "  " + orderedOMEMOVersions(versions).map(omemoVersionName).joined(separator: ", ")
}

func omemoTrustChangeText(jid: String, deviceID: UInt32, trustLevel: OMEMOTrustLevel, fingerprint: String?) -> String {
    "\(trustLevel.rawValue.capitalized) device \(deviceID) for \(jid)" + (fingerprint.map { ": \(OMEMODeviceInfo.formatFingerprint($0))" } ?? ".")
}

/// The command that trusts a device. It also works beside a running session, since each send reads the stored decisions.
let omemoTrustCommand = "ducko omemo trust <jid> <device-id> <fingerprint>"

/// The line the human-readable formatters print for those a message left out.
func devicesLeftOutLine(_ leftOut: LeftOutDevices, suggestsTrusting: Bool) -> String {
    let people = leftOut.people.map { person in
        let ids = person.undecidedDeviceIDs
        let devices = ids.isEmpty ? "no OMEMO devices" : (ids.count == 1 ? "device " : "devices ") + ids.map(String.init).joined(separator: ", ")
        return "\(person.jid) (\(devices))"
    }
    // The line names only device IDs, so the fingerprints to compare come first.
    let hint = suggestsTrusting && leftOut.people.contains { !$0.undecidedDeviceIDs.isEmpty }
        ? ". To see and trust devices, run: ducko omemo devices <jid>, then \(omemoTrustCommand)" : ""
    return "OMEMO: can't read this message: " + people.joined(separator: ", ") + hint
}

/// The line above the devices of a session reset, which says so when there were none.
func omemoSessionResetHeading(_ report: OMEMOSessionResetReport) -> String {
    report.devices.isEmpty ? "No OMEMO devices to reset for \(report.peerJID)." : "Reset the OMEMO sessions with \(report.peerJID):"
}

/// A transfer as `/transfers` lists it in the human-readable formats.
func transferLineText(_ transfer: FileTransferService.ActiveTransfer) -> String {
    let sidSuffix = if let sid = transfer.sid, transfer.method == .jingle { idSuffix(sid, label: "sid") } else { "" }
    return "  \(transfer.fileName) (\(formatByteCount(transfer.fileSize))) [\(transferDirectionName(transfer))/\(transferMethodName(transfer))] "
        + formatTransferState(transfer) + sidSuffix
}

/// A transfer's direction as every format names it.
func transferDirectionName(_ transfer: FileTransferService.ActiveTransfer) -> String {
    transfer.direction == .outgoing ? "outgoing" : "incoming"
}

/// A transfer's method as every format names it.
func transferMethodName(_ transfer: FileTransferService.ActiveTransfer) -> String {
    switch transfer.method {
    case .httpUpload: "http"
    case .jingle: "jingle"
    }
}

/// The name of a room's list of everyone with `affiliation` in the human-readable formats.
func affiliationListName(_ affiliation: RoomAffiliation) -> String {
    switch affiliation {
    case .owner: "Owners"
    case .admin: "Admins"
    case .member: "Members"
    case .outcast: "Banned"
    case .none: "Others"
    }
}

/// The line above a room's affiliation list in the human-readable formats.
func affiliationGroupHeaderText(_ affiliation: RoomAffiliation, count: Int) -> String {
    "--- \(affiliationListName(affiliation)) (\(count)) ---"
}

/// The note naming the affiliation lists a room refused to show, in the human-readable formats.
func refusedAffiliationListsText(_ affiliations: [RoomAffiliation]) -> String {
    "The room doesn't let you see: " + affiliations.map(affiliationListName).joined(separator: ", ")
}

/// One entry of a room's affiliation list in the human-readable formats.
func affiliationText(_ item: RoomAffiliationItem) -> String {
    "  \(item.jidString)" + (item.nickname.map { " (\($0))" } ?? "")
}

func formatByteCount(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

func nicknameFromJID(_ jid: JID) -> String {
    occupantNickname(jid) ?? jid.bareJID.description
}

/// The nickname a room occupant's address carries, or nil for the room's own address.
func occupantNickname(_ jid: JID?) -> String? {
    guard case let .full(occupant) = jid else { return nil }
    return occupant.resourcePart
}

/// The nickname of the occupant a correction, retraction or reaction in a room, or in a room's private chat, came from.
func roomSenderNickname(_ from: JID, messageType: XMPPMessage.MessageType, roomAuthor: RoomAuthorIdentity?) -> String? {
    messageType == .groupchat || roomAuthor != nil ? occupantNickname(from) : nil
}

/// Who sent a correction, retraction or reaction: an occupant's nickname, else the sender's address.
func senderName(_ from: JID, messageType: XMPPMessage.MessageType, roomAuthor: RoomAuthorIdentity?) -> String {
    roomSenderNickname(from, messageType: messageType, roomAuthor: roomAuthor) ?? from.bareJID.description
}

/// A reaction as text: who has which emoji on the message `targetID` now, or that they removed them all. Like history, it
/// goes by what a received set counts as. Nil without a sender.
func reactionText(targetID: String, emojis: [String], message: XMPPMessage, roomAuthor: RoomAuthorIdentity?) -> String? {
    guard let from = message.from else { return nil }
    let sender = senderName(from, messageType: message.messageType ?? .normal, roomAuthor: roomAuthor)
    guard let shownEmojis = ReactionEmoji.receivedSet(emojis).joined(separator: " ").collapsedToOneLine else {
        return "reactions removed by \(sender)\(idSuffix(targetID))"
    }
    return "reaction by \(sender)\(idSuffix(targetID)): \(shownEmojis)"
}

/// The reactions to `message` as the human-readable formatters print them after its text: each emoji, in the order they
/// arrived, with the addresses or nicknames of who has it there. Nil without any.
func shownReactionsText(_ message: ChatMessage) -> String? {
    let reactions = message.shownReactions.map { "\($0.emoji) \($0.people.map(\.address).joined(separator: ", "))" }
    return reactions.isEmpty ? nil : "[reactions: \(reactions.joined(separator: "; "))]"
}

/// Who sent an invitation: their nickname when the room relayed it from their occupant address, else their address.
func inviterName(_ invite: RoomInvite) -> String {
    invite.inviterNickname ?? invite.from.bareJID.description
}

/// A room subject change as text, with the subject on one line, or nil for an empty subject from the room's own
/// address. A room without a subject sends such an empty one to each occupant who joins (XEP-0045).
func roomSubjectText(room: BareJID, subject: String?, setter: JID?) -> String? {
    switch (subject?.collapsedToOneLine, occupantNickname(setter)) {
    case (nil, nil): nil
    case let (nil, nickname?): "\(room): topic cleared by \(nickname)"
    case let (subject?, nickname?): "\(room): topic changed by \(nickname): \(subject)"
    case let (subject?, nil): "\(room): topic: \(subject)"
    }
}

/// A search result day as text. The day is given as its UTC date, the span one transcript file covers.
func searchDayText(jid: JID, day: Date, matchCount: Int) -> String {
    "--- \(jid), \(iso8601Day(day)) (\(matchCount == 1 ? "1 match" : "\(matchCount) matches")) ---"
}

func iso8601Day(_ date: Date) -> String {
    date.formatted(Date.ISO8601FormatStyle().year().month().day())
}

/// Such as " idle 12 min", or empty when the contact has not been idle for a full minute.
func idleSuffix(_ idleSince: Date?) -> String {
    guard let idleSince, let time = IdleTime(since: idleSince) else { return "" }
    return " idle \(time.shortText)"
}

func iso8601(_ date: Date) -> String {
    date.formatted(
        Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    )
}

/// When a live message was sent, as `ChatService` stores it. The account's JID is taken from the message's addressee,
/// the account it came in on.
func sentTime(of message: XMPPMessage) -> Date {
    DelayStamp(in: message, accountJID: message.to?.bareJID)?.sentTime ?? Date()
}

/// Whether a carbon's message prints from its event. The body of a retraction (XEP-0424) or of reactions (XEP-0444) is
/// only the fallback for clients that don't know them, so it never prints. An encrypted message's body and links are
/// outside its encryption, so it prints once stored, through `formatEncryptedMessage`. An error never prints, since its
/// body can be the text of the message that failed.
func printsFromEvent(carbon message: XMPPMessage) -> Bool {
    message.messageType != .error && !message.isEncrypted
        && message.element.child(named: "retract", namespace: XMPPNamespaces.messageRetract) == nil && message.reactions == nil
}

/// The attachments a message's sender line has not already named, each printed on a line of its own. An attachment
/// whose URL is the body is named by the body, and the first attachment of an empty body by `senderLineText`.
func attachmentsBelowSenderLine(_ message: ChatMessage) -> [Attachment] {
    message.attachments.enumerated()
        .filter { index, attachment in attachment.url != message.body && !(message.body.isEmpty && index == 0) }
        .map(\.element)
}

func oobFileName(_ url: String) -> String {
    Attachment.fileName(forLink: url)
}

/// How an occupant left a room, with the moderator's nickname and the reason each on one line.
func occupantLeaveText(_ reason: OccupantLeaveReason?) -> String {
    switch reason {
    case let .kicked(actor, r):
        "was kicked" + byActor(actor) + reasonSuffix(r)
    case let .banned(actor, r):
        "was banned" + byActor(actor) + reasonSuffix(r)
    case let .affiliationChanged(actor, r):
        "was removed (affiliation change)" + byActor(actor) + reasonSuffix(r)
    case .serviceShutdown:
        "was removed (service shutdown)"
    case nil:
        "left"
    }
}

/// " by" and the moderator's nickname on one line, or nothing for a blank one.
func byActor(_ actor: String?) -> String {
    actor?.collapsedToOneLine.map { " by \($0)" } ?? ""
}

/// " (id: " and a message id on one line, or another id under its own `label`, or nothing for a blank one.
func idSuffix(_ id: String, label: String = "id") -> String {
    id.collapsedToOneLine.map { " (\(label): \($0))" } ?? ""
}

/// ": " and a room-supplied reason on one line, or nothing for a blank one.
func reasonSuffix(_ reason: String?) -> String {
    reason?.collapsedToOneLine.map { ": \($0)" } ?? ""
}
