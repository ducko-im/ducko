import DuckoCore
import Foundation

/// The outcome of a command that changed something or answered a single question, which the human-readable formatters
/// print as `message` and JSON as a `command_result` record.
enum CLICommandResult {
    case unregisterCancelled
    case accountUnregistered(historyDeleted: Bool)
    case registrationSubmitted
    case passwordChanged
    case blocked(jid: String)
    case unblocked(jid: String)
    case directTransferStarted(fileName: String, jid: String)
    case transferAccepted(offerID: String, directory: String)
    case transferDeclined(offerID: String)
    case transferCanceled(fileName: String)
    case transferRetried(offerID: String, fileName: String, jid: String)
    case callDeclined(callID: String, from: String)
    case encryptedFileSaved(path: String)
    case reactionToggled(id: String, emoji: String, added: Bool, encryption: ChatService.ReactionEncryption)
    case messageRetracted(id: String)
    case messageEdited(id: String)
    /// A preference read, or set when `changed`.
    case preference(name: String, key: String, enabled: Bool, changed: Bool)
    case encryption(jid: String, enabled: Bool)
    case pinned(jid: String, pinned: Bool)
    case muted(jid: String, muted: Bool)
    case pinMoved(jid: String, direction: PinMoveDirection)
    case omemoSetupRetried(accountID: UUID)
    /// A send waits for the user's decisions about the devices printed before it.
    case sendHeld(jid: String)
    case heldSendDropped(jid: String, reason: HeldSendDropReason)
    case directedPresenceSent(jid: String)
    case subscriptionApproved(jid: String)
    case subscriptionDenied(jid: String)
    case statusShared(jid: String, result: ShareStatusResult)
    case statusRequested(jid: String)
    case roomLeft(room: String)
    case roomRemoved(room: String, historyDeleted: Bool)
    case roomDestroyed(room: String, historyDeleted: Bool)
    case currentRoom(room: String)
    case roomInvited(jid: String, room: String)
    case voiceChanged(nickname: String, granted: Bool)
    case kicked(nickname: String, room: String)
    case roomConfigSubmitted(room: String)
    case affiliationSet(room: String, jid: String, affiliation: RoomAffiliation)
    case moderated(serverID: String)
    case privateMessageSent(nickname: String)
    case ownAvatar(hash: String)
    case avatar(jid: String, hash: String, mimeType: String, size: Int)
    case avatarSaved(path: String, hash: String, mimeType: String, size: Int)
    case avatarPublished(hash: String, size: Int)
    case avatarRemoved
    case bookmarkAdded(jid: String)
    case bookmarkRemoved(jid: String)
    case accountRegistered(jid: String)

    /// Which way `/pin` moved a pinned contact or room, which JSON reports as `direction`.
    enum PinMoveDirection: String {
        case up, down
    }

    /// Why a held send was dropped without going out, which JSON reports as `reason`.
    enum HeldSendDropReason: String {
        case encryptionOff = "encryption_off"
        /// Something else, such as another device, brought about what the change was to do.
        case alreadyDone = "already_done"
    }

    var message: String {
        switch self {
        case .unregisterCancelled: "Canceled."
        case let .accountUnregistered(historyDeleted): "Account unregistered." + (historyDeleted ? "\nChat history deleted." : "")
        case .registrationSubmitted: "Registration submitted successfully."
        case .passwordChanged: "Password changed."
        case let .blocked(jid): "Blocked \(jid)."
        case let .unblocked(jid): "Unblocked \(jid)."
        case let .directTransferStarted(fileName, jid): "Sending \(fileName) to \(jid) directly. Use /transfers to check progress."
        case let .transferAccepted(offerID, directory): "Accepted file transfer: \(offerID), saving to \(directory)"
        case let .transferDeclined(offerID): "Declined file transfer: \(offerID)"
        case let .transferCanceled(fileName): "Canceled file transfer: \(fileName)"
        case let .transferRetried(_, fileName, jid): "Sending \(fileName) to \(jid) directly again. Use /transfers to check progress."
        case let .callDeclined(_, caller): "Declined the call from \(caller)."
        case let .encryptedFileSaved(path): "Saved encrypted file to \(path)"
        case let .reactionToggled(id, emoji, added, encryption):
            (added ? "Added \(emoji) to message: " : "Removed \(emoji) from message: ") + (id.collapsedToOneLine ?? "")
                + (encryption == .missing ? " (not encrypted)" : "")
        case let .messageRetracted(id): "Retracted message: \(id)"
        case let .messageEdited(id): "Edited message: \(id)"
        case let .preference(name, _, enabled, changed):
            changed ? "\(name) \(enabled ? "enabled" : "disabled")." : "\(name): \(enabled ? "on" : "off")"
        case let .encryption(jid, enabled): "Encryption \(enabled ? "enabled" : "disabled") for \(jid)."
        case let .pinned(jid, pinned): "\(pinned ? "Pinned" : "Unpinned") \(jid)."
        case let .muted(jid, muted): "\(muted ? "Muted" : "Unmuted") \(jid)."
        case let .pinMoved(jid, direction): "Moved \(jid) \(direction.rawValue)."
        case .omemoSetupRetried: "Retrying OMEMO setup."
        case let .sendHeld(jid):
            "Held until you decide about each device. /omemo-trust \(jid) trusts them all, and /omemo-untrust <jid> <device-id> refuses one."
        case let .heldSendDropped(jid, reason):
            switch reason {
            case .encryptionOff: "Dropped what was held for \(jid), since encryption is off now."
            case .alreadyDone: "Dropped what was held for \(jid), since it is already done."
            }
        case let .directedPresenceSent(jid): "Sent directed presence to \(jid)."
        case let .subscriptionApproved(jid): "Approved subscription from \(jid)."
        case let .subscriptionDenied(jid): "Denied subscription from \(jid)."
        case let .statusShared(jid, result):
            switch result {
            case .approved: "Approved \(jid)'s request to see your status."
            case .preApprovalSent: "Asked the server to share your status with \(jid) once they ask."
            case .alreadyShared: "\(jid) already sees your status."
            case .alreadyPreApproved: "\(jid) can already see your status as soon as they ask."
            }
        case let .statusRequested(jid): "Asked to see \(jid)'s status."
        case let .roomLeft(room): "Left \(room)."
        case let .roomRemoved(room, historyDeleted): historyDeleted ? "Removed \(room) and deleted its history." : "Removed \(room) from the list."
        case let .roomDestroyed(room, historyDeleted): "Room \(room) destroyed\(historyDeleted ? " and its history deleted" : "")."
        case let .currentRoom(room): "Current room: \(room)"
        case let .roomInvited(jid, room): "Invited \(jid) to \(room)."
        case let .voiceChanged(nickname, granted): granted ? "Granted voice to \(nickname)." : "Revoked voice from \(nickname)."
        case let .kicked(nickname, room): "Kicked \(nickname) from \(room)."
        case let .roomConfigSubmitted(room): "Submitted default room configuration for \(room)."
        case let .affiliationSet(room, jid, affiliation):
            switch affiliation {
            case .owner, .admin, .member: "Set \(jid)'s affiliation in \(room) to \(affiliation.displayName.lowercased())."
            case .outcast: "Banned \(jid) from \(room)."
            case .none: "Removed \(jid)'s affiliation in \(room)."
            }
        case let .moderated(serverID): "Moderated message (server-id: \(serverID))."
        case let .privateMessageSent(nickname): "PM to \(nickname) sent."
        case let .ownAvatar(hash): "Own avatar hash: \(hash)"
        case let .avatar(jid, hash, mimeType, size): "Avatar for \(jid):\n  Hash: \(hash)\n  Type: \(mimeType)\n  Size: \(size) bytes"
        case let .avatarSaved(path, hash, mimeType, size): "Saved avatar to \(path)\nHash: \(hash)\nType: \(mimeType)\nSize: \(size) bytes"
        case let .avatarPublished(hash, size): "Avatar published successfully.\nHash: \(hash)\nSize: \(size) bytes"
        case .avatarRemoved: "Avatar removed."
        case let .bookmarkAdded(jid): "Added bookmark for \(jid)."
        case let .bookmarkRemoved(jid): "Removed bookmark for \(jid)."
        case let .accountRegistered(jid): "Account registered: \(jid)"
        }
    }
}
