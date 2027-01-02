import DuckoXMPP
import Foundation

/// Who an encrypted message to a room goes to (XEP-0384).
extension ChatService {
    /// The trusted devices of the members of the room `conversation` that have any, and for `content`, who the message
    /// leaves out. Members without a trusted device receive nothing. Fail-closed while a member's request for
    /// unencrypted messages is unanswered, when the service is unwired, the room is not known to be non-anonymous, its
    /// member lists or one member's device list cannot be read, or no member but the user has a trusted device. In the
    /// last case, unless this is an `inquiry`, it looks up the undecided devices' keys and throws `undecidedDevices`
    /// when a decision can change that. No other case looks up a key.
    func groupRecipients(
        _ kind: EncryptedSendKind, in conversation: Conversation, accountID: UUID
    ) async throws -> (recipients: [(jid: BareJID, deviceIDs: [UInt32])], leftOut: LeftOutDevices?) {
        let room = conversation.jid
        try refuseWhilePlaintextRequested(in: conversation)
        guard let omemoService else {
            throw ChatServiceError.omemoServiceUnavailable(conversationJID: room)
        }
        guard await roomAdvertisesAskingIfUnknown(XMPPNamespaces.mucNonAnonymous, room: room, accountID: accountID) else {
            throw ChatServiceError.omemoRoomNotNonAnonymous(roomJID: room)
        }

        let memberJIDs = try await roomService.roomMemberJIDs(roomJIDString: room.description, accountID: accountID)
        guard !memberJIDs.isEmpty else {
            throw ChatServiceError.encryptionFailed("no room members with known JIDs")
        }
        let ownJID = resolvedAccountJID(for: accountID)
        // The account's own devices are encrypted to separately. The server lists the members in no lasting order.
        let members = memberJIDs.filter { $0 != ownJID }.sorted { $0.description < $1.description }
        let resolutions = await resolveEncryption(forMembers: members, omemoService: omemoService, accountID: accountID)
        var (recipients, leftOut) = try groupRecipients(among: members, in: room, by: resolutions)
        if recipients.isEmpty, kind != .inquiry {
            // The decisions are read again here, so the message goes by these from now on.
            let (toDecide, decisions) = try await omemoService.devicesToDecide(of: members, asksAboutAll: false, accountID: accountID)
            guard toDecide.devices.isEmpty else {
                throw ChatServiceError.undecidedDevices(conversationJID: room, toDecide)
            }
            (recipients, leftOut) = try groupRecipients(among: members, in: room, by: decisions.mapValues(OMEMOService.EncryptionResolution.init))
        }
        guard !recipients.isEmpty else { throw ChatServiceError.omemoNoTrustedDevicesInRoom(roomJID: room, untrustedJIDs: members) }
        guard kind == .content else { return (recipients, nil) }
        if let ownJID, let own = await LeftOutDevices.Person(ownJID, by: omemoService.ownDeviceDecisions(accountID: accountID)) {
            leftOut.append(own)
        }
        return (recipients, LeftOutDevices(people: leftOut))
    }

    private func resolveEncryption(
        forMembers members: [BareJID], omemoService: OMEMOService, accountID: UUID
    ) async -> [BareJID: OMEMOService.EncryptionResolution] {
        await withTaskGroup(of: (BareJID, OMEMOService.EncryptionResolution).self) { group in
            for member in members {
                group.addTask { await (member, omemoService.shouldEncrypt(jid: member, accountID: accountID, conversationEncryptionEnabled: true)) }
            }
            var resolutions: [BareJID: OMEMOService.EncryptionResolution] = [:]
            for await (member, resolution) in group {
                resolutions[member] = resolution
            }
            return resolutions
        }
    }

    /// The trusted devices of each of `members` that has any by `resolutions`, and those of them who have an undecided
    /// device or none.
    private func groupRecipients(
        among members: [BareJID], in room: BareJID, by resolutions: [BareJID: OMEMOService.EncryptionResolution]
    ) throws -> (recipients: [(jid: BareJID, deviceIDs: [UInt32])], leftOut: [LeftOutDevices.Person]) {
        var recipients: [(jid: BareJID, deviceIDs: [UInt32])] = []
        var leftOut: [LeftOutDevices.Person?] = []
        for member in members {
            guard let resolution = resolutions[member] else { continue }
            switch resolution {
            case let .proceed(deviceIDs, undecided):
                recipients.append((jid: member, deviceIDs: deviceIDs))
                leftOut.append(LeftOutDevices.Person(member, undecided: undecided, hasApprovedDevice: true))
            case .noLocalDevicesForPeer:
                leftOut.append(LeftOutDevices.Person(jid: member.description, undecidedDeviceIDs: [], hasApprovedDevice: false))
            case let .noTrustedDevicesForPeer(undecided):
                leftOut.append(LeftOutDevices.Person(member, undecided: undecided, hasApprovedDevice: false))
            case .deviceListUnavailable:
                throw ChatServiceError.omemoDeviceListUnavailable(conversationJID: member)
            case .userDisabled, .serviceUnavailable:
                // Neither is reached: encryption was asked for, and the service is wired.
                throw ChatServiceError.omemoServiceUnavailable(conversationJID: room)
            }
        }
        return (recipients, leftOut.compactMap(\.self))
    }
}
