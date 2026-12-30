import DuckoCore
import DuckoXMPP
import Foundation

struct JSONFormatter: CLIFormatter {
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    // MARK: - CLIFormatter

    func formatMessage(_ message: ChatMessage, accountJID: BareJID? = nil, liveSendState: ChatService.LiveSendState? = nil) -> String {
        let fields = messageFields(message, accountJID: accountJID, liveSendState: liveSendState)
        return message.call.map { encode(CallMessageOutput(fields: fields, call: $0)) }
            ?? encode(MessageJSON(fields: fields, reactions: message.reactions))
    }

    private func messageFields(_ message: ChatMessage, accountJID: BareJID?, liveSendState: ChatService.LiveSendState?) -> [String: String] {
        var dict: [String: String] = [
            "type": "message",
            "direction": message.isOutgoing ? "outgoing" : "incoming",
            "from": message.fromJID,
            "body": message.body,
            "timestamp": formatTimestamp(message.timestamp)
        ]
        if message.body.hasPrefix("/me ") {
            dict["action"] = "true"
            if message.isOutgoing, let accountJID {
                dict["actor"] = accountJID.description
            }
        }
        switch message.sendState(live: liveSendState) {
        case .read, .delivered, .sent: dict["sent"] = "true"
        case .unconfirmed: dict["unconfirmed"] = "true"
        case .sending, nil: break
        }
        if message.isDelivered {
            dict["delivered"] = "true"
        }
        if message.isDisplayed {
            dict["read"] = "true"
        }
        if message.isEncrypted {
            dict["encrypted"] = "true"
        }
        if message.isFromUntrustedDevice {
            dict["untrusted_device"] = "true"
        }
        if message.isUndecryptable {
            dict["undecryptable"] = "true"
            dict["notice"] = message.undecryptableNotice
        }
        if message.isEdited {
            dict["edited"] = "true"
        }
        if message.isRetracted {
            dict["retracted"] = "true"
        }
        if let errorText = message.errorText {
            dict["error"] = errorText
        }
        return dict.merging(attachmentFields(message)) { field, _ in field }
    }

    /// The attachments a message's body does not name. An encrypted file's link carries its key, so the file is named
    /// in its place and marked as one.
    private func attachmentFields(_ message: ChatMessage) -> [String: String] {
        var dict: [String: String] = [:]
        let extraAttachments = message.attachments.filter { $0.url != message.body }
        if !extraAttachments.isEmpty {
            dict["attachments"] = extraAttachments.map { EncryptedFileLink.isMentioned(in: $0.url) ? $0.displayFileName : $0.url }.joined(separator: ",")
        }
        if message.attachments.contains(where: { EncryptedFileLink.isMentioned(in: $0.url) }) {
            dict["encrypted_file"] = "true"
        }
        return dict
    }

    func formatNote(_ note: TimelineNote, contactName: String) -> String {
        var dict = [
            "type": "note",
            "kind": note.kind.rawValue.replacing("-", with: "_"),
            "text": note.text(contactName: contactName),
            "timestamp": formatTimestamp(note.timestamp)
        ]
        dict["subject"] = note.subject
        dict["file_name"] = note.fileName
        dict["detail"] = note.detail
        return encode(dict)
    }

    func formatSearchDay(jid: JID, day: Date, matchCount: Int) -> String {
        encode([
            "type": "search_day",
            "jid": jid.description,
            "day": iso8601Day(day),
            "count": "\(matchCount)"
        ])
    }

    func formatEmptyResult(_ result: CLIEmptyResult) -> String {
        switch result {
        case .accounts:
            encode(["type": "accounts_empty"])
        case let .roster(accountID):
            encode(["type": "roster_empty", "account": accountID.uuidString])
        case let .bookmarks(accountID):
            encode(["type": "bookmarks_empty", "account": accountID.uuidString])
        case let .blockList(accountID):
            encode(["type": "block_list_empty", "account": accountID.uuidString])
        case .rooms:
            encode(["type": "rooms_empty"])
        case let .roomParticipants(room):
            encode(["type": "room_participants_empty", "room": room])
        case .channels:
            encode(["type": "searched_channels_empty"])
        case .messages:
            encode(["type": "messages_empty"])
        case let .omemoIdentity(accountID):
            encode(["type": "omemo_identity_empty", "account": accountID.uuidString])
        case let .omemoDevices(jid, accountID, isListed):
            encode(["type": "omemo_devices_empty", "account": accountID.uuidString, "jid": jid, "listed": isListed ? "true" : "false"])
        case .onlineContacts:
            encode(["type": "online_contacts_empty"])
        case .transfers:
            encode(["type": "transfers_empty"])
        case let .calls(accountID):
            encode(["type": "calls_empty", "account": accountID.uuidString])
        case let .affiliations(affiliation, room):
            encode(["type": "affiliations_empty", "affiliation": affiliation.rawValue, "room": room])
        case let .allAffiliations(room):
            encode(["type": "affiliations_empty", "room": room])
        case let .roomConfig(room):
            encode(["type": "room_config_empty", "room": room])
        case .connectionInfo:
            encode(["type": "tls_info_empty"])
        case .ownAvatar:
            encode(["type": "own_avatar_empty"])
        case let .avatar(jid):
            encode(["type": "avatar_empty", "jid": jid])
        case let .recentMessage(purpose):
            encode(["type": "recent_message_empty", "purpose": purpose.rawValue])
        case .moderatableMessage:
            encode(["type": "moderatable_message_empty"])
        case let .pins(accountID):
            encode(["type": "pins_empty", "account": accountID.uuidString])
        }
    }

    func formatRosterCommand(_ outcome: RosterCommandOutcome) -> String {
        encode([
            "type": "roster_command", "operation": outcome.operation.rawValue,
            "account": outcome.accountID.uuidString, "jid": outcome.jid,
            "remote_status": "confirmed", "local_status": outcome.localStatus.rawValue,
            "subscription_status": jsonValue(outcome.subscriptionStatus),
            "result": outcome.isComplete ? "complete" : "partial", "message": outcome.message
        ])
    }

    private func jsonValue(_ status: RosterCommandOutcome.SubscriptionStatus) -> String {
        switch status {
        case .notRequested: "not_requested"
        case .sent: "sent"
        case .incomplete: "incomplete"
        }
    }

    private func jsonValue(_ status: RosterCommandError.RemoteStatus) -> String {
        switch status {
        case .notSent: "not_sent"
        case .rejected: "rejected"
        case .unconfirmed: "unconfirmed"
        }
    }

    func formatAccount(_ account: Account) -> String {
        encode([
            "type": "account",
            "id": account.id.uuidString,
            "jid": account.jid.description,
            "is_enabled": account.isEnabled ? "true" : "false",
            "sign_in_method": account.signInMethod.rawValue,
            "allows_plain": account.allowsPLAIN ? "true" : "false",
            "require_tls": account.requireTLS ? "true" : "false"
        ])
    }

    func formatContactWithPresence(_ contact: Contact, presence: PresenceService.PresenceStatus?, idleSince: Date?, conversation: Conversation?) -> String {
        var dict: [String: String] = [
            "type": "contact",
            "jid": contact.jid.description,
            "subscription": contact.subscription.rawValue,
            "presence": (presence ?? .offline).rawValue,
            "pinned": conversation?.isPinned == true ? "true" : "false",
            "muted": conversation?.isMuted == true ? "true" : "false",
            "blocked": contact.isBlocked ? "true" : "false"
        ]
        if let name = contact.name {
            dict["name"] = name
        }
        if let localAlias = contact.localAlias {
            dict["local_alias"] = localAlias
        }
        if !contact.groups.isEmpty {
            dict["groups"] = contact.groups.joined(separator: ",")
        }
        if let idleSince {
            dict["idle_since"] = formatTimestamp(idleSince)
        }
        return encode(dict)
    }

    func formatGroupHeader(_ group: ContactGroup) -> String {
        encode([
            "type": "group_header",
            "name": group.name,
            "count": "\(group.contacts.count)"
        ])
    }

    func formatPresence(jid: BareJID, status: String, message: String?) -> String {
        var dict: [String: String] = [
            "type": "presence",
            "jid": jid.description,
            "status": status
        ]
        if let message {
            dict["message"] = message
        }
        return encode(dict)
    }

    func formatError(_ error: any Error) -> String {
        if let error = error as? RosterCommandError {
            return encode([
                "type": "error", "operation": error.operation.rawValue,
                "account": error.accountID.uuidString, "jid": error.jid,
                "remote_status": jsonValue(error.status), "local_status": "not_started",
                "subscription_status": "not_requested", "message": error.localizedDescription
            ])
        }
        return encode([
            "type": "error",
            "message": error.localizedDescription
        ])
    }

    func formatEvent(_ event: XMPPEvent, isFromUntrustedDevice: Bool, accountID: UUID) -> String? {
        let account = accountID.uuidString
        return switch event {
        case let .connected(jid): encode(["type": "connected", "jid": jid.description, "account": account])
        case let .streamResumed(jid): encode(["type": "stream_resumed", "jid": jid.description, "account": account])
        case let .disconnected(reason): formatDisconnect(reason, account: account)
        case let .authenticationFailed(failure): formatAuthenticationFailure(failure, account: account)
        case .plainSignInRefused: encode(["type": "sign_in_refused", "reason": "plain_not_allowed", "message": plainSignInRefusedLine, "account": account])
        case let .messageReceived(message): formatIncomingMessage(message, account: account)
        case let .messageCarbonReceived(forwarded): formatCarbonEvent(forwarded, isOutgoing: false, account: account)
        case let .messageCarbonSent(forwarded): formatCarbonEvent(forwarded, isOutgoing: true, account: account)
        case let .presenceSubscriptionRequest(from: jid): encode(["type": "subscription_request", "from": jid.description])
        case let .presenceSubscriptionApproved(from: jid): encode(["type": "subscription_approved", "from": jid.description])
        case let .presenceSubscriptionRevoked(from: jid): encode(["type": "subscription_revoked", "from": jid.description])
        case let .messageAcknowledged(messageID): encode(["type": "server_ack", "message_id": messageID, "account": account])
        case let .deliveryReceiptReceived(messageID, from): encode(["type": "delivery_receipt", "message_id": messageID, "from": from.bareJID.description, "account": account])
        case let .chatMarkerReceived(messageID, .displayed, from): encode(["type": "read_marker", "message_id": messageID, "from": from.bareJID.description, "account": account])
        case let .messageCorrected(originalID, newBody, _, from, messageType, _, roomAuthor): formatAmendedMessage(["type": "message_corrected", "original_id": originalID, "new_body": newBody, "account": account], from: from, messageType: messageType, roomAuthor: roomAuthor, isFromUntrustedDevice: isFromUntrustedDevice)
        case let .messageError(_, from, error): formatMessageError(from: from, error: error, account: account)
        case let .messageRetracted(originalID, from, messageType, _, roomAuthor): formatAmendedMessage(["type": "message_retracted", "original_id": originalID, "account": account], from: from, messageType: messageType, roomAuthor: roomAuthor, isFromUntrustedDevice: isFromUntrustedDevice)
        case let .messageReacted(targetID, emojis, message, roomAuthor): message.from.map { formatAmendedMessage(["type": "message_reacted", "original_id": targetID, "emojis": ReactionEmoji.receivedSet(emojis).joined(separator: " "), "account": account], from: $0, messageType: message.messageType ?? .normal, roomAuthor: roomAuthor, isFromUntrustedDevice: isFromUntrustedDevice) }
        case let .messageModerated(originalID, moderator, room, reason, _): formatModeratedMessage(originalID: originalID, moderator: moderator, room: room, reason: reason, account: account)
        case let .roomJoined(room, occupancy, isNewlyCreated): formatRoomJoinedEvent(room: room, occupancy: occupancy, isNewlyCreated: isNewlyCreated, account: account)
        case let .roomOccupantJoined(room, occupant): encode(["type": "room_occupant_joined", "room": room.description, "nickname": occupant.nickname, "account": account])
        case let .roomOccupantLeft(room, occupant, reason, isSelf): formatOccupantLeftEvent(room: room, occupant: occupant, reason: reason, isSelf: isSelf, account: account)
        case let .roomOccupantNickChanged(room, old, occupant, isSelf): formatNickChangedEvent(room: room, oldNickname: old, occupant: occupant, isSelf: isSelf, account: account)
        case let .roomSubjectChanged(room, subject, setter): formatRoomSubjectEvent(room: room, subject: subject, setter: setter, account: account)
        case let .roomInviteReceived(invite): formatRoomInvite(invite: invite, account: account)
        case let .roomInviteBounced(room, invitee, error): formatRoomInviteBouncedEvent(room: room, invitee: invitee, error: error, account: account)
        case let .roomMessageReceived(message, _): formatIncomingRoomMessage(message, account: account)
        case let .mucPrivateMessageReceived(message, _): formatIncomingPrivateMessage(message, account: account)
        case let .roomDestroyed(room, reason, alternate): formatRoomDestroyedEvent(room: room, reason: reason, alternate: alternate, account: account)
        case let .roomJoinRefused(room, _, error): formatRoomJoinRefusedEvent(room: room, error: error, account: account)
        case let .jingleFileTransferReceived(offer): formatFileOfferEvent(offer, account: account)
        case let .jingleFileTransferProgress(sid, offerID, bytesTransferred, totalBytes, bytesPerSecond): formatTransferProgress(["sid": sid, "offer_id": offerID, "account": account], bytesTransferred: bytesTransferred, totalBytes: totalBytes, bytesPerSecond: bytesPerSecond)
        case let .jingleFileTransferCompleted(sid, offerID, transport): encode(["type": "jingle_transfer_completed", "sid": sid, "offer_id": offerID, "transport": transport.rawValue, "account": account])
        case let .jingleFileTransferFailed(sid, offerID, reason): encode(["type": "jingle_transfer_failed", "sid": sid, "offer_id": offerID, "reason": reason.rawValue, "account": account])
        case let .oobIQOfferReceived(offer): formatOOBIQOfferEvent(offer, account: account)
        case .presenceReceived, .iqReceived,
             .rosterUpdated, .presenceUpdated, .roomOccupantUpdated, .mucSelfPingFailed, .archivedMessagesLoaded,
             .chatStateChanged, .chatMarkerReceived,
             .pepItemsPublished, .pepItemsRetracted,
             .vcardAvatarHashReceived,
             .jingleChecksumReceived, .callSessionChanged,
             .blockListLoaded, .contactBlocked, .contactUnblocked, .omemoEncryptedMessageReceived, .omemoSessionAdvanced:
            nil
        case let .omemoDeviceListReceived(jid, devices, version): formatOMEMODeviceList(jid: jid, devices: devices, version: version, account: account)
        case let .omemoSessionEstablished(jid, deviceID, version, identityKey, _): formatOMEMOSession(jid: jid, deviceID: deviceID, version: version, identityKey: identityKey, account: account)
        case let .omemoRecipientsPartial(conversation, dropped): formatOMEMORecipientsPartial(conversation: conversation, dropped: dropped, account: account)
        case let .omemoSetupChanged(status): formatOMEMOSetup(status, account: account)
        }
    }

    private func formatAuthenticationFailure(_ failure: AuthenticationFailure, account: String) -> String {
        let kind = switch failure.kind {
        case .credentialsRejected: "credentials_rejected"
        case .temporary: "temporary"
        case .browserSignInOnly: "browser_sign_in_only"
        case .accountMismatch: "account_mismatch"
        case .other: "other"
        }
        var dict = ["type": "authentication_failed", "kind": kind, "message": failure.message, "account": account]
        if let condition = failure.serverCondition { dict["condition"] = condition }
        return encode(dict)
    }

    private func formatMessageError(from: JID, error: XMPPStanzaError, account: String) -> String {
        var dict: [String: String] = [
            "type": "message_error",
            "from": from.bareJID.description,
            "condition": error.condition.rawValue,
            "account": account
        ]
        if let text = error.text { dict["text"] = text }
        return encode(dict)
    }

    private func formatModeratedMessage(originalID: String, moderator: String, room: BareJID, reason: String?, account: String) -> String {
        var dict: [String: String] = ["type": "message_moderated", "original_id": originalID, "moderator": moderator, "room": room.description, "account": account]
        if let reason { dict["reason"] = reason }
        return encode(dict)
    }

    /// A progress event's record, adding to `identity` (the session's `sid`, `offer_id` and `account`) how far it got.
    private func formatTransferProgress(_ identity: [String: String], bytesTransferred: Int64, totalBytes: Int64, bytesPerSecond: Double?) -> String {
        let (progress, _) = jingleProgressState(bytesTransferred: bytesTransferred, totalBytes: totalBytes)
        var dict = identity
        dict["type"] = "jingle_transfer_progress"
        dict["progress"] = "\(Int(progress * 100))"
        dict["bytes_transferred"] = "\(bytesTransferred)"
        dict["total_bytes"] = "\(totalBytes)"
        dict.merge(rateFields(TransferRate(bytesPerSecond: bytesPerSecond, bytesTransferred: bytesTransferred, totalBytes: totalBytes))) { $1 }
        return encode(dict)
    }

    /// A direct transfer's rate and time left as whole numbers, each only once it is known.
    func rateFields(_ rate: TransferRate?) -> [String: String] {
        var fields: [String: String] = [:]
        fields["bytes_per_second"] = rate.map { "\(Int($0.bytesPerSecond.rounded()))" }
        fields["seconds_remaining"] = rate?.secondsRemaining.map { "\(Int($0.rounded()))" }
        return fields
    }

    private func formatOMEMODeviceList(jid: BareJID, devices: [UInt32], version: OMEMOWireFormat, account: String) -> String {
        encode([
            "type": "omemo_device_list",
            "jid": jid.description,
            "devices": devices.map(String.init).joined(separator: ","),
            "version": version.rawValue,
            "account": account
        ])
    }

    private func formatOMEMOSession(jid: BareJID, deviceID: UInt32, version: OMEMOWireFormat, identityKey: [UInt8], account: String) -> String {
        encode([
            "type": "omemo_session_established",
            "jid": jid.description,
            "device_id": "\(deviceID)",
            "version": version.rawValue,
            "fingerprint": omemoFingerprint(of: identityKey, format: version),
            "account": account
        ])
    }

    private func formatOMEMOSetup(_ status: OMEMOSetupStatus, account: String) -> String {
        var dict = ["type": "omemo_setup", "account": account]
        switch status {
        case .complete: dict["status"] = "complete"
        case .incomplete: dict["status"] = "incomplete"
        case let .refused(condition):
            dict["status"] = "refused"
            dict["condition"] = condition.rawValue
        }
        return encode(dict)
    }

    /// Structured per-device drops so JSON consumers can parse without
    /// splitting on a custom `<jid>/<deviceID>` mini-format. The envelope
    /// shape diverges from this file's flat-dict pattern intentionally —
    /// dropped recipients are the only event payload with a real list.
    private func formatOMEMORecipientsPartial(
        conversation: BareJID, dropped: [DroppedOMEMORecipient], account: String
    ) -> String {
        let envelope = OMEMORecipientsPartialJSON(
            type: "omemo_recipients_partial",
            conversation: conversation.description,
            dropped: dropped.map {
                OMEMORecipientsPartialJSON.DroppedDevice(jid: $0.jid.description, deviceID: "\($0.deviceID)")
            },
            droppedCount: dropped.count,
            account: account
        )
        return encode(envelope)
    }

    private func formatCarbonEvent(_ forwarded: ForwardedMessage, isOutgoing: Bool, account: String) -> String? {
        if let notice = CallNotice(carbon: forwarded, isOutgoing: isOutgoing) { return formatCallNotice(notice, account: account) }
        let jid = isOutgoing ? forwarded.message.to?.bareJID : forwarded.message.from?.bareJID
        let oob = forwarded.message.oobData
        let body = forwarded.message.body ?? oob.first?.url
        guard let jid, let body, printsFromEvent(carbon: forwarded.message) else { return nil }
        let jidKey = isOutgoing ? "to" : "from"
        let direction = isOutgoing ? "outgoing" : "incoming"
        var dict: [String: String] = [
            "type": "message", "direction": direction, "carbon": "true",
            jidKey: jid.description, "body": body,
            "account": account, "timestamp": formatTimestamp(forwarded.sentTime)
        ]
        if body.hasPrefix("/me ") {
            dict["action"] = "true"
        }
        let extraOOB = oob.filter { $0.url != body }
        if !extraOOB.isEmpty {
            dict["attachments"] = extraOOB.map(\.url).joined(separator: ",")
        }
        return encode(dict)
    }

    private func formatDisconnect(_ reason: DisconnectReason, account: String) -> String {
        var dict: [String: String] = ["type": "disconnected", "account": account]
        switch reason {
        case .requested:
            dict["reason"] = "requested"
        case let .streamError(condition, text):
            dict["reason"] = "stream_error"
            if let condition { dict["condition"] = condition.rawValue }
            if let text { dict["text"] = text }
        case let .connectionLost(message):
            dict["reason"] = "connection_lost"
            dict["message"] = message
        case let .redirect(host, port):
            dict["reason"] = "redirect"
            dict["host"] = host
            if let port { dict["port"] = "\(port)" }
        case let .setupFailed(error):
            dict["reason"] = "setup_failed"
            dict["message"] = error.localizedDescription
        }
        return encode(dict)
    }

    private func formatIncomingMessage(_ message: XMPPMessage, account: String) -> String? {
        if let notice = CallNotice(message) { return formatCallNotice(notice, account: account) }
        guard let from = message.from?.bareJID else { return nil }
        let oob = message.oobData
        let body = message.body ?? oob.first?.url
        guard let body else { return nil }
        var dict = incomingMessageFields(from: from, body: body, sentTime: sentTime(of: message), account: account)
        let extraOOB = oob.filter { $0.url != body }
        if !extraOOB.isEmpty {
            dict["attachments"] = extraOOB.map(\.url).joined(separator: ",")
        }
        return encode(dict)
    }

    /// A room's message is a `room_message` record, and one in a room's private chat a `muc_private_message` record, as
    /// a plaintext one is, with the room and the nickname.
    func formatEncryptedMessage(_ message: ChatMessage, in conversation: Conversation, accountID: UUID) -> String {
        var dict = messageFields(message, accountJID: nil, liveSendState: nil)
        dict["account"] = accountID.uuidString
        if conversation.type == .groupchat || conversation.occupantNickname != nil {
            dict["type"] = conversation.type == .groupchat ? "room_message" : "muc_private_message"
            dict["room"] = conversation.jid.description
            dict["nickname"] = conversation.occupantNickname ?? message.fromJID
            dict["from"] = nil
        }
        return encode(dict)
    }

    /// The chat is named by its address in `to`, or by `room`, with the occupant's `nickname` in a room's private chat.
    func formatUnconfirmedSend(_ message: ChatMessage, in conversation: Conversation, accountID: UUID) -> String {
        let isRoom = conversation.type == .groupchat || conversation.occupantNickname != nil
        var dict = [
            "type": "send_unconfirmed", isRoom ? "room" : "to": conversation.jid.description,
            "body": message.body, "notice": ChatMessage.unconfirmedNotice, "account": accountID.uuidString
        ]
        dict["message_id"] = message.stanzaID
        dict["nickname"] = conversation.occupantNickname
        return encode(dict.merging(attachmentFields(message)) { field, _ in field })
    }

    private func incomingMessageFields(from: BareJID, body: String, sentTime: Date, account: String) -> [String: String] {
        var dict = [
            "type": "message", "direction": "incoming", "from": from.description,
            "body": body, "account": account, "timestamp": formatTimestamp(sentTime)
        ]
        if body.hasPrefix("/me ") {
            dict["action"] = "true"
        }
        return dict
    }

    private func formatOOBIQOfferEvent(_ offer: OOBIQOffer, account: String) -> String {
        var dict: [String: String] = [
            "type": "oob_iq_offer",
            "id": offer.id,
            "offer_id": offer.offerID,
            "url": offer.url,
            "from": offer.from.bareJID.description,
            "account": account
        ]
        if let desc = offer.desc { dict["desc"] = desc }
        return encode(dict)
    }

    func formatTransferProgress(fileName: String, fileSize: Int64, progress: Double) -> String {
        encode([
            "type": "transfer_progress",
            "file_name": fileName,
            "file_size": formatByteCount(fileSize),
            "progress": "\(Int(progress * 100))"
        ])
    }

    func formatFileMessage(fileName: String, url: String, fileSize: Int64?) -> String {
        var dict: [String: String] = [
            "type": "file",
            "file_name": fileName
        ]
        // An encrypted file's link carries its key, so it is marked as one instead of printed.
        if EncryptedFileLink.isMentioned(in: url) {
            dict["encrypted_file"] = "true"
        } else {
            dict["url"] = url
        }
        if let fileSize {
            dict["file_size"] = formatByteCount(fileSize)
            dict["file_size_bytes"] = "\(fileSize)"
        }
        return encode(dict)
    }

    private func formatFileOfferEvent(_ offer: JingleFileOffer, account: String) -> String {
        encode([
            "type": "file_offer",
            "file_name": offer.fileName,
            "file_size": formatByteCount(offer.fileSize),
            "file_size_bytes": "\(offer.fileSize)",
            "from": offer.from.bareJID.description,
            "sid": offer.sid,
            "offer_id": offer.offerID,
            "account": account
        ])
    }

    func formatTypingIndicator(from jid: JID, state: ChatState) -> String? {
        var dict: [String: String] = [
            "type": "typing",
            "jid": jid.bareJID.description,
            "state": state.rawValue
        ]
        if let nickname = occupantNickname(jid) { dict["nickname"] = nickname }
        return encode(dict)
    }

    // MARK: - Room Formatting

    func formatRoom(_ room: DiscoveredRoom) -> String {
        var dict: [String: String] = [
            "type": "room",
            "jid": room.jidString
        ]
        if let name = room.name {
            dict["name"] = name
        }
        return encode(dict)
    }

    func formatBookmark(_ bookmark: RoomBookmark) -> String {
        var dict: [String: String] = [
            "type": "bookmark",
            "jid": bookmark.jidString,
            "autojoin": bookmark.autojoin ? "true" : "false"
        ]
        if let name = bookmark.name { dict["name"] = name }
        if let nick = bookmark.nickname { dict["nickname"] = nick }
        return encode(dict)
    }

    func formatListedRoom(_ conversation: Conversation) -> String {
        var dict: [String: String] = [
            "type": "listed_room",
            "jid": conversation.jid.description,
            "pinned": conversation.isPinned ? "true" : "false",
            "muted": conversation.isMuted ? "true" : "false"
        ]
        if let name = conversation.displayName { dict["name"] = name }
        return encode(dict)
    }

    func formatBlockListEntry(_ entry: BlockListEntry) -> String {
        encode(["type": "block_list_entry", "jid": entry.jidString])
    }

    func formatRoomParticipant(_ participant: RoomParticipant) -> String {
        var dict: [String: String] = [
            "type": "room_participant",
            "nickname": participant.nickname,
            "role": participant.role.rawValue,
            "affiliation": participant.affiliation.rawValue
        ]
        if let jid = participant.jidString {
            dict["jid"] = jid
        }
        return encode(dict)
    }

    func formatRoomParticipantGroupHeader(_ group: RoomParticipantGroup) -> String {
        encode([
            "type": "room_participant_group",
            "affiliation": group.affiliation.rawValue,
            "count": "\(group.participants.count)"
        ])
    }

    private func formatRoomJoinedEvent(room: BareJID, occupancy: RoomOccupancy, isNewlyCreated: Bool, account: String) -> String {
        var dict: [String: String] = [
            "type": "room_joined", "room": room.description,
            "nickname": occupancy.nickname,
            "participants": "\(occupancy.occupants.count)",
            "account": account
        ]
        if isNewlyCreated {
            dict["newly_created"] = "true"
        }
        if occupancy.flags.contains(.nonAnonymous) {
            dict["non_anonymous"] = "true"
        }
        if occupancy.flags.contains(.logged) {
            dict["logged"] = "true"
        }
        if let subject = occupancy.subject {
            dict["subject"] = subject
        }
        return encode(dict)
    }

    private func formatNickChangedEvent(room: BareJID, oldNickname: String, occupant: RoomOccupant, isSelf: Bool, account: String) -> String {
        var dict = [
            "type": "room_nick_changed", "room": room.description, "old_nickname": oldNickname,
            "new_nickname": occupant.nickname, "account": account
        ]
        if isSelf {
            dict["self"] = "true"
        }
        return encode(dict)
    }

    private func formatOccupantLeftEvent(room: BareJID, occupant: RoomOccupant, reason: OccupantLeaveReason?, isSelf: Bool, account: String) -> String {
        var dict: [String: String] = [
            "type": "room_occupant_left",
            "room": room.description,
            "nickname": occupant.nickname,
            "account": account
        ]
        if isSelf {
            dict["self"] = "true"
        }
        switch reason {
        case let .kicked(actor, r):
            dict["leave_reason"] = "kicked"
            dict["moderator"] = actor
            if let r { dict["reason_text"] = r }
        case let .banned(actor, r):
            dict["leave_reason"] = "banned"
            dict["moderator"] = actor
            if let r { dict["reason_text"] = r }
        case let .affiliationChanged(actor, r):
            dict["leave_reason"] = "affiliation_changed"
            dict["moderator"] = actor
            if let r { dict["reason_text"] = r }
        case .serviceShutdown:
            dict["leave_reason"] = "service_shutdown"
        case nil:
            break
        }
        return encode(dict)
    }

    private func formatIncomingRoomMessage(_ message: XMPPMessage, account: String) -> String? {
        guard let from = message.from else { return nil }
        let oob = message.oobData
        let body = message.body ?? oob.first?.url
        guard let body else { return nil }
        let nickname = nicknameFromJID(from)
        var dict: [String: String] = [
            "type": "room_message", "direction": "incoming",
            "room": from.bareJID.description, "nickname": nickname,
            "body": body, "account": account,
            "timestamp": formatTimestamp(sentTime(of: message))
        ]
        if body.hasPrefix("/me ") {
            dict["action"] = "true"
        }
        let extraOOB = oob.filter { $0.url != body }
        if !extraOOB.isEmpty {
            dict["attachments"] = extraOOB.map(\.url).joined(separator: ",")
        }
        return encode(dict)
    }

    private func formatIncomingPrivateMessage(_ message: XMPPMessage, account: String) -> String? {
        guard let from = message.from else { return nil }
        let oob = message.oobData
        let body = message.body ?? oob.first?.url
        guard let body else { return nil }
        let nickname = nicknameFromJID(from)
        var dict: [String: String] = [
            "type": "muc_private_message", "direction": "incoming",
            "room": from.bareJID.description, "nickname": nickname,
            "body": body, "account": account,
            "timestamp": formatTimestamp(sentTime(of: message))
        ]
        if body.hasPrefix("/me ") {
            dict["action"] = "true"
        }
        let extraOOB = oob.filter { $0.url != body }
        if !extraOOB.isEmpty {
            dict["attachments"] = extraOOB.map(\.url).joined(separator: ",")
        }
        return encode(dict)
    }

    func formatTLSInfo(_ info: TLSInfo) -> String {
        encode(TLSInfoOutput(info: info, expires: info.certificateExpiry.map(formatTimestamp)))
    }

    func formatServerInfo(_ info: ServerInfo) -> String {
        var dict = ["type": "server_info"]
        for address in info.contactAddresses {
            let key = address.type.rawValue.replacing("-", with: "_")
            if let existing = dict[key] {
                dict[key] = existing + "," + address.address
            } else {
                dict[key] = address.address
            }
        }
        return encode(dict)
    }

    func formatDataForm(_ form: DataFormInfo) -> String {
        encode(DataFormOutput(type: "data_form", form: form))
    }

    func formatRegistrationForm(_ form: RegistrationFormInfo) -> String {
        encode(RegistrationFormOutput(form: form))
    }

    func formatSearchedChannel(_ channel: SearchedChannel) -> String {
        var dict: [String: String] = [
            "type": "searched_channel",
            "jid": channel.jidString
        ]
        if let name = channel.name { dict["name"] = name }
        if let userCount = channel.userCount { dict["users"] = "\(userCount)" }
        if let isOpen = channel.isOpen { dict["is_open"] = isOpen ? "true" : "false" }
        if let description = channel.description { dict["description"] = description }
        return encode(dict)
    }

    func formatOMEMOFingerprint(_ fingerprint: String) -> String {
        encode(["type": "omemo_fingerprint", "fingerprint": fingerprint, "display_fingerprint": OMEMODeviceInfo.formatFingerprint(fingerprint)])
    }

    func formatOMEMODevice(_ device: OMEMODeviceInfo) -> String {
        encode(OMEMODeviceOutput(device: device))
    }

    func formatOMEMOTrustChange(jid: String, deviceID: UInt32, trustLevel: OMEMOTrustLevel) -> String {
        encode([
            "type": "omemo_trust",
            "jid": jid,
            "device_id": "\(deviceID)",
            "trust": trustLevel.rawValue
        ])
    }

    func formatOMEMOSessionReset(_ report: OMEMOSessionResetReport) -> String {
        encode(OMEMOSessionResetOutput(report: report))
    }

    func formatProfile(_ profile: ProfileInfo) -> String {
        var json = ProfileJSON()
        json.fullName = profile.fullName
        json.nickname = profile.nickname
        json.givenName = profile.givenName
        json.familyName = profile.familyName
        json.organization = profile.organization
        json.title = profile.title
        json.role = profile.role
        let emailAddresses = profile.emails.map(\.address).filter { !$0.isEmpty }
        if !emailAddresses.isEmpty { json.emails = emailAddresses }
        let phoneNumbers = profile.telephones.map(\.number).filter { !$0.isEmpty }
        if !phoneNumbers.isEmpty { json.phones = phoneNumbers }
        json.url = profile.url
        json.birthday = profile.birthday
        json.note = profile.note
        return encode(json)
    }

    private struct ProfileJSON: Encodable {
        var type = "profile"
        var fullName: String?
        var nickname: String?
        var givenName: String?
        var familyName: String?
        var organization: String?
        var title: String?
        var role: String?
        var emails: [String]?
        var phones: [String]?
        var url: String?
        var birthday: String?
        var note: String?

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(type, forKey: .type)
            try container.encodeIfPresent(fullName, forKey: .fullName)
            try container.encodeIfPresent(nickname, forKey: .nickname)
            try container.encodeIfPresent(givenName, forKey: .givenName)
            try container.encodeIfPresent(familyName, forKey: .familyName)
            try container.encodeIfPresent(organization, forKey: .organization)
            try container.encodeIfPresent(title, forKey: .title)
            try container.encodeIfPresent(role, forKey: .role)
            try container.encodeIfPresent(emails, forKey: .emails)
            try container.encodeIfPresent(phones, forKey: .phones)
            try container.encodeIfPresent(url, forKey: .url)
            try container.encodeIfPresent(birthday, forKey: .birthday)
            try container.encodeIfPresent(note, forKey: .note)
        }

        private enum CodingKeys: String, CodingKey {
            case type, nickname, organization, title, role, emails, phones, url, birthday, note
            case fullName = "full_name"
            case givenName = "given_name"
            case familyName = "family_name"
        }
    }

    func encode(_ value: some Encodable) -> String {
        guard let data = try? encoder.encode(value),
              let string = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return string
    }

    /// ISO 8601 without fractional seconds for cleaner JSON output.
    func formatTimestamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle())
    }
}

/// Synthesized `Encodable` references each stored property in
/// `encode(to:)`, but Periphery's analyzer still flags them as
/// assign-only. Suppress per-property rather than write a manual
/// `encode(to:)` like `ProfileJSON`'s.
private struct OMEMORecipientsPartialJSON: Encodable {
    // periphery:ignore
    let type: String
    // periphery:ignore
    let conversation: String
    // periphery:ignore
    let dropped: [DroppedDevice]
    // periphery:ignore
    let droppedCount: Int
    // periphery:ignore
    let account: String

    private enum CodingKeys: String, CodingKey {
        case type, conversation, dropped, account
        case droppedCount = "dropped_count"
    }

    struct DroppedDevice: Encodable {
        // periphery:ignore
        let jid: String
        // periphery:ignore
        let deviceID: String

        private enum CodingKeys: String, CodingKey {
            case jid
            case deviceID = "device_id"
        }
    }
}

/// A message's fields with the reactions it has, one entry for each person. Like the message's own `from`, theirs is an
/// occupant's nickname in a room.
private struct MessageJSON: Encodable {
    let fields: [String: String]
    let reactions: [MessageReaction]

    private enum CodingKeys: String, CodingKey {
        case reactions
    }

    func encode(to encoder: any Encoder) throws {
        try fields.encode(to: encoder)
        // An entry without emoji is someone who removed theirs.
        let shown = reactions.filter { !$0.emojis.isEmpty }.map { ["from": $0.reactor.address, "emojis": $0.emojis.joined(separator: " ")] }
        guard !shown.isEmpty else { return }
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(shown, forKey: .reactions)
    }
}

private struct TLSInfoOutput: Encodable {
    let info: TLSInfo
    let expires: String?

    private enum CodingKeys: String, CodingKey {
        case type
        case tlsVersion = "tls_version"
        case cipherSuite = "cipher_suite"
        case subject, issuer, expires, sha256
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("tls_info", forKey: .type)
        try container.encode(info.protocolVersion, forKey: .tlsVersion)
        try container.encode(info.cipherSuite, forKey: .cipherSuite)
        try container.encodeIfPresent(info.certificateSubject, forKey: .subject)
        try container.encodeIfPresent(info.certificateIssuer, forKey: .issuer)
        try container.encodeIfPresent(expires, forKey: .expires)
        try container.encodeIfPresent(info.certificateSHA256, forKey: .sha256)
    }
}

/// A device with its versions as a list, OMEMO 2 first, which is empty when no device list is known.
private struct OMEMODeviceOutput: Encodable {
    let device: OMEMODeviceInfo

    private enum CodingKeys: String, CodingKey {
        case type, jid, trust, fingerprint, versions
        case deviceID = "device_id"
        case displayFingerprint = "display_fingerprint"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("omemo_device", forKey: .type)
        try container.encode(device.peerJID, forKey: .jid)
        try container.encode("\(device.deviceID)", forKey: .deviceID)
        try container.encode(device.trustLevel.rawValue, forKey: .trust)
        if !device.fingerprint.isEmpty {
            try container.encode(device.fingerprint, forKey: .fingerprint)
            try container.encode(OMEMODeviceInfo.formatFingerprint(device.fingerprint), forKey: .displayFingerprint)
        }
        try container.encode(orderedOMEMOVersions(device.versions).map(\.rawValue), forKey: .versions)
    }
}

/// Each device's outcome with the raw and display fingerprints of a changed or refused key, so JSON consumers compare keys
/// without parsing text.
private struct OMEMOSessionResetOutput: Encodable {
    let report: OMEMOSessionResetReport

    private enum CodingKeys: String, CodingKey {
        case type, jid, devices
    }

    private enum DeviceKeys: String, CodingKey {
        case outcome, error
        case deviceID = "device_id"
        case needsTrusting = "needs_trusting"
        case previousFingerprint = "previous_fingerprint"
        case previousDisplayFingerprint = "previous_display_fingerprint"
        case newFingerprint = "new_fingerprint"
        case newDisplayFingerprint = "new_display_fingerprint"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("omemo_session_reset", forKey: .type)
        try container.encode(report.peerJID, forKey: .jid)
        var devices = container.nestedUnkeyedContainer(forKey: .devices)
        for device in report.devices {
            var entry = devices.nestedContainer(keyedBy: DeviceKeys.self)
            try entry.encode("\(device.deviceID)", forKey: .deviceID)
            switch device.outcome {
            case let .rebuilt(needsTrusting):
                try entry.encode("rebuilt", forKey: .outcome)
                try entry.encode(needsTrusting ? "true" : "false", forKey: .needsTrusting)
            case let .rebuiltKeyRefused(needsTrusting, newFingerprint):
                try entry.encode("rebuilt_key_refused", forKey: .outcome)
                try entry.encode(needsTrusting ? "true" : "false", forKey: .needsTrusting)
                try entry.encode(newFingerprint, forKey: .newFingerprint)
                try entry.encode(OMEMODeviceInfo.formatFingerprint(newFingerprint), forKey: .newDisplayFingerprint)
            case .discarded:
                try entry.encode("discarded", forKey: .outcome)
            case let .keyChanged(previousFingerprint, newFingerprint):
                try entry.encode("key_changed", forKey: .outcome)
                if !previousFingerprint.isEmpty {
                    try entry.encode(previousFingerprint, forKey: .previousFingerprint)
                    try entry.encode(OMEMODeviceInfo.formatFingerprint(previousFingerprint), forKey: .previousDisplayFingerprint)
                }
                try entry.encode(newFingerprint, forKey: .newFingerprint)
                try entry.encode(OMEMODeviceInfo.formatFingerprint(newFingerprint), forKey: .newDisplayFingerprint)
            case .noBundle:
                try entry.encode("no_bundle", forKey: .outcome)
            case .notListed:
                try entry.encode("not_listed", forKey: .outcome)
            case let .failed(reason):
                try entry.encode("failed", forKey: .outcome)
                try entry.encode(reason, forKey: .error)
            }
        }
    }
}
