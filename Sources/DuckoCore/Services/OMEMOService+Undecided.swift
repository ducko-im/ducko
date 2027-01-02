import DuckoXMPP
import Foundation
import Logging

private let log = Logger(label: "im.ducko.core.omemo")

/// The devices the user has yet to decide about before they receive a message.
public struct UndecidedDevices: Sendable {
    /// Each with its owner in `peerJID` and the fingerprint of the key a decision is about.
    public let devices: [OMEMODeviceInfo]
    /// Whether the contact, or in a room any other member, has an approved device.
    public let hasApprovedDevice: Bool
    /// Whether no listed device of the contact, or of the other members, has a decision.
    public let isFirstDecision: Bool
    /// The addresses whose approved device lets the message out: the contact's, or in a room those of every member asked
    /// about, also of one without an undecided device. The user's own is among them only in a chat with oneself.
    public let readerJIDs: Set<String>

    public init(devices: [OMEMODeviceInfo], hasApprovedDevice: Bool, isFirstDecision: Bool, readerJIDs: Set<String>) {
        self.devices = devices
        self.hasApprovedDevice = hasApprovedDevice
        self.isFirstDecision = isFirstDecision
        self.readerJIDs = readerJIDs
    }
}

/// Which devices are approved, and which need a decision before anything is encrypted to them (XEP-0384 §8).
extension OMEMOService {
    /// This device of the account `owner`, and the stored form of its identity key.
    struct ThisDevice {
        let owner: BareJID
        let deviceID: UInt32
        let fingerprint: String
    }

    /// What the user's decisions say of a device under the key it is known by.
    struct DeviceTrust {
        /// The level before Trust On First Use counts.
        let level: OMEMOTrustLevel
        /// The key the trust guard holds for the device, else the stored one. Empty when neither is known.
        let fingerprint: String
        /// Whether the trust guard refuses the device's sessions.
        let isRefused: Bool

        /// Whether a message may be encrypted to the device. Trust On First Use approves an undecided device, but not one
        /// the trust guard refuses.
        func isApproved(trustOnFirstUse: Bool) -> Bool {
            !isRefused && level.isTrustedForEncryption(trustOnFirstUse: trustOnFirstUse)
        }

        /// Whether the device is approved, as `isApproved` says, or nil while the user has yet to decide about it.
        func decision(trustOnFirstUse: Bool) -> Bool? {
            if isApproved(trustOnFirstUse: trustOnFirstUse) { return true }
            return level == .undecided ? nil : false
        }
    }

    /// One address's listed devices by the user's decisions, in the order of its lists.
    struct DeviceDecisions {
        var approved: [OMEMODeviceInfo] = []
        var undecided: [OMEMODeviceInfo] = []
        var refused: [OMEMODeviceInfo] = []

        var isEmpty: Bool {
            approved.isEmpty && undecided.isEmpty && refused.isEmpty
        }
    }

    // MARK: - Rule

    /// The one rule for whether `owner`'s device `deviceID` is approved, from its stored row `row`, the account's trust
    /// guard and this device. An approval holds for the key it was made for and no other:
    ///
    /// - This device is verified under its own key, which the guard holds from then on, so a session built from another
    ///   key published under its id is refused. When the guard holds another key for it, it is untrusted.
    /// - A grant of another key than the held one leaves the held key undecided, also when the guard refuses the device,
    ///   since another process stores a changed key as untrusted before the user can approve it there. A distrust made in
    ///   this process that is not saved yet stands over it.
    /// - Any other device the guard refuses is untrusted, whatever its row says.
    /// - A device without a row is undecided, as is one with a grant that names no key, since nobody saw one.
    func trust(
        inDevice deviceID: UInt32, of owner: BareJID, row: OMEMOTrust?, trustGuard: OMEMOTrustGuard, thisDevice: ThisDevice?
    ) -> DeviceTrust {
        if let thisDevice, owner == thisDevice.owner, deviceID == thisDevice.deviceID {
            guard let grant = trustGuard.prepareGrant(peer: owner, deviceID: deviceID, fingerprint: thisDevice.fingerprint) else {
                return DeviceTrust(
                    level: .untrusted, fingerprint: trustGuard.heldFingerprint(peer: owner, deviceID: deviceID), isRefused: true
                )
            }
            if trustGuard.refuses(peer: owner, deviceID: deviceID) {
                trustGuard.applyGrant(peer: owner, deviceID: deviceID, decision: grant.decision)
            }
            return DeviceTrust(level: .verified, fingerprint: thisDevice.fingerprint, isRefused: false)
        }
        let held = trustGuard.heldFingerprint(peer: owner, deviceID: deviceID)
        let isRefused = trustGuard.refuses(peer: owner, deviceID: deviceID)
        let level = row?.decidedLevel ?? .undecided
        let isGrantOfAnotherKey = if let row, level.isTrustedForEncryption, !held.isEmpty {
            !OMEMOFingerprint.matches(row.fingerprint, held)
        } else {
            false
        }
        let resolved: OMEMOTrustLevel = if isGrantOfAnotherKey, !trustGuard.hasUnsavedDistrust(peer: owner, deviceID: deviceID) {
            .undecided
        } else if isRefused {
            .untrusted
        } else {
            level
        }
        return DeviceTrust(level: resolved, fingerprint: held.isEmpty ? row?.fingerprint ?? "" : held, isRefused: isRefused)
    }

    /// This device of the account, from the module of its client, else as stored. Nil before the account has one.
    func thisDevice(accountID: UUID, accountJID: String) async -> ThisDevice? {
        guard let owner = BareJID.parse(accountJID) else { return nil }
        if let device = accountService?.omemoModule(for: accountID)?.ownDevice {
            return ThisDevice(owner: owner, deviceID: device.deviceID, fingerprint: device.fingerprint)
        }
        guard let identity = try? await omemoStore.loadIdentity(for: accountJID),
              let keyPair = try? OMEMOIdentityKeyPair(rawRepresentation: Array(identity.identityKeyData)) else { return nil }
        return ThisDevice(
            owner: owner, deviceID: identity.deviceID, fingerprint: omemoFingerprint(of: keyPair.publicKeyBytes, format: .omemo2)
        )
    }

    /// What the rule says of `owner`'s devices `deviceIDs`, in their order, whether or not its lists hold them. Goes by the
    /// rows as they are stored now, and asks the server nothing.
    func trust(inDevices deviceIDs: [UInt32], of owner: BareJID, accountID: UUID) async -> [(deviceID: UInt32, trust: DeviceTrust)] {
        guard let accountJID = accountJIDString(for: accountID) else { return [] }
        let thisDevice = await thisDevice(accountID: accountID, accountJID: accountJID)
        let rows = await loadAllDevicesMergingTrust(for: owner.description, accountJID: accountJID)
        let trustGuard = trustGuard(forAccountJID: accountJID)
        return deviceIDs.map { deviceID in
            let row = rows.first { $0.deviceID == deviceID }
            return (deviceID, trust(inDevice: deviceID, of: owner, row: row, trustGuard: trustGuard, thisDevice: thisDevice))
        }
    }

    /// Those of `jid`'s devices `deviceIDs` a message may be encrypted to, whether or not its lists hold them.
    func trustedForEncryption(_ deviceIDs: [UInt32], of jid: BareJID, accountID: UUID) async -> [UInt32] {
        let devices = await trust(inDevices: deviceIDs, of: jid, accountID: accountID)
        let tofu = trustOnFirstUse()
        return devices.filter { $0.trust.isApproved(trustOnFirstUse: tofu) }.map(\.deviceID)
    }

    // MARK: - Decisions

    /// `jid`'s listed devices by the user's decisions. An undecided device counts as approved while Trust On First Use is
    /// on. Fetches the lists that are not known yet, and no key. Throws when a list cannot be read.
    ///
    /// The lists are read before this device's identity: setup installs that before it lists the device, so a listed one is
    /// known to be this device.
    func deviceDecisions(of jid: BareJID, accountID: UUID) async throws -> DeviceDecisions {
        guard let accountJID = accountJIDString(for: accountID) else { throw OMEMOServiceError.notConnected(accountID) }
        let listed = try await listedDevices(of: jid, accountID: accountID, accountJID: accountJID)
        let devices = await judged(listed, of: jid, accountID: accountID)
        let tofu = trustOnFirstUse()
        var decisions = DeviceDecisions()
        for (info, trust) in devices {
            switch trust.decision(trustOnFirstUse: tofu) {
            case true?: decisions.approved.append(info)
            case nil: decisions.undecided.append(info)
            case false?: decisions.refused.append(info)
            }
        }
        return decisions
    }

    /// `jid`'s devices `deviceIDs`, listed or stored, by the rule, and as they are shown.
    func judged(_ deviceIDs: [UInt32], of jid: BareJID, accountID: UUID) async -> [(info: OMEMODeviceInfo, trust: DeviceTrust)] {
        let versions = await listedVersions(of: jid, accountID: accountID)
        return await trust(inDevices: deviceIDs, of: jid, accountID: accountID).map { deviceID, trust in
            let info = OMEMODeviceInfo(
                peerJID: jid.description, deviceID: deviceID, fingerprint: trust.fingerprint, trustLevel: trust.level, versions: versions[deviceID] ?? []
            )
            return (info, trust)
        }
    }

    /// The undecided devices of `jids`, a contact or a room's members, and of the account when they name it, with the keys
    /// the user decides about. A key neither held nor stored is read from what the device publishes, and travels in the
    /// result alone, so a later decision passes it on. A device that publishes no usable key is left out, since it can
    /// receive nothing. Throws `omemoDeviceListUnavailable` when a contact's lists or keys cannot be read. The account's
    /// own devices whose list or key cannot be read are left out instead.
    public func undecidedDevices(of jids: [BareJID], accountID: UUID) async throws -> UndecidedDevices {
        try await devicesToDecide(of: jids, asksAboutAll: true, accountID: accountID).undecided
    }

    /// What `undecidedDevices(of:accountID:)` returns, with the decisions it was worked out from, by owner, for a send that
    /// goes on by them. Unless the send asks about every device, none has to be decided about once a contact has an approved
    /// one. `undecided` then names none, and no key is looked up, so one that cannot be read does not fail the send.
    func devicesToDecide(
        of jids: [BareJID], asksAboutAll: Bool, accountID: UUID
    ) async throws -> (undecided: UndecidedDevices, decisions: [BareJID: DeviceDecisions]) {
        var seen: Set<BareJID> = []
        let owners = jids.filter { seen.insert($0).inserted }
        let ownJID = accountJIDString(for: accountID).flatMap { BareJID.parse($0) }
        let others = owners.filter { $0 != ownJID }
        let decisions = try await deviceDecisions(of: owners, optional: others.isEmpty ? nil : ownJID, accountID: accountID)
        // In a chat with oneself the account is the contact.
        let readers = others.isEmpty ? owners : others
        let contacts = readers.compactMap { decisions[$0] }
        let hasApprovedDevice = contacts.contains { !$0.approved.isEmpty }
        let undecided = asksAboutAll || !hasApprovedDevice ? owners.flatMap { decisions[$0]?.undecided ?? [] } : []
        let keys = await publishedKeys(of: undecided, accountID: accountID)
        let devices = try undecided.compactMap { device -> OMEMODeviceInfo? in
            guard device.fingerprint.isEmpty else { return device }
            switch keys[device.id] {
            case let .success(fingerprint?): return device.withFingerprint(fingerprint)
            case .success(nil): return nil
            case .failure, nil:
                guard let owner = BareJID.parse(device.peerJID), owner != ownJID else { return nil }
                throw ChatService.ChatServiceError.omemoDeviceListUnavailable(conversationJID: owner)
            }
        }
        let toDecide = UndecidedDevices(
            devices: devices,
            hasApprovedDevice: hasApprovedDevice,
            isFirstDecision: contacts.allSatisfy { $0.approved.isEmpty && $0.refused.isEmpty },
            readerJIDs: Set(readers.map(\.description))
        )
        return (toDecide, decisions)
    }

    /// The decisions about each of `owners`' devices. Throws `omemoDeviceListUnavailable` when lists cannot be read, except
    /// for `optional`'s, whose devices then count as none.
    private func deviceDecisions(
        of owners: [BareJID], optional: BareJID?, accountID: UUID
    ) async throws -> [BareJID: DeviceDecisions] {
        try await withThrowingTaskGroup(of: (BareJID, DeviceDecisions).self) { group in
            for owner in owners {
                group.addTask {
                    do {
                        return try await (owner, self.deviceDecisions(of: owner, accountID: accountID))
                    } catch {
                        guard owner == optional else { throw ChatService.ChatServiceError.omemoDeviceListUnavailable(conversationJID: owner) }
                        return (owner, DeviceDecisions())
                    }
                }
            }
            var decisions: [BareJID: DeviceDecisions] = [:]
            for try await (owner, decided) in group {
                decisions[owner] = decided
            }
            return decisions
        }
    }

    // MARK: - Keys

    /// How many keys are looked up at a time, as sends cap their bundle reads.
    private static let keyLookupCap = 64

    /// `devices`, those without a fingerprint with that of the key they publish. One whose key cannot be read, or that
    /// publishes no usable one, stays without. Nothing is stored.
    public func lookingUpKeys(of devices: [OMEMODeviceInfo], accountID: UUID) async -> [OMEMODeviceInfo] {
        let keys = await publishedKeys(of: devices, accountID: accountID)
        return devices.map { device in
            if case let .success(fingerprint?) = keys[device.id] { device.withFingerprint(fingerprint) } else { device }
        }
    }

    /// The fingerprint each of `devices` without one publishes, by the device's `id`: nil without a usable key, and a
    /// failure when it could not be read. Read from the lists as last fetched, so fetch these first.
    private func publishedKeys(of devices: [OMEMODeviceInfo], accountID: UUID) async -> [OMEMODeviceInfo.ID: Result<String?, any Error>] {
        let unknown = devices.filter(\.fingerprint.isEmpty)
        guard !unknown.isEmpty, let module = await accountService?.connectedClient(for: accountID)?.module(ofType: OMEMOModule.self) else { return [:] }
        var keys: [OMEMODeviceInfo.ID: Result<String?, any Error>] = [:]
        for start in stride(from: 0, to: unknown.count, by: Self.keyLookupCap) {
            await withTaskGroup(of: (OMEMODeviceInfo.ID, Result<String?, any Error>).self) { group in
                for device in unknown[start ..< min(start + Self.keyLookupCap, unknown.count)] {
                    guard let jid = BareJID.parse(device.peerJID) else { continue }
                    group.addTask {
                        do {
                            return try await (device.id, .success(module.publishedFingerprint(of: jid, deviceID: device.deviceID)))
                        } catch {
                            log.debug("The key of OMEMO device \(device.deviceID) of \(jid) could not be read: \(error)")
                            return (device.id, .failure(error))
                        }
                    }
                }
                for await (id, key) in group {
                    keys[id] = key
                }
            }
        }
        return keys
    }
}
