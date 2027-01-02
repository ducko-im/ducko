import DuckoCore
import DuckoXMPP
import Foundation

struct ANSIFormatter: CLIFormatter {
    // MARK: - ANSI Codes

    private enum Color {
        static let reset = "\u{001B}[0m"
        static let red = "\u{001B}[31m"
        static let green = "\u{001B}[32m"
        static let yellow = "\u{001B}[33m"
        static let cyan = "\u{001B}[36m"
        static let dim = "\u{001B}[2m"
        static let bold = "\u{001B}[1m"
    }

    private static let untrustedDeviceMark = " \(Color.yellow)[untrusted device]\(Color.reset)"

    // MARK: - CLIFormatter

    func formatMessage(_ message: ChatMessage, accountJID: BareJID? = nil, liveSendState: ChatService.LiveSendState? = nil) -> String {
        let timestamp = iso8601(message.timestamp)
        let direction = message.isOutgoing ? "->" : "<-"
        let color = message.isOutgoing ? Color.cyan : Color.green
        let displayJID = message.isOutgoing ? (accountJID?.description ?? message.fromJID) : message.fromJID
        let body = if message.isRetracted {
            "\(message.fromJID): \(Color.dim)[retracted]"
        } else if message.isUndecryptable {
            "\(message.fromJID): \(Color.red)error: \(message.undecryptableNotice)"
        } else if message.body.hasPrefix("/me ") {
            "* \(displayJID) \(message.body.dropFirst(4))"
        } else {
            "\(message.fromJID): \(styledBody(senderLineText(message)))"
        }
        var line = "\(Color.dim)[\(timestamp)]\(Color.reset) \(color)\(direction) \(body)\(Color.reset)"
        if message.isEncrypted {
            line += " \(Color.green)\(Color.dim)[encrypted]\(Color.reset)"
        }
        if message.isFromUntrustedDevice {
            line += Self.untrustedDeviceMark
        }
        if message.isEdited, !message.isRetracted {
            line += " \(Color.dim)[edited]\(Color.reset)"
        }
        switch message.sendState(live: liveSendState) {
        case .read: line += " \(Color.green)\u{2713}\u{2713}\(Color.reset)"
        case .delivered: line += " \(Color.green)\u{2713}\(Color.reset)"
        case .sent: line += " \(Color.dim)[sent]\(Color.reset)"
        case .unconfirmed: line += " \(Color.yellow)[unconfirmed]\(Color.reset)"
        case .sending, nil: break
        }
        if let errorText = message.errorText {
            line += " \(Color.red)[error: \(errorText)]\(Color.reset)"
        }
        if let reactions = shownReactionsText(message) {
            line += " \(Color.dim)\(reactions)\(Color.reset)"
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
        "\(Color.yellow)⚠ \(unconfirmedSendLine(message, in: conversation))\(Color.reset)"
    }

    func formatDevicesLeftOut(_ leftOut: LeftOutDevices, in conversation: Conversation, suggestsTrusting: Bool, accountID: UUID) -> String {
        "\(Color.yellow)⚠ \(devicesLeftOutLine(leftOut, suggestsTrusting: suggestsTrusting))\(Color.reset)"
    }

    func formatNote(_ note: TimelineNote, contactName: String) -> String {
        "\(Color.dim)[\(iso8601(note.timestamp))] -- \(note.text(contactName: contactName))\(Color.reset)"
    }

    func formatSearchDay(jid: JID, day: Date, matchCount: Int) -> String {
        "\(Color.bold)\(searchDayText(jid: jid, day: day, matchCount: matchCount))\(Color.reset)"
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
        "\(outcome.isComplete ? Color.green : Color.yellow)\(outcome.message)\(Color.reset)"
    }

    func formatAccount(_ account: Account) -> String {
        "\(Color.bold)\(account.jid)\(Color.reset) \(Color.dim)(\(account.id)) \(accountSecurityText(account))\(Color.reset)"
    }

    func formatContactWithPresence(_ contact: Contact, presence: PresenceService.PresenceStatus?, idleSince: Date?, conversation: Conversation?) -> String {
        let isOffline = presence == .offline || presence == nil
        let dot = isOffline ? "○" : "●"
        let color = switch presence {
        case .available:
            Color.green
        case .away, .xa:
            Color.yellow
        case .dnd:
            Color.red
        case .offline, .none:
            Color.dim
        }
        let markers = conversationMarkers(isPinned: conversation?.isPinned == true, isMuted: conversation?.isMuted == true, isBlocked: contact.isBlocked)
        return "\(color)\(dot)\(Color.reset) \(Color.bold)\(contact.displayName)\(Color.reset) (\(contact.jid)) \(Color.dim)[\(contact.subscription.rawValue)]\(Color.reset)"
            + idleSuffix(idleSince) + markedSuffix(markers)
    }

    /// Each marker in brackets, dimmed like the subscription bracket.
    private func markedSuffix(_ markers: [String]) -> String {
        markers.map { " \(Color.dim)[\($0)]\(Color.reset)" }.joined()
    }

    func formatGroupHeader(_ group: ContactGroup) -> String {
        "\(Color.bold)--- \(group.name.collapsedToOneLine ?? "") (\(group.contacts.count)) ---\(Color.reset)"
    }

    func formatPresence(jid: BareJID, status: String, message: String?) -> String {
        let color: String = switch status {
        case "available", "chat":
            Color.green
        case "dnd":
            Color.red
        default:
            Color.yellow
        }
        if let message {
            return "\(color)\(jid)\(Color.reset) is \(color)\(status)\(Color.reset): \(message)"
        }
        return "\(color)\(jid)\(Color.reset) is \(color)\(status)\(Color.reset)"
    }

    func formatError(_ error: any Error) -> String {
        "\(Color.red)error: \(error.localizedDescription.joiningLines)\(Color.reset)"
    }

    func formatEvent(_ event: XMPPEvent, isFromUntrustedDevice: Bool, accountID: UUID) -> String? {
        switch event {
        case let .connected(jid): "\(Color.green)connected as \(jid)\(Color.reset)"
        case let .streamResumed(jid): "\(Color.green)stream resumed as \(jid)\(Color.reset)"
        case let .disconnected(reason): formatDisconnect(reason)
        case let .authenticationFailed(failure): "\(Color.red)\(authenticationFailedLine(failure))\(Color.reset)"
        case .plainSignInRefused: "\(Color.red)\(plainSignInRefusedLine)\(Color.reset)"
        case let .messageReceived(message): formatIncomingMessage(message)
        case let .messageCarbonReceived(forwarded): formatCarbonEvent(forwarded, isOutgoing: false)
        case let .messageCarbonSent(forwarded): formatCarbonEvent(forwarded, isOutgoing: true)
        case let .presenceSubscriptionRequest(from: jid): "\(Color.yellow)⚡ Subscription request from \(jid) — use /approve or /deny\(Color.reset)"
        case let .presenceSubscriptionApproved(from: jid): "\(Color.green)✓ Subscription approved by \(jid)\(Color.reset)"
        case let .presenceSubscriptionRevoked(from: jid): "\(Color.yellow)✗ Subscription revoked by \(jid)\(Color.reset)"
        case let .deliveryReceiptReceived(messageID, from): "\(Color.dim)\u{2713} delivery receipt: \(messageID.collapsedToOneLine ?? "") from \(from.bareJID)\(Color.reset)"
        case let .chatMarkerReceived(messageID, .displayed, from): "\(Color.dim)\u{2713}\u{2713} read marker: \(messageID.collapsedToOneLine ?? "") from \(from.bareJID)\(Color.reset)"
        case let .messageCorrected(_, newBody, _, from, messageType, _, roomAuthor): "\(Color.yellow)message corrected by \(senderName(from, messageType: messageType, roomAuthor: roomAuthor)): \(newBody)\(Color.reset)\(isFromUntrustedDevice ? Self.untrustedDeviceMark : "")"
        case let .messageError(_, from, error): "\(Color.red)message error from \(from.bareJID): \(error.displayText.collapsedToOneLine ?? "")\(Color.reset)"
        case let .messageRetracted(originalID, from, messageType, _, roomAuthor): "\(Color.dim)\u{2298} message retracted by \(senderName(from, messageType: messageType, roomAuthor: roomAuthor))\(idSuffix(originalID))\(Color.reset)\(isFromUntrustedDevice ? Self.untrustedDeviceMark : "")"
        case let .messageReacted(targetID, emojis, message, roomAuthor): reactionText(targetID: targetID, emojis: emojis, message: message, roomAuthor: roomAuthor).map { "\(Color.dim)\($0)\(Color.reset)\(isFromUntrustedDevice ? Self.untrustedDeviceMark : "")" }
        case let .messageModerated(originalID, moderator, room, reason, _): formatModeratedMessage(originalID: originalID, moderator: moderator, room: room, reason: reason)
        case let .roomJoined(room, occupancy, isNewlyCreated): formatRoomJoinedMUC(room: room, occupancy: occupancy, isNewlyCreated: isNewlyCreated)
        case let .roomOccupantJoined(room, occupant): "\(Color.yellow)\(room): \(occupant.nickname) joined\(Color.reset)"
        case let .roomOccupantLeft(room, occupant, reason, _): formatOccupantLeftMUC(room: room, occupant: occupant, reason: reason)
        case let .roomOccupantNickChanged(room, oldNickname, occupant, _): "\(Color.yellow)\(room): \(oldNickname) is now known as \(occupant.nickname)\(Color.reset)"
        case let .roomSubjectChanged(room, subject, setter): formatRoomSubject(room: room, subject: subject, setter: setter)
        case let .roomInviteReceived(invite): formatRoomInviteMUC(invite)
        case let .roomInviteBounced(room, invitee, error): "\(Color.red)error: \(RoomInviteBounce(room: room, invitee: invitee, error: error).displayText)\(Color.reset)"
        case let .roomMessageReceived(message, _): formatIncomingRoomMessage(message)
        case let .mucPrivateMessageReceived(message, _): formatIncomingPrivateMessage(message)
        case let .roomDestroyed(room, reason, alternate): formatRoomDestroyedMUC(room: room, reason: reason, alternate: alternate)
        case let .roomJoinRefused(room, _, error): "\(Color.red)error: \(roomJoinRefusedLine(room: room, error: error))\(Color.reset)"
        case let .jingleFileTransferReceived(offer): formatFileOffer(fileName: offer.fileName, fileSize: offer.fileSize, from: offer.from.bareJID.description, offerID: offer.offerID)
        case let .jingleFileTransferProgress(sid, _, bytesTransferred, totalBytes, bytesPerSecond): formatTransferProgress(sid: sid, bytesTransferred: bytesTransferred, totalBytes: totalBytes, bytesPerSecond: bytesPerSecond)
        case let .jingleFileTransferCompleted(sid, _, transport): formatJingleTransferCompleted(sid: sid, transport: transport)
        case let .jingleFileTransferFailed(sid, _, reason): formatJingleTransferFailed(sid: sid, reason: reason)
        case let .oobIQOfferReceived(offer): formatOOBOffer(offer: offer)
        case let .omemoDeviceListReceived(jid, devices, version):
            "\(Color.dim)OMEMO devices for \(jid) (\(omemoVersionName(version))): \(devices.map(String.init).joined(separator: ", "))\(Color.reset)"
        case let .omemoSessionEstablished(jid, deviceID, version, _, _): "\(Color.green)OMEMO session established with \(jid) device \(deviceID) (\(omemoVersionName(version)))\(Color.reset)"
        case let .omemoRecipientsPartial(conversation, dropped): "\(Color.yellow)⚠ OMEMO: skipped \(dropped.count.counted("device", "devices")) for \(conversation) — bundles missing\(Color.reset)"
        case let .omemoSetupChanged(status): "\(status == .complete ? Color.green : Color.yellow)\(omemoSetupLine(status))\(Color.reset)"
        case .presenceReceived, .iqReceived,
             .rosterUpdated,
             .presenceUpdated, .roomOccupantUpdated, .mucSelfPingFailed, .archivedMessagesLoaded,
             .chatStateChanged, .messageAcknowledged, .chatMarkerReceived,
             .pepItemsPublished, .pepItemsRetracted,
             .vcardAvatarHashReceived,
             .jingleChecksumReceived, .callSessionChanged,
             .blockListLoaded, .contactBlocked, .contactUnblocked, .omemoEncryptedMessageReceived, .omemoSessionAdvanced:
            nil
        }
    }

    private func formatModeratedMessage(originalID: String, moderator: String, room: BareJID, reason: String?) -> String {
        "\(Color.dim)\u{2298} message moderated\(byActor(moderator)) in \(room)\(idSuffix(originalID))\(reasonSuffix(reason))\(Color.reset)"
    }

    private func formatRoomSubject(room: BareJID, subject: String?, setter: JID?) -> String? {
        roomSubjectText(room: room, subject: subject, setter: setter).map { "\(Color.yellow)\($0)\(Color.reset)" }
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

    // MARK: - Room Formatting

    func formatRoom(_ room: DiscoveredRoom) -> String {
        if let name = room.name?.collapsedToOneLine {
            return "\(Color.bold)\(name)\(Color.reset) (\(room.jidString))"
        }
        return room.jidString
    }

    func formatBookmark(_ bookmark: RoomBookmark) -> String {
        let name = bookmark.name?.collapsedToOneLine
        var line = "\(Color.bold)\(name ?? bookmark.jidString)\(Color.reset)"
        if name != nil {
            line += " (\(bookmark.jidString))"
        }
        if bookmark.autojoin {
            line += " \(Color.green)[autojoin]\(Color.reset)"
        }
        if let nick = bookmark.nickname {
            line += " \(Color.dim)nick: \(nick)\(Color.reset)"
        }
        return line
    }

    func formatListedRoom(_ conversation: Conversation) -> String {
        let markers = conversationMarkers(isPinned: conversation.isPinned, isMuted: conversation.isMuted, isBlocked: false)
        return "\(Color.bold)\(conversation.displayTitle)\(Color.reset) (\(conversation.jid))" + markedSuffix(markers)
    }

    func formatBlockListEntry(_ entry: BlockListEntry) -> String {
        "\(Color.bold)\(entry.jidString)\(Color.reset)"
    }

    func formatRoomParticipant(_ participant: RoomParticipant) -> String {
        var line = "  \(Color.green)\(participant.nickname)\(Color.reset)"
        if let jid = participant.jidString {
            line += " (\(jid))"
        }
        line += " \(Color.dim)[\(participant.role.rawValue)]\(Color.reset)"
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
        "\(Color.bold)--- \(group.affiliation.displayName) (\(group.participants.count)) ---\(Color.reset)"
    }

    func formatCall(_ call: Call) -> String {
        formatCallLine(openCallText(call), with: call.peerJIDString, isOutgoing: call.direction == .outgoing, at: call.startedAt)
    }

    private func formatCallNotice(_ notice: CallNotice) -> String {
        formatCallLine(notice.text, with: notice.peer.description, isOutgoing: notice.isOutgoing, at: notice.sentAt)
    }

    private func formatCallLine(_ text: String, with peer: String, isOutgoing: Bool, at date: Date) -> String {
        let (direction, color) = isOutgoing ? ("->", Color.cyan) : ("<-", Color.green)
        return "\(Color.dim)[\(iso8601(date))]\(Color.reset) \(color)\(direction) \(peer): \(text)\(Color.reset)"
    }

    private func formatCarbonEvent(_ forwarded: ForwardedMessage, isOutgoing: Bool) -> String? {
        if let notice = CallNotice(carbon: forwarded, isOutgoing: isOutgoing) { return formatCallNotice(notice) }
        let jid = isOutgoing ? forwarded.message.to?.bareJID : forwarded.message.from?.bareJID
        let oob = forwarded.message.oobData
        let body = forwarded.message.body ?? oob.first?.url
        guard let jid, let body, printsFromEvent(carbon: forwarded.message) else { return nil }
        let timestamp = iso8601(forwarded.sentTime)
        let direction = isOutgoing ? "->" : "<-"
        let color = isOutgoing ? Color.cyan : Color.green
        let formatted = if body.hasPrefix("/me ") {
            "* \(jid) \(body.dropFirst(4))"
        } else {
            "\(jid): \(styledBody(body))"
        }
        var line = "\(Color.dim)[\(timestamp)]\(Color.reset) \(color)\(direction) \(formatted) [carbon]\(Color.reset)"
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
            "\(from): \(styledBody(body))"
        }
        var line = "\(Color.dim)[\(timestamp)]\(Color.reset) \(Color.green)<- \(formatted)\(Color.reset)"
        for item in oob where item.url != body {
            line += "\n" + formatFileMessage(fileName: oobFileName(item.url), url: item.url, fileSize: nil)
        }
        return line
    }

    private func formatRoomJoinedMUC(room: BareJID, occupancy: RoomOccupancy, isNewlyCreated: Bool) -> String {
        var line = "\(Color.green)Joined \(Color.bold)\(room)\(Color.reset)\(Color.green) as \(occupancy.nickname) (\(occupancy.occupants.count.counted("participant", "participants")))\(Color.reset)"
        if isNewlyCreated {
            line += " \(Color.yellow)[new room]\(Color.reset)"
        }
        if occupancy.flags.contains(.nonAnonymous) {
            line += " \(Color.yellow)[non-anonymous]\(Color.reset)"
        }
        if occupancy.flags.contains(.logged) {
            line += " \(Color.yellow)[logged]\(Color.reset)"
        }
        if let subject = occupancy.subject?.collapsedToOneLine {
            line += " \(Color.dim)— topic: \(subject)\(Color.reset)"
        }
        return line
    }

    private func formatOccupantLeftMUC(room: BareJID, occupant: RoomOccupant, reason: OccupantLeaveReason?) -> String {
        "\(Color.yellow)\(room): \(occupant.nickname) \(occupantLeaveText(reason))\(Color.reset)"
    }

    private func formatRoomInviteMUC(_ invite: RoomInvite) -> String {
        var line = "\(Color.yellow)Room invite: \(inviterName(invite)) invites you to \(Color.bold)\(invite.room)\(Color.reset)"
        if let reason = invite.reason?.collapsedToOneLine {
            line += "\(Color.yellow) (\(reason))\(Color.reset)"
        }
        return line
    }

    private func formatRoomDestroyedMUC(room: BareJID, reason: String?, alternate: BareJID?) -> String {
        var line = "\(Color.red)Room \(room) was destroyed\(Color.reset)"
        if let reason = reason?.collapsedToOneLine {
            line += " \(Color.dim)(\(reason))\(Color.reset)"
        }
        if let alternate {
            line += " \(Color.dim)→ \(alternate)\(Color.reset)"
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
            "\(from.bareJID)/\(nickname): \(styledBody(body))"
        }
        var line = "\(Color.dim)[\(timestamp)]\(Color.reset) \(Color.green)<- \(formatted)\(Color.reset)"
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
            "[PM] \(from.bareJID)/\(nickname): \(styledBody(body))"
        }
        var line = "\(Color.dim)[\(timestamp)]\(Color.reset) \(Color.cyan)<- \(formatted)\(Color.reset)"
        for item in oob where item.url != body {
            line += "\n" + formatFileMessage(fileName: oobFileName(item.url), url: item.url, fileSize: nil)
        }
        return line
    }

    private func styledBody(_ body: String) -> String {
        let blocks = MessageStylingParser.parse(body)
        return MessageStylingANSIRenderer.render(blocks)
    }

    private func formatDisconnect(_ reason: DisconnectReason) -> String {
        switch reason {
        case .requested:
            return "\(Color.yellow)disconnected\(Color.reset)"
        case let .streamError(condition, text):
            return "\(Color.red)disconnected: \(AccountService.streamErrorMessage(condition: condition, text: text).collapsedToOneLine ?? "")\(Color.reset)"
        case let .connectionLost(message):
            return "\(Color.red)disconnected: \(AccountService.connectionLostMessage(message).collapsedToOneLine ?? "")\(Color.reset)"
        case let .redirect(host, port):
            let shownHost = host.collapsedToOneLine ?? ""
            let target = port.map { "\(shownHost):\($0)" } ?? shownHost
            return "\(Color.yellow)redirected to \(target)\(Color.reset)"
        case let .setupFailed(error):
            return "\(Color.red)disconnected: \(error.localizedDescription.joiningLines)\(Color.reset)"
        }
    }

    func formatTransferProgress(fileName: String, fileSize: Int64, progress: Double) -> String {
        "\r\(Color.cyan)\(fileName)\(Color.reset) (\(formatByteCount(fileSize))) \(progressBar(progress)) \(Int(progress * 100))%"
    }

    func formatFileMessage(fileName: String, url: String, fileSize: Int64?) -> String {
        var line = "\(Color.bold)\u{1F4CE} \(fileName)\(Color.reset)"
        if let fileSize {
            line += " (\(formatByteCount(fileSize)))"
        }
        // An encrypted file's link carries its key, so the file is named but its link never printed.
        line += EncryptedFileLink.isMentioned(in: url) ? "\n  \(Color.dim)encrypted file\(Color.reset)" : "\n  \(Color.cyan)\(url)\(Color.reset)"
        return line
    }

    func formatTransfer(_ transfer: FileTransferService.ActiveTransfer) -> String {
        transferLineText(transfer)
    }

    func formatFileOffer(fileName: String, fileSize: Int64, from: String, offerID: String) -> String {
        "\(Color.yellow)\u{1F4E5} [File offer] \(fileName.collapsedToOneLine ?? "") (\(formatByteCount(fileSize))) from \(from) (\(offerID)) \u{2014} /accept or /decline\(Color.reset)"
    }

    func formatJingleTransferProgress(fileName: String, fileSize: Int64, progress: Double, state: String) -> String {
        "\r\(Color.cyan)\(fileName)\(Color.reset) (\(formatByteCount(fileSize))) \(progressBar(progress)) \(state) \(Int(progress * 100))%"
    }

    func formatJingleTransferCompleted(sid: String, transport: JingleTransportKind) -> String {
        "\(Color.green)\u{2705} Transfer completed\(sid.collapsedToOneLine.map { ": \($0)" } ?? "") \u{2014} \(transportLabel(for: transport))\(Color.reset)"
    }

    func formatJingleTransferFailed(sid: String, reason: JingleTransferFailureReason) -> String {
        "\(Color.red)error: \(reason.displayText)\(idSuffix(sid, label: "sid"))\(Color.reset)"
    }

    private func transportLabel(for transport: JingleTransportKind) -> String {
        switch transport {
        case .socks5: "SOCKS5"
        case .ibb: "IBB"
        }
    }

    private func progressBar(_ progress: Double) -> String {
        let barWidth = 20
        let filled = Int(progress * Double(barWidth))
        let empty = barWidth - filled
        let bar = String(repeating: "\u{2588}", count: filled) + String(repeating: "\u{2591}", count: empty)
        return "\(Color.green)\(bar)\(Color.reset)"
    }

    func formatTypingIndicator(from jid: JID, state: ChatState) -> String? {
        state == .composing ? "\(Color.dim)[\(jid) is typing…]\(Color.reset)" : nil
    }

    func formatTLSInfo(_ info: TLSInfo) -> String {
        var lines: [String] = []
        lines.append("\(Color.bold)TLS Version:\(Color.reset) \(info.protocolVersion)")
        lines.append("\(Color.bold)Cipher Suite:\(Color.reset) \(info.cipherSuite ?? "Not available")")
        if let subject = info.certificateSubject {
            lines.append("\(Color.bold)Subject:\(Color.reset) \(subject)")
        }
        if let issuer = info.certificateIssuer {
            lines.append("\(Color.bold)Issuer:\(Color.reset) \(issuer)")
        }
        if let expiry = info.certificateExpiry {
            lines.append("\(Color.bold)Expires:\(Color.reset) \(iso8601(expiry))")
        }
        if let fingerprint = info.certificateSHA256 {
            lines.append("\(Color.bold)SHA-256:\(Color.reset) \(fingerprint)")
        }
        return lines.joined(separator: "\n")
    }

    func formatServerInfo(_ info: ServerInfo) -> String {
        guard !info.contactAddresses.isEmpty else {
            return "\(Color.dim)(no server contact information)\(Color.reset)"
        }
        var lines: [String] = []
        let grouped = Dictionary(grouping: info.contactAddresses, by: \.type)
        for type in ContactAddressType.allCases {
            guard let addresses = grouped[type], !addresses.isEmpty else { continue }
            lines.append("\(Color.bold)\(type.displayName):\(Color.reset)")
            for address in addresses {
                lines.append("  \(Color.cyan)\(address.address)\(Color.reset)")
            }
        }
        return lines.joined(separator: "\n")
    }

    func formatDataForm(_ form: DataFormInfo) -> String {
        var lines: [String] = []
        if let title = form.title { lines.append("\(Color.bold)\(title)\(Color.reset)") }
        lines.append(contentsOf: form.instructions)
        for field in form.fields where field.isDisplayed {
            if field.isFixed {
                lines.append(contentsOf: field.values.map { "\(Color.bold)\($0)\(Color.reset)" })
                continue
            }
            let marker = field.isRequired ? " \(Color.yellow)(required)\(Color.reset)" : ""
            let value = dataFormValueText(field)
            let shownValue = value.isEmpty ? "\(Color.dim)(empty)\(Color.reset)" : value
            lines.append("  \(Color.cyan)\(field.displayLabel)\(Color.reset)\(marker): \(shownValue)")
            if let description = field.description { lines.append("    \(Color.dim)\(description)\(Color.reset)") }
        }
        return lines.joined(separator: "\n")
    }

    func formatRegistrationForm(_ form: RegistrationFormInfo) -> String {
        var lines: [String] = []
        let kindLabel = form.formKind == .dataForm ? "Data Form" : "Legacy"
        lines.append("\(Color.bold)Registration Form (\(kindLabel))\(Color.reset)")
        let statusColor = form.isRegistered ? Color.green : Color.dim
        lines.append("\(Color.bold)Status:\(Color.reset) \(statusColor)\(form.isRegistered ? "Registered" : "Not registered")\(Color.reset)")
        if let instructions = form.shownInstructions {
            lines.append("\(Color.bold)Instructions:\(Color.reset) \(instructions)")
        }
        if let redirectURL = form.redirectURL {
            lines.append("\(Color.bold)Register at:\(Color.reset) \(redirectURL.absoluteString)")
        }
        switch form.formKind {
        case .legacy:
            if !form.legacyFields.isEmpty { lines.append("\(Color.bold)Fields\(Color.reset) \(Color.yellow)(all required)\(Color.reset)\(Color.bold):\(Color.reset)") }
            for field in form.legacyFields {
                let value = registrationFieldValueText(field)
                let shownValue = value.isEmpty ? "\(Color.dim)(empty)\(Color.reset)" : value
                lines.append("  \(Color.cyan)\(field.label)\(Color.reset): \(shownValue)")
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
        let count = captcha.answersRequired.map { " \(Color.yellow)(answer \($0))\(Color.reset)" } ?? ""
        var lines = ["\(Color.bold)CAPTCHA\(Color.reset)\(count)\(Color.bold):\(Color.reset)"]
        for challenge in captcha.challenges {
            let notes = captchaChallengeNotes(challenge)
            let shownNotes = notes.isEmpty ? "" : ": \(Color.dim)\(notes.joined(separator: "; "))\(Color.reset)"
            lines.append("  \(Color.cyan)\(captchaChallengeLabel(challenge, in: form))\(Color.reset)\(shownNotes)")
        }
        if let fallbackText = captcha.fallbackText { lines.append("  \(Color.dim)\(fallbackText)\(Color.reset)") }
        if let fallback = captcha.fallbackLink?.absoluteString ?? captcha.fallbackURLText {
            lines.append("  \(Color.bold)\(captcha.fallbackLabel):\(Color.reset) \(fallback)")
        }
        if captcha.isUnanswerable { lines.append("  \(Color.red)\(captchaUnanswerableNote)\(Color.reset)") }
        return lines
    }

    func formatSearchedChannel(_ channel: SearchedChannel) -> String {
        let name = channel.name?.collapsedToOneLine
        var line = "\(Color.bold)\(name ?? channel.jidString)\(Color.reset)"
        if name != nil {
            line += " (\(channel.jidString))"
        }
        if let userCount = channel.userCount {
            line += " \(Color.dim)\(userCount) users\(Color.reset)"
        }
        if let isOpen = channel.isOpen {
            let badge = isOpen ? "\(Color.green)[open]\(Color.reset)" : "\(Color.red)[closed]\(Color.reset)"
            line += " \(badge)"
        }
        return line
    }

    func formatOMEMOFingerprint(_ fingerprint: String) -> String {
        "\(Color.bold)\(OMEMODeviceInfo.formatFingerprint(fingerprint))\(Color.reset)"
    }

    func formatOMEMODevice(_ device: OMEMODeviceInfo) -> String {
        let color = device.trustLevel.isTrustedForEncryption ? Color.green : Color.yellow
        return "  \(Color.bold)\(device.deviceID)\(Color.reset)  \(omemoFingerprintText(device))  \(color)[\(device.trustLevel.rawValue)]\(Color.reset)\(omemoVersionsSuffix(device.versions))"
    }

    func formatOMEMOTrustChange(jid: String, deviceID: UInt32, trustLevel: OMEMOTrustLevel, fingerprint: String?) -> String {
        let color = trustLevel.isTrustedForEncryption ? Color.green : Color.yellow
        return "\(color)\(omemoTrustChangeText(jid: jid, deviceID: deviceID, trustLevel: trustLevel, fingerprint: fingerprint))\(Color.reset)"
    }

    func formatOMEMOSessionReset(_ report: OMEMOSessionResetReport) -> String {
        let devices = report.devices.map { device in
            "  \(device.needsAttention ? Color.yellow : Color.green)\(device.summary)\(Color.reset)"
        }
        return ([omemoSessionResetHeading(report)] + devices).joined(separator: "\n")
    }

    func formatProfile(_ profile: ProfileInfo) -> String {
        var lines: [String] = []
        appendProfileNameFields(profile, to: &lines)
        appendProfileDetailFields(profile, to: &lines)
        if lines.isEmpty {
            return "\(Color.dim)(no profile data)\(Color.reset)"
        }
        return lines.joined(separator: "\n")
    }

    private func appendProfileNameFields(_ profile: ProfileInfo, to lines: inout [String]) {
        if let fullName = profile.fullName {
            lines.append("\(Color.bold)Full Name:\(Color.reset) \(fullName)")
        }
        if let nickname = profile.nickname {
            lines.append("\(Color.bold)Nickname:\(Color.reset) \(nickname)")
        }
        if let givenName = profile.givenName {
            lines.append("\(Color.bold)Given Name:\(Color.reset) \(givenName)")
        }
        if let familyName = profile.familyName {
            lines.append("\(Color.bold)Family Name:\(Color.reset) \(familyName)")
        }
        if let organization = profile.organization {
            lines.append("\(Color.bold)Organization:\(Color.reset) \(organization)")
        }
        if let title = profile.title {
            lines.append("\(Color.bold)Title:\(Color.reset) \(title)")
        }
        if let role = profile.role {
            lines.append("\(Color.bold)Role:\(Color.reset) \(role)")
        }
    }

    private func appendProfileDetailFields(_ profile: ProfileInfo, to lines: inout [String]) {
        for email in profile.emails where !email.address.isEmpty {
            lines.append("\(Color.bold)Email:\(Color.reset) \(email.address)")
        }
        for tel in profile.telephones where !tel.number.isEmpty {
            lines.append("\(Color.bold)Phone:\(Color.reset) \(tel.number)")
        }
        if let url = profile.url {
            lines.append("\(Color.bold)URL:\(Color.reset) \(Color.cyan)\(url)\(Color.reset)")
        }
        if let birthday = profile.birthday {
            lines.append("\(Color.bold)Birthday:\(Color.reset) \(birthday)")
        }
        if let note = profile.note {
            lines.append("\(Color.bold)Note:\(Color.reset) \(note)")
        }
    }
}
