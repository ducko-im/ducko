import DuckoXMPP
import Foundation
import Logging

private let log = Logger(label: "im.ducko.core.omemo")

/// Who a message is encrypted to: the devices on each recipient's device lists, as last fetched or notified, that the
/// trust store allows (XEP-0384).
extension OMEMOService {
    /// Resolution from `shouldEncrypt`. Callers fail closed on every case but `.proceed` and `.userDisabled` when the
    /// conversation has encryption enabled.
    public enum EncryptionResolution: Sendable {
        /// Encryption authorized for these recipient device IDs. Never empty, since no trusted device resolves to
        /// `.noTrustedDevicesForPeer`.
        case proceed(trustedDeviceIDs: [UInt32])
        /// Conversation has encryption disabled by the user, so plaintext is intentional.
        case userDisabled
        /// No device on the peer's device list has a trust row: the peer has no OMEMO, or lists no devices.
        case noLocalDevicesForPeer
        /// The peer lists devices, but none of them is trusted.
        case noTrustedDevicesForPeer
        /// The peer's device list could not be read, so the devices to encrypt to are unknown.
        case deviceListUnavailable
        /// Service not wired (tests only; production wires at app start). Distinct from `.proceed` so callers throw
        /// `omemoServiceUnavailable` without a nil check.
        case serviceUnavailable
    }

    /// Resolves encryption for a send to `jid`.
    func shouldEncrypt(jid: BareJID, accountID: UUID, conversationEncryptionEnabled: Bool) async -> EncryptionResolution {
        guard conversationEncryptionEnabled else { return .userDisabled }
        guard let accountJID = accountJIDString(for: accountID) else {
            return .noLocalDevicesForPeer
        }
        let listed: [OMEMOTrust]
        do {
            listed = try await listedDevices(of: jid, accountID: accountID, accountJID: accountJID)
        } catch {
            return .deviceListUnavailable
        }
        if listed.isEmpty {
            return .noLocalDevicesForPeer
        }
        let tofu = trustOnFirstUse()
        let trusted = listed.filter { $0.trustLevel.isTrustedForEncryption(trustOnFirstUse: tofu) }.map(\.deviceID)
        if trusted.isEmpty {
            return .noTrustedDevicesForPeer
        }
        return .proceed(trustedDeviceIDs: trusted)
    }

    /// The devices on either of `jid`'s device lists, OMEMO 2 and legacy, as last fetched or notified, each fetched when
    /// none or an empty one is cached. A missing list counts as empty, and either list failing to read throws. Each
    /// listed device without a trust row gets an undecided one, so it counts under trust on first use at once.
    func currentDeviceIDs(for jid: BareJID, accountID: UUID) async throws -> Set<UInt32> {
        guard let client = accountService?.connectedClient(for: accountID) else {
            throw OMEMOServiceError.notConnected(accountID)
        }
        guard let omemoModule = await client.module(ofType: OMEMOModule.self) else {
            throw OMEMOServiceError.omemoNotAvailable
        }
        let devices = try await omemoModule.fetchListedDevices(of: jid)
        await seedUndecidedTrust(for: jid, devices: devices, accountID: accountID)
        return Set(devices)
    }

    /// The account's other devices are trusted like a contact's, so with trust on first use off a new one receives
    /// nothing until the user trusts it. None when the account's own list cannot be read: the message then misses the
    /// user's other devices, which discloses nothing, rather than failing every send.
    func trustedOwnDeviceIDs(accountID: UUID) async -> [UInt32] {
        guard let accountJID = accountJIDString(for: accountID), let ownJID = BareJID.parse(accountJID) else { return [] }
        do {
            let tofu = trustOnFirstUse()
            return try await listedDevices(of: ownJID, accountID: accountID, accountJID: accountJID)
                .filter { $0.trustLevel.isTrustedForEncryption(trustOnFirstUse: tofu) }.map(\.deviceID)
        } catch {
            log.warning("OMEMO own device list could not be read; encrypting to none of the account's other devices")
            log.debug("OMEMO own device list could not be read: \(error)")
            return []
        }
    }

    /// Whether `jid`'s device `deviceID` counts as trusted for encryption, as a send to it would count it. A device
    /// without a trust row counts as undecided, and one the account's trust guard refuses is not trusted whatever its
    /// stored row says, as after a distrust whose save failed.
    func isTrustedForEncryption(jid: BareJID, deviceID: UInt32, accountID: UUID) async -> Bool {
        await !trustedForEncryption([deviceID], of: jid, accountID: accountID).isEmpty
    }

    /// Those of `jid`'s devices `deviceIDs` that `isTrustedForEncryption` holds for.
    private func trustedForEncryption(_ deviceIDs: [UInt32], of jid: BareJID, accountID: UUID) async -> [UInt32] {
        guard let accountJID = accountJIDString(for: accountID) else { return [] }
        let rows = await loadAllDevicesMergingTrust(for: jid.description, accountJID: accountJID)
        let trustGuard = trustGuard(forAccountJID: accountJID)
        let tofu = trustOnFirstUse()
        return deviceIDs.filter { deviceID in
            guard !trustGuard.refuses(peer: jid, deviceID: deviceID) else { return false }
            let level = rows.first { $0.deviceID == deviceID }?.trustLevel ?? .undecided
            return level.isTrustedForEncryption(trustOnFirstUse: tofu)
        }
    }

    /// Those of `recipients`' devices a message now reaches, and whether any device it is meant for reads legacy OMEMO
    /// alone, whose element carries nothing but a body. The account's other trusted devices are among those it is meant
    /// for. A device the trust guard refuses, or that is on neither of its owner's lists by now, does not count. This
    /// device never decides, since it receives nothing. Throws while the account has no connection with OMEMO, or while
    /// this device has no identity to encrypt with.
    func reachableDevices(
        of recipients: [(jid: BareJID, deviceIDs: [UInt32])], accountID: UUID
    ) async throws -> (recipients: [(jid: BareJID, deviceIDs: [UInt32])], includesLegacyOnly: Bool) {
        guard let account = accountJIDString(for: accountID), let accountJID = BareJID.parse(account), let client = accountService?.connectedClient(for: accountID) else {
            throw OMEMOServiceError.notConnected(accountID)
        }
        guard let omemoModule = await client.module(ofType: OMEMOModule.self) else {
            throw OMEMOServiceError.omemoNotAvailable
        }
        await omemoModule.awaitIdentityIfSettingUp()
        guard let ownDeviceID = omemoModule.ownDeviceID else { throw OMEMOServiceError.encryptionNotSetUp }

        // Asks the server where the own list is not known yet, so it comes before the trust of any device is read.
        let ownDeviceIDs = await trustedOwnDeviceIDs(accountID: accountID)
        var trusted: [(jid: BareJID, deviceIDs: [UInt32])] = []
        for (jid, deviceIDs) in recipients {
            await trusted.append((jid, trustedForEncryption(deviceIDs, of: jid, accountID: accountID)))
        }
        let trustedOwn = await trustedForEncryption(ownDeviceIDs, of: accountJID, accountID: accountID)
        // The lists and the guard are read after everything that waits here, so a change made meanwhile counts.
        let trustGuard = trustGuard(forAccountJID: account)
        let ownVersions = omemoModule.listedVersions(of: accountJID)
        let readsLegacyAlone = { (jid: BareJID, deviceIDs: [UInt32], versions: [UInt32: Set<OMEMOWireFormat>]) in
            deviceIDs.contains { versions[$0] == [.legacy] && !(jid == accountJID && $0 == ownDeviceID) }
        }
        var includesLegacyOnly = readsLegacyAlone(accountJID, trustedOwn, ownVersions)
        var reached: [(jid: BareJID, deviceIDs: [UInt32])] = []
        for (jid, deviceIDs) in trusted {
            let versions = omemoModule.listedVersions(of: jid)
            let listed = deviceIDs.filter { versions[$0] != nil && !trustGuard.refuses(peer: jid, deviceID: $0) }
            if !listed.isEmpty { reached.append((jid, listed)) }
            includesLegacyOnly = includesLegacyOnly || readsLegacyAlone(jid, listed, versions)
        }
        return (reached, includesLegacyOnly)
    }

    /// `peer`'s stored trust rows for the devices on its current list. The guard takes in the stored rows before the
    /// list is read, so another process's decisions reach it even when the list cannot be read, and again once the list
    /// has seeded rows for newly listed devices.
    func listedDevices(of peer: BareJID, accountID: UUID, accountJID: String) async throws -> [OMEMOTrust] {
        _ = await loadAllDevicesMergingTrust(for: peer.description, accountJID: accountJID)
        let listed = try await currentDeviceIDs(for: peer, accountID: accountID)
        return await loadAllDevicesMergingTrust(for: peer.description, accountJID: accountJID).filter { listed.contains($0.deviceID) }
    }
}
