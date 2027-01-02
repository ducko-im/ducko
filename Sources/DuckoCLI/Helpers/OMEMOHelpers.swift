import DuckoCore
import DuckoXMPP
import Foundation

/// The devices of one address, in the order of its lists.
struct OMEMODeviceListing {
    let jid: String
    let devices: [OMEMODeviceInfo]
    /// Whether the device lists could be read.
    var isListed = true
}

/// The devices of `jid`, each with the key it is known by, or else the one it publishes.
func omemoDeviceListing(of jid: String, accountID: UUID, environment: AppEnvironment) async -> OMEMODeviceListing {
    let (devices, isListed) = await environment.omemoService.deviceInfoListing(for: jid, accountID: accountID, lookingUpKeys: true)
    return OMEMODeviceListing(jid: jid, devices: devices, isListed: isListed)
}

/// The lines listing the devices of `listing`, one per device, or the empty result when it has none, which says whether
/// the device lists could be read.
func omemoDeviceLines(_ listing: OMEMODeviceListing, accountID: UUID, formatter: any CLIFormatter) -> [String] {
    guard !listing.devices.isEmpty else {
        return [formatter.formatEmptyResult(.omemoDevices(jid: listing.jid, accountID: accountID, isListed: listing.isListed))]
    }
    return listing.devices.map(formatter.formatOMEMODevice)
}

/// The lines listing the devices of `listings` for a send in the chat with `chat`. Except in JSON, whose records name the
/// owner, a line with the owner's address stands above each owner's devices unless they are all the contact's.
func omemoDeviceLines(_ listings: [OMEMODeviceListing], in chat: BareJID, accountID: UUID, formatter: any CLIFormatter) -> [String] {
    let namesOwners = !(formatter is JSONFormatter) && listings.contains { $0.jid != chat.description }
    return listings.flatMap { listing in
        let heading = namesOwners && !listing.devices.isEmpty ? ["\(listing.jid):"] : []
        return heading + omemoDeviceLines(listing, accountID: accountID, formatter: formatter)
    }
}

/// `devices` by owner, in the order they come in.
func omemoDeviceListings(of devices: [OMEMODeviceInfo]) -> [OMEMODeviceListing] {
    devices.groupedByOwner().map { OMEMODeviceListing(jid: $0.jid, devices: $0.devices) }
}

/// The devices that kept a send in the chat with `chat` from going out: those `error` says the user has to decide about,
/// or all devices of the people it was for when none of them may receive it. Empty for any other error, and for a room
/// whose trusted devices have no usable key.
func omemoDevices(
    refusedWith error: any Error, in chat: BareJID, accountID: UUID, environment: AppEnvironment
) async -> [OMEMODeviceListing] {
    let people: [BareJID]
    switch error {
    case let ChatService.ChatServiceError.undecidedDevices(_, undecided): return omemoDeviceListings(of: undecided.devices)
    case let ChatService.ChatServiceError.omemoNoTrustedDevices(contact): people = [contact]
    case let ChatService.ChatServiceError.omemoNoTrustedDevicesInRoom(_, members): people = members
    case OMEMOModuleError.noUsableRecipientDevices:
        let isRoom = await MainActor.run {
            environment.chatService.openConversations.contains { $0.accountID == accountID && $0.jid == chat && $0.type == .groupchat }
        }
        people = isRoom ? [] : [chat]
    default: people = []
    }
    var listings: [OMEMODeviceListing] = []
    for person in people {
        await listings.append(omemoDeviceListing(of: person.description, accountID: accountID, environment: environment))
    }
    return listings
}

/// Names the command that trusts one of the devices of `listings`, unless none of them has a key to trust.
func printOMEMOTrustHint(for listings: [OMEMODeviceListing]) {
    guard listings.contains(where: { $0.devices.contains { !$0.fingerprint.isEmpty } }) else { return }
    printToStandardError("To trust a device, run: \(omemoTrustCommand)")
}

/// Runs `send`, a one-shot command's send to `recipient`. When it fails because no device may receive it, the devices are
/// printed before the error is rethrown, while the account is still connected: on standard error, or in JSON as records on
/// standard output.
@MainActor
func listingRefusedOMEMODevices(
    sendingTo recipient: BareJID, accountID: UUID, environment: AppEnvironment, formatter: any CLIFormatter, _ send: () async throws -> Void
) async throws {
    do {
        try await send()
    } catch {
        let listings = await omemoDevices(refusedWith: error, in: recipient, accountID: accountID, environment: environment)
        for line in omemoDeviceLines(listings, in: recipient, accountID: accountID, formatter: formatter) {
            printWarning(line, formatter: formatter)
        }
        printOMEMOTrustHint(for: listings)
        throw error
    }
}

/// The contact's device with `deviceID` as the device list shows it, reading the published key of that device alone.
func omemoDevice(jid: String, deviceID: UInt32, accountID: UUID, environment: AppEnvironment) async throws -> OMEMODeviceInfo {
    let devices = await environment.omemoService.deviceInfoList(for: jid, accountID: accountID)
    guard let device = devices.first(where: { $0.deviceID == deviceID }) else {
        throw CLIError.omemoDeviceNotFound(deviceID: deviceID, jid: jid)
    }
    return await environment.omemoService.lookingUpKeys(of: [device], accountID: accountID)[0]
}

/// The contact's device with `deviceID` for an approval of the key whose fingerprint the user typed. Throws unless that is
/// the key the device is known by, or else the one it publishes now.
func omemoDevice(
    jid: String, deviceID: UInt32, withTypedFingerprint typed: String, accountID: UUID, environment: AppEnvironment
) async throws -> OMEMODeviceInfo {
    let device = try await omemoDevice(jid: jid, deviceID: deviceID, accountID: accountID, environment: environment)
    guard !device.fingerprint.isEmpty else { throw CLIError.omemoKeyUnreadable(deviceID: deviceID, jid: jid) }
    guard OMEMODeviceInfo.isFingerprint(device.fingerprint, typedAs: typed) else { throw CLIError.omemoFingerprintMismatch(deviceID: deviceID, jid: jid) }
    return device
}

extension OMEMODeviceInfo {
    /// Whether `typed` is the stored `fingerprint` in its displayed or stored form, ignoring case and whitespace.
    static func isFingerprint(_ fingerprint: String, typedAs typed: String) -> Bool {
        let candidate = compacted(typed)
        let displayed = compacted(formatFingerprint(fingerprint))
        let stored = compacted(fingerprint)
        return candidate == displayed || candidate == stored
    }

    private static func compacted(_ fingerprint: String) -> String {
        fingerprint.filter { !$0.isWhitespace }.lowercased()
    }
}
