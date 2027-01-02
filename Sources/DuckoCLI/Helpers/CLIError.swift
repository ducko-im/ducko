import DuckoCore
import Foundation

enum CLIError: Error, LocalizedError {
    case noAccounts
    case accountNotFound(String)
    case positionOutOfRange(Int, accountCount: Int)
    case noPassword
    case noHiddenInput(field: String)
    case hiddenInputTooLong(maxBytes: Int)
    case emptyNewPassword
    case newPasswordsDiffer
    case invalidJID(String)
    case connectionFailed(String)
    case connectionTimeout
    case invalidPresenceStatus(String)
    case invalidDuration(String)
    case durationTooLong(String)
    case invalidDate(String)
    case noMUCService
    case noRoomSpecified
    case roomDestroyed(String, RoomDestruction)
    case fileNotFound(String)
    case noConversationTarget
    /// An address that names none of the account's conversations.
    case noConversation(String)
    /// An address that names none of the account's contacts.
    case notInRoster(String)
    case invalidTransferMethod(String)
    case noIncomingOffers
    case transferNotFound(String)
    case noDirectTransfers
    /// No incoming call waits for an answer.
    case noIncomingCalls
    case callNotFound(String)
    /// The user placed the call, on another device.
    case callPlacedElsewhere
    /// Several callers use the same id.
    case ambiguousCall(String)
    /// No file sent directly has a stored failure to send it again for, or none matching the argument.
    case noFailedTransfers
    /// Several failed files match the argument, each named with its contact.
    case ambiguousFailedTransfer([String])
    /// A chat whose recent messages hold no file a contact shared in an encrypted message.
    case noEncryptedFile(String)
    case malformedQuotedArgument(String)
    case omemoDeviceNotFound(deviceID: UInt32, jid: String)
    case omemoFingerprintMismatch(deviceID: UInt32, jid: String)
    /// The session printed no fingerprint for the device yet, so the user has none to approve it by.
    case omemoFingerprintNotShown(deviceID: UInt32, jid: String)
    /// No key is known for the device, and none it publishes could be read.
    case omemoKeyUnreadable(deviceID: UInt32, jid: String)
    /// Something sent earlier in the chat waits for the user's decisions about devices.
    case sendAlreadyHeld(String)
    case accountNotConnected
    case omemoSetupNotIncomplete
    case unlistedOption(String)
    case notYesOrNo(String)
    case registrationRedirected
    case captchaUnanswerable
    case inputEnded(field: String)

    var errorDescription: String? {
        switch self {
        case .noAccounts:
            "No accounts configured. Run 'ducko account add <jid>' to add one."
        case let .accountNotFound(id):
            "Account not found: \(id)"
        case let .positionOutOfRange(position, accountCount):
            "Place \(position) is past the last account. Use 1 to \(accountCount)."
        case .noPassword:
            "No password provided. Run in a terminal to enter interactively."
        case let .noHiddenInput(field):
            "No \(field) provided. Run in a terminal to enter it interactively."
        case let .hiddenInputTooLong(maxBytes):
            "Hidden input can be at most \(maxBytes) bytes long."
        case .emptyNewPassword:
            "The new password is empty."
        case .newPasswordsDiffer:
            "The new passwords do not match."
        case let .invalidJID(jid):
            "Invalid JID: \(jid)"
        case let .connectionFailed(message):
            message
        case .connectionTimeout:
            "Connection timed out after 30 seconds"
        case let .invalidPresenceStatus(status):
            "Invalid presence status: \(status). Valid values: available, away, xa, dnd, offline"
        case let .invalidDuration(token):
            "Invalid duration: \(token). Use a positive whole number with a unit s, m, or h (e.g. 30s, 15m, 2h)."
        case let .durationTooLong(token):
            "Duration too long: \(token). The maximum is 24h; use --keep-alive to hold indefinitely."
        case let .invalidDate(string):
            "Invalid ISO 8601 date: \(string)"
        case .noMUCService:
            "No MUC service found on this server."
        case .noRoomSpecified:
            "No room specified. Join a room with /join or provide a room JID."
        case let .roomDestroyed(room, destruction):
            "\(room): \(destruction.displayText) (use /join to create a new room there)"
        case let .fileNotFound(path):
            "File not found: \(path)"
        case .noConversationTarget:
            "No conversation target. Use: /sendfile [jid] <path>"
        case let .noConversation(address):
            "No conversation with \(address)"
        case let .notInRoster(address):
            "\(address) is not in your contacts."
        case let .invalidTransferMethod(method):
            "Invalid transfer method: \(method). Valid values: auto, http, jingle"
        case .noIncomingOffers:
            "No incoming file transfer offers."
        case let .transferNotFound(sid):
            "Transfer not found: \(sid)"
        case .noDirectTransfers:
            "No direct file transfers under way."
        case .noIncomingCalls:
            "No incoming call is waiting for an answer."
        case let .callNotFound(callID):
            "Call not found: \(callID). It may have ended."
        case .callPlacedElsewhere:
            "You placed this call on another device. End it there."
        case let .ambiguousCall(callID):
            "Several people are calling with the id \(callID). Use /decline-call without an id to decline the newest call."
        case .noFailedTransfers:
            "No failed direct file transfer to retry."
        case let .ambiguousFailedTransfer(candidates):
            "Several failed files match. Name one of them: \(candidates.joined(separator: ", "))"
        case let .noEncryptedFile(address):
            "No encrypted file received from \(address)."
        case let .malformedQuotedArgument(detail):
            "Invalid nickname argument: \(detail). Quote nicknames containing spaces, e.g. \"Alice Smith\"."
        case let .omemoDeviceNotFound(deviceID, jid):
            "Device \(deviceID) not found for \(jid)."
        case let .omemoFingerprintMismatch(deviceID, jid):
            "The fingerprint does not match the key of device \(deviceID) for \(jid)."
        case let .omemoFingerprintNotShown(deviceID, jid):
            "This session has not shown the fingerprint of device \(deviceID) for \(jid) yet. Use /omemo-devices \(jid) to see it first."
        case let .omemoKeyUnreadable(deviceID, jid):
            "The key of device \(deviceID) for \(jid) could not be read, so the device cannot be trusted."
        case let .sendAlreadyHeld(jid):
            "Cannot send: an earlier send to \(jid) is still held, and this one was not kept. Decide about the devices first."
        case .accountNotConnected:
            "The account is not connected."
        case .omemoSetupNotIncomplete:
            "This device's encryption setup is not incomplete."
        case let .unlistedOption(value):
            "\(value) is not one of the listed options."
        case let .notYesOrNo(value):
            "\(value) is not yes or no."
        case .registrationRedirected:
            "The server registers accounts only on the web page shown above."
        case .captchaUnanswerable:
            "Nothing was submitted, since the challenge shown above can't be answered."
        case let .inputEnded(field):
            "Input ended before \(field) had a value."
        }
    }
}
