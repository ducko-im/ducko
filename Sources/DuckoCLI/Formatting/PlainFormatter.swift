import DuckoCore
import DuckoXMPP
import Foundation

struct PlainFormatter: CLIFormatter {
    private static let untrustedDeviceMark = " [untrusted device]"

    func formatMessage(_ message: ChatMessage, accountJID: BareJID? = nil, liveSendState: ChatService.LiveSendState? = nil) -> String {
        let timestamp = iso8601(message.timestamp)
        let direction = message.isOutgoing ? "->" : "<-"
        let displayJID = message.isOutgoing ? (accountJID?.description ?? message.fromJID) : message.fromJID
        let body = if message.isRetracted {
            "\(message.fromJID): [retracted]"
        } else if message.isUndecryptable {
            "\(message.fromJID): error: \(message.undecryptableNotice)"
        } else if message.body.hasPrefix("/me ") {
            "* \(displayJID) \(message.body.dropFirst(4))"
        } else {
            "\(message.fromJID): \(senderLineText(message))"
        }
        var line = "[\(timestamp)] \(direction) \(body)"
        if message.isEncrypted {
            line += " [encrypted]"
        }
        if message.isFromUntrustedDevice {
            line += Self.untrustedDeviceMark
        }
        if message.isEdited, !message.isRetracted {
            line += " [edited]"
        }
        switch message.sendState(live: liveSendState) {
        case .read: line += " [read]"
        case .delivered: line += " [delivered]"
        case .sent: line += " [sent]"
        case .unconfirmed: line += " [unconfirmed]"
        case .sending, nil: break
        }
        if let errorText = message.errorText {
            line += " [error: \(errorText)]"
        }
        if let reactions = shownReactionsText(message) {
            line += " \(reactions)"
        }
        for attachment in attachmentsBelowSenderLine(message) {
            line += "\n" + formatFileMessage(fileName: attachment.displayFileName, url: attachment.url, fileSize: attachment.fileSize)
        }
        return line
    }

    func formatEncryptedMessage(_ message: ChatMessage, in conversation: Conversation, accountID: UUID) -> String {
        formatMessage(namingRoomSender(of: message, in: conversation))
    }

    func formatLiveNote(_ note: TimelineNote, in conversation: Conversation, accountID: UUID) -> String {
        formatNote(namingRoomSubject(of: note, in: conversation), contactName: conversation.chatAddress.description)
    }

    func formatUnconfirmedSend(_ message: ChatMessage, in conversation: Conversation, accountID: UUID) -> String {
        unconfirmedSendLine(message, in: conversation)
    }

    func formatDevicesLeftOut(_ leftOut: LeftOutDevices, in conversation: Conversation, suggestsTrusting: Bool, accountID: UUID) -> String {
        devicesLeftOutLine(leftOut, suggestsTrusting: suggestsTrusting)
    }

    func formatNote(_ note: TimelineNote, contactName: String) -> String {
        "[\(iso8601(note.timestamp))] -- \(note.text(contactName: contactName))"
    }

    func formatSearchDay(jid: JID, day: Date, matchCount: Int) -> String {
        searchDayText(jid: jid, day: day, matchCount: matchCount)
    }

    func formatEmptyResult(_ result: CLIEmptyResult) -> String {
        result.message
    }

    func formatCommandResult(_ result: CLICommandResult) -> String {
        result.message
    }

    func formatUsageError(_ line: String) -> String {
        line
    }

    func formatHelp(_ text: String) -> String {
        text
    }

    func formatRosterCommand(_ outcome: RosterCommandOutcome) -> String {
        outcome.message
    }

    func formatAccount(_ account: Account) -> String {
        "\(account.jid) (\(account.id)) \(accountSecurityText(account))"
    }

    func formatContactWithPresence(_ contact: Contact, presence: PresenceService.PresenceStatus?, idleSince: Date?, conversation: Conversation?) -> String {
        let indicator = switch presence {
        case .available:
            "[+]"
        case .away, .xa:
            "[~]"
        case .dnd:
            "[-]"
        case .offline, .none:
            "[ ]"
        }
        let markers = conversationMarkers(isPinned: conversation?.isPinned == true, isMuted: conversation?.isMuted == true, isBlocked: contact.isBlocked)
        return "\(indicator) \(contact.displayName) (\(contact.jid)) [\(contact.subscription.rawValue)]" + idleSuffix(idleSince) + markedSuffix(markers)
    }

    private func markedSuffix(_ markers: [String]) -> String {
        markers.map { " [\($0)]" }.joined()
    }

    func formatGroupHeader(_ group: ContactGroup) -> String {
        "--- \(group.name.collapsedToOneLine ?? "") (\(group.contacts.count)) ---"
    }

    func formatPresence(jid: BareJID, status: String, message: String?) -> String {
        if let message {
            return "\(jid) is \(status): \(message)"
        }
        return "\(jid) is \(status)"
    }

    func formatError(_ error: any Error) -> String {
        "error: \(error.localizedDescription.joiningLines)"
    }

    func formatEvent(_ event: XMPPEvent, isFromUntrustedDevice: Bool, accountID: UUID) -> String? {
        switch event {
        case let .connected(jid): "connected as \(jid)"
        case let .streamResumed(jid): "stream resumed as \(jid)"
        case let .disconnected(reason): formatDisconnect(reason)
        case let .authenticationFailed(failure): authenticationFailedLine(failure)
        case .plainSignInRefused: plainSignInRefusedLine
        case let .messageReceived(message): formatIncomingMessage(message)
        case let .messageCarbonReceived(forwarded): formatCarbonEvent(forwarded, isOutgoing: false)
        case let .messageCarbonSent(forwarded): formatCarbonEvent(forwarded, isOutgoing: true)
        case let .presenceSubscriptionRequest(from: jid): "Subscription request from \(jid)"
        case let .presenceSubscriptionApproved(from: jid): "Subscription approved by \(jid)"
        case let .presenceSubscriptionRevoked(from: jid): "Subscription revoked by \(jid)"
        case let .deliveryReceiptReceived(messageID, from): "delivery receipt: \(messageID.collapsedToOneLine ?? "") from \(from.bareJID)"
        case let .chatMarkerReceived(messageID, .displayed, from): "read marker: \(messageID.collapsedToOneLine ?? "") from \(from.bareJID)"
        case let .messageCorrected(_, newBody, _, from, messageType, _, roomAuthor): "message corrected by \(senderName(from, messageType: messageType, roomAuthor: roomAuthor)): \(newBody)\(isFromUntrustedDevice ? Self.untrustedDeviceMark : "")"
        case let .messageError(_, from, error): "message error from \(from.bareJID): \(error.displayText.collapsedToOneLine ?? "")"
        case let .messageRetracted(originalID, from, messageType, _, roomAuthor): "[retracted] message retracted by \(senderName(from, messageType: messageType, roomAuthor: roomAuthor))\(idSuffix(originalID))\(isFromUntrustedDevice ? Self.untrustedDeviceMark : "")"
        case let .messageReacted(targetID, emojis, message, roomAuthor): reactionText(targetID: targetID, emojis: emojis, message: message, roomAuthor: roomAuthor).map { $0 + (isFromUntrustedDevice ? Self.untrustedDeviceMark : "") }
        case let .messageModerated(originalID, moderator, room, reason, _): formatModeratedMessage(originalID: originalID, moderator: moderator, room: room, reason: reason)
        case let .roomJoined(room, occupancy, isNewlyCreated): formatRoomJoinedMUC(room: room, occupancy: occupancy, isNewlyCreated: isNewlyCreated)
        case let .roomOccupantJoined(room, occupant): "\(room): \(occupant.nickname) joined"
        case let .roomOccupantLeft(room, occupant, reason, _): formatOccupantLeftMUC(room: room, occupant: occupant, reason: reason)
        case let .roomOccupantNickChanged(room, oldNickname, occupant, _): "\(room): \(oldNickname) is now known as \(occupant.nickname)"
        case let .roomSubjectChanged(room, subject, setter): roomSubjectText(room: room, subject: subject, setter: setter)
        case let .roomInviteReceived(invite): formatRoomInviteMUC(invite)
        case let .roomInviteBounced(room, invitee, error): "error: \(RoomInviteBounce(room: room, invitee: invitee, error: error).displayText)"
        case let .roomMessageReceived(message, _): formatIncomingRoomMessage(message)
        case let .mucPrivateMessageReceived(message, _): formatIncomingPrivateMessage(message)
        case let .roomDestroyed(room, reason, alternate): formatRoomDestroyedMUC(room: room, reason: reason, alternate: alternate)
        case let .roomJoinRefused(room, _, error): "error: \(roomJoinRefusedLine(room: room, error: error))"
        case let .jingleFileTransferReceived(offer): formatFileOffer(fileName: offer.fileName, fileSize: offer.fileSize, from: offer.from.bareJID.description, offerID: offer.offerID)
        case let .jingleFileTransferProgress(sid, _, bytesTransferred, totalBytes, bytesPerSecond): formatTransferProgress(sid: sid, bytesTransferred: bytesTransferred, totalBytes: totalBytes, bytesPerSecond: bytesPerSecond)
        case let .jingleFileTransferCompleted(sid, _, transport): formatJingleTransferCompleted(sid: sid, transport: transport)
        case let .jingleFileTransferFailed(sid, _, reason): formatJingleTransferFailed(sid: sid, reason: reason)
        case let .oobIQOfferReceived(offer): formatOOBOffer(offer: offer)
        case .presenceReceived, .iqReceived,
             .rosterUpdated,
             .presenceUpdated, .roomOccupantUpdated, .mucSelfPingFailed, .archivedMessagesLoaded,
             .chatStateChanged, .messageAcknowledged, .chatMarkerReceived,
             .pepItemsPublished, .pepItemsRetracted,
             .vcardAvatarHashReceived,
             .jingleChecksumReceived, .callSessionChanged,
             .blockListLoaded, .contactBlocked, .contactUnblocked:
            nil
        case let .omemoDeviceListReceived(jid, devices, version): "OMEMO devices for \(jid) (\(omemoVersionName(version))): \(devices.map(String.init).joined(separator: ", "))"
        case let .omemoSessionEstablished(jid, deviceID, version, _, _): "OMEMO session established with \(jid) device \(deviceID) (\(omemoVersionName(version)))"
        case let .omemoRecipientsPartial(conversation, dropped): "OMEMO: skipped \(dropped.count.counted("device", "devices")) for \(conversation) — bundles missing"
        case let .omemoSetupChanged(status): omemoSetupLine(status)
        case .omemoEncryptedMessageReceived, .omemoSessionAdvanced: nil
        }
    }

    private func formatModeratedMessage(originalID: String, moderator: String, room: BareJID, reason: String?) -> String {
        "[moderated] message moderated\(byActor(moderator)) in \(room)\(idSuffix(originalID))\(reasonSuffix(reason))"
    }

    private func formatTransferProgress(sid: String, bytesTransferred: Int64, totalBytes: Int64, bytesPerSecond: Double?) -> String {
        let (progress, state) = jingleProgressState(bytesTransferred: bytesTransferred, totalBytes: totalBytes)
        let rate = TransferRate(bytesPerSecond: bytesPerSecond, bytesTransferred: bytesTransferred, totalBytes: totalBytes)
        return formatJingleTransferProgress(
            fileName: sid.collapsedToOneLine ?? "", fileSize: totalBytes, progress: progress, state: state
        ) + transferRateSuffix(rate)
    }

    private func formatOOBOffer(offer: OOBIQOffer) -> String {
        let fileName = oobFileName(offer.url)
        return formatFileOffer(
            fileName: fileName, fileSize: 0,
            from: offer.from.bareJID.description, offerID: offer.offerID
        )
    }

    func formatCall(_ call: Call) -> String {
        "[\(iso8601(call.startedAt))] \(call.direction == .outgoing ? "->" : "<-") \(call.peerJIDString): \(openCallText(call))"
    }

    private func formatCallNotice(_ notice: CallNotice) -> String {
        "[\(iso8601(notice.sentAt))] \(notice.isOutgoing ? "->" : "<-") \(notice.peer): \(notice.text)"
    }

    private func formatCarbonEvent(_ forwarded: ForwardedMessage, isOutgoing: Bool) -> String? {
        if let notice = CallNotice(carbon: forwarded, isOutgoing: isOutgoing) { return formatCallNotice(notice) }
        let jid = isOutgoing ? forwarded.message.to?.bareJID : forwarded.message.from?.bareJID
        let oob = forwarded.message.oobData
        let body = forwarded.message.body ?? oob.first?.url
        guard let jid, let body, printsFromEvent(carbon: forwarded.message) else { return nil }
        let timestamp = iso8601(forwarded.sentTime)
        let direction = isOutgoing ? "->" : "<-"
        let formatted = if body.hasPrefix("/me ") {
            "* \(jid) \(body.dropFirst(4))"
        } else {
            "\(jid): \(body)"
        }
        var line = "[\(timestamp)] \(direction) \(formatted) [carbon]"
        for item in oob where item.url != body {
            line += "\n" + formatFileMessage(fileName: oobFileName(item.url), url: item.url, fileSize: nil)
        }
        return line
    }

    private func formatIncomingMessage(_ message: XMPPMessage) -> String? {
        if let notice = CallNotice(message) { return formatCallNotice(notice) }
        guard let from = message.from?.bareJID else { return nil }
        let oob = message.oobData
        let body = message.body ?? oob.first?.url
        guard let body else { return nil }
        let timestamp = iso8601(sentTime(of: message))
        let formatted = if body.hasPrefix("/me ") {
            "* \(from) \(body.dropFirst(4))"
        } else {
            "\(from): \(body)"
        }
        var line = "[\(timestamp)] <- \(formatted)"
        for item in oob where item.url != body {
            line += "\n" + formatFileMessage(fileName: oobFileName(item.url), url: item.url, fileSize: nil)
        }
        return line
    }

    private func formatRoomJoinedMUC(room: BareJID, occupancy: RoomOccupancy, isNewlyCreated: Bool) -> String {
        var line = "Joined \(room) as \(occupancy.nickname) (\(occupancy.occupants.count.counted("participant", "participants")))"
        if isNewlyCreated {
            line += " [new room]"
        }
        if occupancy.flags.contains(.nonAnonymous) {
            line += " [non-anonymous]"
        }
        if occupancy.flags.contains(.logged) {
            line += " [logged]"
        }
        if let subject = occupancy.subject?.collapsedToOneLine {
            line += " — topic: \(subject)"
        }
        return line
    }

    private func formatOccupantLeftMUC(room: BareJID, occupant: RoomOccupant, reason: OccupantLeaveReason?) -> String {
        "\(room): \(occupant.nickname) \(occupantLeaveText(reason))"
    }

    private func formatRoomInviteMUC(_ invite: RoomInvite) -> String {
        var line = "Room invite: \(inviterName(invite)) invites you to \(invite.room)"
        if let reason = invite.reason?.collapsedToOneLine {
            line += " (\(reason))"
        }
        return line
    }

    private func formatRoomDestroyedMUC(room: BareJID, reason: String?, alternate: BareJID?) -> String {
        var line = "Room \(room) was destroyed"
        if let reason = reason?.collapsedToOneLine {
            line += " (\(reason))"
        }
        if let alternate {
            line += " → \(alternate)"
        }
        return line
    }

    private func formatIncomingRoomMessage(_ message: XMPPMessage) -> String? {
        guard let from = message.from else { return nil }
        let oob = message.oobData
        let body = message.body ?? oob.first?.url
        guard let body else { return nil }
        let nickname = nicknameFromJID(from)
        let timestamp = iso8601(sentTime(of: message))
        let formatted = if body.hasPrefix("/me ") {
            "* \(nickname) \(body.dropFirst(4))"
        } else {
            "\(from.bareJID)/\(nickname): \(body)"
        }
        var line = "[\(timestamp)] <- \(formatted)"
        for item in oob where item.url != body {
            line += "\n" + formatFileMessage(fileName: oobFileName(item.url), url: item.url, fileSize: nil)
        }
        return line
    }

    private func formatIncomingPrivateMessage(_ message: XMPPMessage) -> String? {
        guard let from = message.from else { return nil }
        let oob = message.oobData
        let body = message.body ?? oob.first?.url
        guard let body else { return nil }
        let nickname = nicknameFromJID(from)
        let timestamp = iso8601(sentTime(of: message))
        let formatted = if body.hasPrefix("/me ") {
            "[PM] * \(nickname) \(body.dropFirst(4))"
        } else {
            "[PM] \(from.bareJID)/\(nickname): \(body)"
        }
        var line = "[\(timestamp)] <- \(formatted)"
        for item in oob where item.url != body {
            line += "\n" + formatFileMessage(fileName: oobFileName(item.url), url: item.url, fileSize: nil)
        }
        return line
    }

    private func formatDisconnect(_ reason: DisconnectReason) -> String {
        switch reason {
        case .requested:
            return "disconnected"
        case let .streamError(condition, text):
            return "disconnected: \(AccountService.streamErrorMessage(condition: condition, text: text).collapsedToOneLine ?? "")"
        case let .connectionLost(message):
            return "disconnected: \(AccountService.connectionLostMessage(message).collapsedToOneLine ?? "")"
        case let .redirect(host, port):
            let shownHost = host.collapsedToOneLine ?? ""
            let target = port.map { "\(shownHost):\($0)" } ?? shownHost
            return "redirected to \(target)"
        case let .setupFailed(error):
            return "disconnected: \(error.localizedDescription.joiningLines)"
        }
    }

    // MARK: - Room Formatting

    func formatRoom(_ room: DiscoveredRoom) -> String {
        if let name = room.name?.collapsedToOneLine {
            return "\(name) (\(room.jidString))"
        }
        return room.jidString
    }

    func formatBookmark(_ bookmark: RoomBookmark) -> String {
        let name = bookmark.name?.collapsedToOneLine
        var line = name ?? bookmark.jidString
        if name != nil {
            line += " (\(bookmark.jidString))"
        }
        if bookmark.autojoin {
            line += " [autojoin]"
        }
        if let nick = bookmark.nickname {
            line += " nick: \(nick)"
        }
        return line
    }

    func formatListedRoom(_ conversation: Conversation) -> String {
        let markers = conversationMarkers(isPinned: conversation.isPinned, isMuted: conversation.isMuted, isBlocked: false)
        return "\(conversation.displayTitle) (\(conversation.jid))" + markedSuffix(markers)
    }

    func formatBlockListEntry(_ entry: BlockListEntry) -> String {
        entry.jidString
    }

    func formatRoomParticipant(_ participant: RoomParticipant) -> String {
        var line = "  \(participant.nickname)"
        if let jid = participant.jidString {
            line += " (\(jid))"
        }
        line += " [\(participant.role.rawValue)]"
        return line
    }

    func formatAffiliationGroupHeader(_ affiliation: RoomAffiliation, count: Int) -> String {
        affiliationGroupHeaderText(affiliation, count: count)
    }

    func formatAffiliation(_ item: RoomAffiliationItem) -> String {
        affiliationText(item)
    }

    func formatRefusedAffiliationLists(_ affiliations: [RoomAffiliation], room _: String) -> String {
        refusedAffiliationListsText(affiliations)
    }

    func formatRoomParticipantGroupHeader(_ group: RoomParticipantGroup) -> String {
        "--- \(group.affiliation.displayName) (\(group.participants.count)) ---"
    }

    func formatTransferProgress(fileName: String, fileSize: Int64, progress: Double) -> String {
        let percent = Int(progress * 100)
        return "Uploading \(fileName) (\(formatByteCount(fileSize))): \(percent)%"
    }

    func formatFileMessage(fileName: String, url: String, fileSize: Int64?) -> String {
        var line = "File: \(fileName)"
        if let fileSize {
            line += " (\(formatByteCount(fileSize)))"
        }
        // An encrypted file's link carries its key, so the file is named but its link never printed.
        line += EncryptedFileLink.isMentioned(in: url) ? "\n  encrypted file" : "\n  \(url)"
        return line
    }

    func formatTransfer(_ transfer: FileTransferService.ActiveTransfer) -> String {
        transferLineText(transfer)
    }

    func formatFileOffer(fileName: String, fileSize: Int64, from: String, offerID: String) -> String {
        "[File offer] \(fileName.collapsedToOneLine ?? "") (\(formatByteCount(fileSize))) from \(from) (\(offerID)) — /accept or /decline"
    }

    func formatJingleTransferProgress(fileName: String, fileSize: Int64, progress: Double, state: String) -> String {
        let percent = Int(progress * 100)
        return "\(fileName) (\(formatByteCount(fileSize))): \(state) \(percent)%"
    }

    func formatJingleTransferCompleted(sid: String, transport: JingleTransportKind) -> String {
        "Transfer completed\(sid.collapsedToOneLine.map { ": \($0)" } ?? "") — \(transportLabel(for: transport))"
    }

    func formatJingleTransferFailed(sid: String, reason: JingleTransferFailureReason) -> String {
        "error: \(reason.displayText)\(idSuffix(sid, label: "sid"))"
    }

    private func transportLabel(for transport: JingleTransportKind) -> String {
        switch transport {
        case .socks5: "SOCKS5"
        case .ibb: "IBB"
        }
    }

    func formatTypingIndicator(from jid: JID, state: ChatState) -> String? {
        state == .composing ? "[\(jid) is typing…]" : nil
    }

    func formatTLSInfo(_ info: TLSInfo) -> String {
        var lines: [String] = []
        lines.append("TLS Version: \(info.protocolVersion)")
        lines.append("Cipher Suite: \(info.cipherSuite ?? "Not available")")
        if let subject = info.certificateSubject {
            lines.append("Subject: \(subject)")
        }
        if let issuer = info.certificateIssuer {
            lines.append("Issuer: \(issuer)")
        }
        if let expiry = info.certificateExpiry {
            lines.append("Expires: \(iso8601(expiry))")
        }
        if let fingerprint = info.certificateSHA256 {
            lines.append("SHA-256: \(fingerprint)")
        }
        return lines.joined(separator: "\n")
    }

    func formatServerInfo(_ info: ServerInfo) -> String {
        guard !info.contactAddresses.isEmpty else {
            return "(no server contact information)"
        }
        var lines: [String] = []
        let grouped = Dictionary(grouping: info.contactAddresses, by: \.type)
        for type in ContactAddressType.allCases {
            guard let addresses = grouped[type], !addresses.isEmpty else { continue }
            lines.append("\(type.displayName):")
            for address in addresses {
                lines.append("  \(address.address)")
            }
        }
        return lines.joined(separator: "\n")
    }

    func formatDataForm(_ form: DataFormInfo) -> String {
        var lines: [String] = []
        if let title = form.title { lines.append(title) }
        lines.append(contentsOf: form.instructions)
        for field in form.fields where field.isDisplayed {
            if field.isFixed {
                lines.append(contentsOf: field.values)
                continue
            }
            let marker = field.isRequired ? " (required)" : ""
            let value = dataFormValueText(field)
            lines.append("  \(field.displayLabel)\(marker): \(value.isEmpty ? "(empty)" : value)")
            if let description = field.description { lines.append("    \(description)") }
        }
        return lines.joined(separator: "\n")
    }

    func formatRegistrationForm(_ form: RegistrationFormInfo) -> String {
        var lines: [String] = []
        let kindLabel = form.formKind == .dataForm ? "Data Form" : "Legacy"
        lines.append("Registration Form (\(kindLabel))")
        lines.append("Status: \(form.isRegistered ? "Registered" : "Not registered")")
        if let instructions = form.shownInstructions {
            lines.append("Instructions: \(instructions)")
        }
        if let redirectURL = form.redirectURL {
            lines.append("Register at: \(redirectURL.absoluteString)")
        }
        switch form.formKind {
        case .legacy:
            if !form.legacyFields.isEmpty { lines.append("Fields (all required):") }
            for field in form.legacyFields {
                let value = registrationFieldValueText(field)
                lines.append("  \(field.label): \(value.isEmpty ? "(empty)" : value)")
            }
        case .dataForm:
            lines.append(formatDataForm(form.dataForm))
        }
        if let captcha = form.captcha {
            lines.append(contentsOf: captchaLines(captcha, in: form))
        }
        return lines.joined(separator: "\n")
    }

    private func captchaLines(_ captcha: RegistrationCaptcha, in form: RegistrationFormInfo) -> [String] {
        var lines = ["CAPTCHA" + (captcha.answersRequired.map { " (answer \($0))" } ?? "") + ":"]
        for challenge in captcha.challenges {
            let notes = captchaChallengeNotes(challenge)
            lines.append("  \(captchaChallengeLabel(challenge, in: form))\(notes.isEmpty ? "" : ": " + notes.joined(separator: "; "))")
        }
        if let fallbackText = captcha.fallbackText { lines.append("  \(fallbackText)") }
        if let fallback = captcha.fallbackLink?.absoluteString ?? captcha.fallbackURLText { lines.append("  \(captcha.fallbackLabel): \(fallback)") }
        if captcha.isUnanswerable { lines.append("  \(captchaUnanswerableNote)") }
        return lines
    }

    func formatSearchedChannel(_ channel: SearchedChannel) -> String {
        let name = channel.name?.collapsedToOneLine
        var line = name ?? channel.jidString
        if name != nil {
            line += " (\(channel.jidString))"
        }
        if let userCount = channel.userCount {
            line += " \(userCount) users"
        }
        if let isOpen = channel.isOpen {
            line += isOpen ? " [open]" : " [closed]"
        }
        return line
    }

    func formatOMEMOFingerprint(_ fingerprint: String) -> String {
        OMEMODeviceInfo.formatFingerprint(fingerprint)
    }

    func formatOMEMODevice(_ device: OMEMODeviceInfo) -> String {
        "  \(device.deviceID)  \(omemoFingerprintText(device))  [\(device.trustLevel.rawValue)]\(omemoVersionsSuffix(device.versions))"
    }

    func formatOMEMOTrustChange(jid: String, deviceID: UInt32, trustLevel: OMEMOTrustLevel, fingerprint: String?) -> String {
        omemoTrustChangeText(jid: jid, deviceID: deviceID, trustLevel: trustLevel, fingerprint: fingerprint)
    }

    func formatOMEMOSessionReset(_ report: OMEMOSessionResetReport) -> String {
        ([omemoSessionResetHeading(report)] + report.devices.map { "  \($0.summary)" }).joined(separator: "\n")
    }

    func formatProfile(_ profile: ProfileInfo) -> String {
        var lines: [String] = []
        appendProfileNameFields(profile, to: &lines)
        appendProfileDetailFields(profile, to: &lines)
        if lines.isEmpty { return "(no profile data)" }
        return lines.joined(separator: "\n")
    }

    private func appendProfileNameFields(_ profile: ProfileInfo, to lines: inout [String]) {
        if let fullName = profile.fullName { lines.append("Full Name: \(fullName)") }
        if let nickname = profile.nickname { lines.append("Nickname: \(nickname)") }
        if let givenName = profile.givenName { lines.append("Given Name: \(givenName)") }
        if let familyName = profile.familyName { lines.append("Family Name: \(familyName)") }
        if let organization = profile.organization { lines.append("Organization: \(organization)") }
        if let title = profile.title { lines.append("Title: \(title)") }
        if let role = profile.role { lines.append("Role: \(role)") }
    }

    private func appendProfileDetailFields(_ profile: ProfileInfo, to lines: inout [String]) {
        for email in profile.emails where !email.address.isEmpty {
            lines.append("Email: \(email.address)")
        }
        for tel in profile.telephones where !tel.number.isEmpty {
            lines.append("Phone: \(tel.number)")
        }
        if let url = profile.url { lines.append("URL: \(url)") }
        if let birthday = profile.birthday { lines.append("Birthday: \(birthday)") }
        if let note = profile.note { lines.append("Note: \(note)") }
    }
}
