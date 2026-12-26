import DuckoXMPP
import Foundation

/// Who an encrypted message to a room goes to (XEP-0384).
extension ChatService {
    /// The trusted devices of the members of the room `conversation` that have any. Members without one receive nothing.
    /// Fail-closed while a member's request for unencrypted messages is unanswered, when the service is unwired, the room
    /// is not known to be non-anonymous, its member lists or one member's device list cannot be read, or no member but the
    /// user has a trusted device.
    func groupRecipients(in conversation: Conversation, accountID: UUID) async throws -> [(jid: BareJID, deviceIDs: [UInt32])] {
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
        return try await groupRecipients(among: memberJIDs, in: room, omemoService: omemoService, accountID: accountID)
    }

    /// The trusted devices of each of `memberJIDs` but the account itself, whose own devices are encrypted to
    /// separately. Members without a trusted device are left out, and none having one throws, naming them.
    private func groupRecipients(
        among memberJIDs: [BareJID], in room: BareJID, omemoService: OMEMOService, accountID: UUID
    ) async throws -> [(jid: BareJID, deviceIDs: [UInt32])] {
        let ownJID = resolvedAccountJID(for: accountID)
        let members = memberJIDs.filter { $0 != ownJID }
        let resolutions = await withTaskGroup(of: (BareJID, OMEMOService.EncryptionResolution).self) { group in
            for member in members {
                group.addTask { await (member, omemoService.shouldEncrypt(jid: member, accountID: accountID, conversationEncryptionEnabled: true)) }
            }
            var resolutions: [BareJID: OMEMOService.EncryptionResolution] = [:]
            for await (member, resolution) in group {
                resolutions[member] = resolution
            }
            return resolutions
        }
        var recipients: [(jid: BareJID, deviceIDs: [UInt32])] = []
        var untrustedJIDs: [BareJID] = []
        for member in members {
            guard let resolution = resolutions[member] else { continue }
            switch resolution {
            case let .proceed(deviceIDs):
                recipients.append((jid: member, deviceIDs: deviceIDs))
            case .noLocalDevicesForPeer, .noTrustedDevicesForPeer:
                untrustedJIDs.append(member)
            case .deviceListUnavailable:
                throw ChatServiceError.omemoDeviceListUnavailable(conversationJID: member)
            case .userDisabled, .serviceUnavailable:
                // Neither is reached: encryption was asked for, and the service is wired.
                throw ChatServiceError.omemoServiceUnavailable(conversationJID: room)
            }
        }
        guard !recipients.isEmpty else {
            throw ChatServiceError.omemoNoTrustedDevicesInRoom(roomJID: room, untrustedJIDs: untrustedJIDs)
        }
        return recipients
    }
}
