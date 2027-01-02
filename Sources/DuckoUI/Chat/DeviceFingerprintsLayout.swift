import DuckoCore
import Foundation

/// What Device Fingerprints shows for a chat apart from the devices themselves: its sections, the text of an empty
/// contact section, and which controls work.
struct DeviceFingerprintsLayout {
    enum Section: Hashable {
        case thisMac
        case contactDevices
        case otherOwnDevices
    }

    /// Which controls are disabled, such as while an operation or the reload after it runs.
    struct Controls: Equatable {
        let isTrustPopUpDisabled: Bool
        let isResetAllDisabled: Bool
        let isDoneDisabled: Bool
    }

    let isRoom: Bool
    /// Whether the chat is with the account's own address, whose devices are the account's other devices.
    let isSelfChat: Bool

    init(isRoom: Bool, peerJID: String, ownJID: String?) {
        self.isRoom = isRoom
        self.isSelfChat = ownJID.map { Self.isSelfChat(peerJID: peerJID, ownJID: $0) } ?? false
    }

    /// A room has no contact to compare with, and the account's own address has no devices but the account's.
    var showsContactDevices: Bool {
        !isRoom && !isSelfChat
    }

    /// A room offers no reset, since its members' sessions are each a chat of their own.
    var offersResetAll: Bool {
        !isRoom
    }

    func sections(hasThisMac: Bool, hasOtherOwnDevices: Bool) -> [Section] {
        var sections: [Section] = []
        if hasThisMac { sections.append(.thisMac) }
        if showsContactDevices { sections.append(.contactDevices) }
        if hasOtherOwnDevices { sections.append(.otherOwnDevices) }
        return sections
    }

    /// Resetting runs over the connection and needs a device to reset, and nothing runs beside an operation.
    static func controls(isBusy: Bool, isConnected: Bool, hasResettableDevice: Bool) -> Controls {
        Controls(
            isTrustPopUpDisabled: isBusy,
            isResetAllDisabled: isBusy || !isConnected || !hasResettableDevice,
            isDoneDisabled: isBusy
        )
    }

    static let unlistedText = "Devices can't be listed right now."

    /// An empty list read from the server means the contact has no encryption. One that couldn't be read, offline or
    /// because the request failed, says nothing about that.
    static func emptyContactDevicesText(peerName: String, isListed: Bool) -> String {
        isListed
            ? "\(peerName) hasn't set up encryption yet, so your messages can't be encrypted."
            : unlistedText
    }

    /// A fingerprint's eight groups as two lines of four.
    static func fingerprintLines(_ fingerprint: String) -> String {
        let groups = OMEMODeviceInfo.formatFingerprint(fingerprint).split(separator: " ")
        let firstLineCount = (groups.count + 1) / 2
        return [groups.prefix(firstLineCount), groups.dropFirst(firstLineCount)]
            .filter { !$0.isEmpty }
            .map { $0.joined(separator: " ") }
            .joined(separator: "\n")
    }

    /// Both are bare JIDs as `BareJID` describes them, so they compare as they are.
    static func isSelfChat(peerJID: String, ownJID: String) -> Bool {
        peerJID == ownJID
    }
}
