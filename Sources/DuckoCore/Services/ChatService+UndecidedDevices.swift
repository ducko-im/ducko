import DuckoXMPP
import Foundation

/// Which devices an encrypted send goes to, and when it waits for the user's decision about a device (XEP-0384 §8).
extension ChatService {
    enum EncryptedSendKind {
        /// A message, a reply, or a file's message. In a chat with one contact, it waits for a decision about every
        /// device it could go to while `asksAboutUndecidedDevices` is on. Otherwise it waits only when nobody it is for
        /// has an approved device.
        case content
        /// A correction, a retraction, or a reaction. An undecided device never got what it changes, so the change waits
        /// only when nobody it is for has an approved device.
        case change
        /// Asking how a change would go out, without sending it. No key is looked up, since the question comes up whenever
        /// the pointer rests on a message.
        case inquiry
    }

    /// The contact's approved devices for a 1:1 send, and for `content`, who it leaves out. Nil when the user switched
    /// encryption off, the only case that may go out in the clear.
    ///
    /// Throws `undecidedDevices` when the send has to wait for a decision, `omemoNoLocalDevices` when the contact lists no
    /// device, `omemoNoTrustedDevices` when the user refused all of them, and `noUsableRecipientDevices` when none is
    /// approved and the undecided ones publish no key to decide about. Keys are looked up only where the send may have to
    /// wait, so a device that does not matter cannot fail it, and never for an `inquiry`, where no approved device throws
    /// `omemoNoTrustedDevices`.
    func trustedDeviceIDsForSend(
        _ kind: EncryptedSendKind, to jid: BareJID, in conversation: Conversation, accountID: UUID
    ) async throws -> (deviceIDs: [UInt32], leftOut: LeftOutDevices?)? {
        try refuseWhilePlaintextRequested(in: conversation)
        var approved: [UInt32]
        var undecided: [OMEMODeviceInfo]
        switch await resolveEncryption(jid: jid, accountID: accountID, conversationEncryptionEnabled: conversation.encryptionEnabled) {
        case let .proceed(deviceIDs, others): (approved, undecided) = (deviceIDs, others)
        case let .noTrustedDevicesForPeer(devices): (approved, undecided) = ([], devices)
        case .userDisabled: return nil
        case .noLocalDevicesForPeer: throw ChatServiceError.omemoNoLocalDevices(conversationJID: jid)
        case .deviceListUnavailable: throw ChatServiceError.omemoDeviceListUnavailable(conversationJID: jid)
        case .serviceUnavailable: throw ChatServiceError.omemoServiceUnavailable(conversationJID: jid)
        }
        guard let omemoService else { throw ChatServiceError.omemoServiceUnavailable(conversationJID: jid) }
        // With every device of the contact refused, a decision about the user's own would not let the message out.
        guard !approved.isEmpty || (kind != .inquiry && !undecided.isEmpty) else {
            throw ChatServiceError.omemoNoTrustedDevices(conversationJID: jid)
        }

        // In a chat with oneself the account is the contact.
        let ownJID = resolvedAccountJID(for: accountID).flatMap { $0 == jid ? nil : $0 }
        var ownPerson = if kind == .content, let ownJID {
            await LeftOutDevices.Person(ownJID, by: omemoService.ownDeviceDecisions(accountID: accountID))
        } else {
            LeftOutDevices.Person?.none
        }
        let asksAboutAll = kind == .content && asksAboutUndecidedDevices
        if approved.isEmpty || (asksAboutAll && !(undecided.isEmpty && ownPerson == nil)) {
            let owners = asksAboutAll ? [jid, ownJID].compactMap(\.self) : [jid]
            // The decisions are read again here, so the send goes by these from now on.
            let (toDecide, decisions) = try await omemoService.devicesToDecide(of: owners, asksAboutAll: asksAboutAll, accountID: accountID)
            let waits = toDecide.hasApprovedDevice
                ? !toDecide.devices.isEmpty
                : toDecide.devices.contains { $0.peerJID == jid.description }
            guard !waits else { throw ChatServiceError.undecidedDevices(conversationJID: jid, toDecide) }
            let contacts = decisions[jid] ?? OMEMOService.DeviceDecisions()
            guard !contacts.isEmpty else { throw ChatServiceError.omemoNoLocalDevices(conversationJID: jid) }
            guard !contacts.approved.isEmpty else {
                guard !contacts.undecided.isEmpty else { throw ChatServiceError.omemoNoTrustedDevices(conversationJID: jid) }
                throw OMEMOModuleError.noUsableRecipientDevices
            }
            (approved, undecided) = (contacts.approved.map(\.deviceID), contacts.undecided)
            if let ownJID, let own = decisions[ownJID] { ownPerson = LeftOutDevices.Person(ownJID, by: own) }
        }
        guard kind == .content else { return (approved, nil) }
        let contact = LeftOutDevices.Person(jid, undecided: undecided, hasApprovedDevice: true)
        return (approved, LeftOutDevices(people: [contact, ownPerson].compactMap(\.self)))
    }

    /// Refuses a file for the encrypted conversation `conversationID` with what its message would be refused with now, so
    /// nothing is uploaded for a message that cannot go out. Does nothing in an unencrypted chat, nor in a private chat
    /// with a room's occupant, where nothing is encrypted.
    func requireDecidedDevices(inConversation conversationID: UUID, accountID: UUID) async throws {
        let conversation = try await storedConversation(id: conversationID, accountID: accountID)
        guard conversation.encryptionEnabled, conversation.occupantNickname == nil else { return }
        guard accountService?.connectedClient(for: accountID) != nil else { throw ChatServiceError.notConnected(accountID) }
        if conversation.type == .groupchat {
            _ = try await groupRecipients(.content, in: conversation, accountID: accountID)
        } else {
            _ = try await trustedDeviceIDsForSend(.content, to: conversation.jid, in: conversation, accountID: accountID)
        }
    }
}

extension LeftOutDevices.Person {
    /// `jid` with its undecided devices by `decisions`, or nil without any.
    init?(_ jid: BareJID, by decisions: OMEMOService.DeviceDecisions) {
        self.init(jid, undecided: decisions.undecided, hasApprovedDevice: !decisions.approved.isEmpty)
    }

    /// `jid` with the devices the user has yet to decide about, or nil without any.
    init?(_ jid: BareJID, undecided: [OMEMODeviceInfo], hasApprovedDevice: Bool) {
        guard !undecided.isEmpty else { return nil }
        self.init(jid: jid.description, undecidedDeviceIDs: undecided.map(\.deviceID), hasApprovedDevice: hasApprovedDevice)
    }
}
