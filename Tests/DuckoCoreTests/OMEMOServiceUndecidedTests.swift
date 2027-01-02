import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let peer = PeerListing.peer
private let own = BareJID.parse(testJIDString)!
private let otherKey = omemoFingerprint(of: [UInt8](repeating: 0xBB, count: 32), format: .omemo2)

/// The rule for which devices are approved, with Trust On First Use off unless a test says otherwise.
@MainActor
struct OMEMOServiceUndecidedTests {
    /// Runs `body` on an account whose peer lists `listing`.
    private func withListing(
        _ listing: [UInt32]?, otherOwnDevices: [UInt32] = [], trustOnFirstUse: Bool = false, _ body: (PeerListing) async throws -> Void
    ) async throws {
        let harness = try await PeerListing.connect(listing: listing, otherOwnDevices: otherOwnDevices, trustOnFirstUse: trustOnFirstUse)
        try await body(harness)
        await harness.disconnect()
    }

    private func store(
        _ level: OMEMOTrustLevel, fingerprint: String, deviceID: UInt32 = 1, of owner: BareJID = peer, in harness: PeerListing
    ) async throws {
        try await harness.store.saveTrust(OMEMOTrust(
            accountJID: testJIDString, peerJID: owner.description, deviceID: deviceID, fingerprint: fingerprint, trustLevel: level
        ))
    }

    /// The listed devices of `owner` as `approved`, `undecided` and `refused` lists of ids.
    private func decisions(of owner: BareJID = peer, in harness: PeerListing) async throws -> String {
        let decisions = try await harness.service.deviceDecisions(of: owner, accountID: harness.accountID)
        return [("approved", decisions.approved), ("undecided", decisions.undecided), ("refused", decisions.refused)]
            .map { "\($0.0) \($0.1.map(\.deviceID))" }.joined(separator: ", ")
    }

    private func undecided(of jids: [BareJID] = [peer], in harness: PeerListing) async throws -> UndecidedDevices {
        try await harness.service.undecidedDevices(of: jids, accountID: harness.accountID)
    }

    /// Whether a message of `owner`'s device under `deviceID` counts as from a trusted one.
    private func isTrusted(_ deviceID: UInt32 = 1, of owner: BareJID = peer, in harness: PeerListing) async -> Bool {
        await harness.service.isTrustedForEncryption(jid: owner, deviceID: deviceID, accountID: harness.accountID)
    }

    private func bundleRequests(in harness: PeerListing) async -> Int {
        await harness.server.transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            .count { $0.contains(XMPPNamespaces.omemoBundles) && $0.contains("<items") && $0.contains("to=\"\(peer)\"") }
    }

    // MARK: - Contact

    @Test func `A contact's devices are sorted by the user's decisions, without reading a key`() async throws {
        try await withListing([1, 2, 3, 4]) { harness in
            let keys = try (1 ... 3).map { try harness.server.fingerprint(of: $0, ownedBy: peer.description) }
            try await store(.trusted, fingerprint: keys[0], deviceID: 1, in: harness)
            try await store(.verified, fingerprint: keys[1], deviceID: 2, in: harness)
            try await store(.untrusted, fingerprint: keys[2], deviceID: 3, in: harness)

            #expect(try await decisions(in: harness) == "approved [1, 2], undecided [4], refused [3]")
            #expect(await bundleRequests(in: harness) == 0)
            let resolution = await harness.service.shouldEncrypt(jid: peer, accountID: harness.accountID, conversationEncryptionEnabled: true)
            guard case let .proceed(trusted, undecided) = resolution else { Issue.record("Expected to proceed, got \(resolution)"); return }
            #expect(trusted == [1, 2])
            #expect(undecided.map(\.deviceID) == [4])
        }
    }

    @Test func `A contact with no approved device resolves to its undecided ones`() async throws {
        try await withListing([1, 2]) { harness in
            try await store(.untrusted, fingerprint: "", deviceID: 2, in: harness)

            let resolution = await harness.service.shouldEncrypt(jid: peer, accountID: harness.accountID, conversationEncryptionEnabled: true)

            guard case let .noTrustedDevicesForPeer(undecided) = resolution else { Issue.record("Expected none trusted, got \(resolution)"); return }
            #expect(undecided.map(\.deviceID) == [1])
        }
    }

    @Test func `An undecided device comes with the key it publishes, which is not stored, and an approval pins that key`() async throws {
        try await withListing([1]) { harness in
            let published = try harness.server.fingerprint(of: 1, ownedBy: peer.description)

            let undecided = try await undecided(in: harness)

            #expect(undecided.devices.map(\.id) == ["\(peer)-1"])
            #expect(undecided.devices.map(\.fingerprint) == [published])
            #expect(!undecided.hasApprovedDevice)
            #expect(undecided.isFirstDecision)
            #expect(try await harness.store.loadAllDevices(for: peer.description, accountJID: testJIDString).map(\.fingerprint) == [""])

            try await harness.service.trustDevice(accountID: harness.accountID, peerJID: peer.description, deviceID: 1, fingerprint: published)
            #expect(try await decisions(in: harness) == "approved [1], undecided [], refused []")
            #expect(harness.service.trustGuard(forAccountJID: testJIDString).heldFingerprint(peer: peer, deviceID: 1) == published)
        }
    }

    /// The key changed on the server after the user saw it, and a session took the new one up.
    @Test func `An approval of a key another one is held for by now is refused`() async throws {
        try await withListing([1]) { harness in
            let shown = try #require(try await undecided(in: harness).devices.first?.fingerprint)
            _ = harness.service.trustGuard(forAccountJID: testJIDString)
                .admitSession(with: OMEMODeviceKey(jid: peer, deviceID: 1), fingerprint: otherKey)

            let error = await #expect(throws: OMEMOServiceError.self) {
                try await harness.service.trustDevice(accountID: harness.accountID, peerJID: peer.description, deviceID: 1, fingerprint: shown)
            }

            if case .identityKeyMismatch? = error {} else { Issue.record("Expected a mismatch, got \(String(describing: error))") }
            #expect(try await decisions(in: harness) == "approved [], undecided [1], refused []")
        }
    }

    @Test(arguments: [OMEMOTrustLevel.trusted, .untrusted])
    func `A new device beside a decided one is no first decision`(level: OMEMOTrustLevel) async throws {
        try await withListing([1, 2]) { harness in
            try await store(level, fingerprint: harness.server.fingerprint(of: 1, ownedBy: peer.description), in: harness)

            let undecided = try await undecided(in: harness)

            #expect(undecided.devices.map(\.deviceID) == [2])
            #expect(undecided.hasApprovedDevice == (level == .trusted))
            #expect(!undecided.isFirstDecision)
            #expect(undecided.readerJIDs == [peer.description])
        }
    }

    @Test func `A refused device is not asked about`() async throws {
        try await withListing([1]) { harness in
            try await store(.untrusted, fingerprint: "", in: harness)

            let undecided = try await undecided(in: harness)

            #expect(undecided.devices.isEmpty)
            #expect(!undecided.hasApprovedDevice)
        }
    }

    // MARK: - Grants Without a Key

    @Test(arguments: [OMEMOTrustLevel.trusted, .verified])
    func `A grant without a fingerprint counts as undecided, also once a session filled the key in`(level: OMEMOTrustLevel) async throws {
        try await withListing([1]) { harness in
            try await store(level, fingerprint: "", in: harness)
            #expect(try await decisions(in: harness) == "approved [], undecided [1], refused []")
            #expect(await !isTrusted(in: harness))
            let published = try harness.server.fingerprint(of: 1, ownedBy: peer.description)
            // The key exchange of a message the device sent.
            _ = harness.service.trustGuard(forAccountJID: testJIDString)
                .admitSession(with: OMEMODeviceKey(jid: peer, deviceID: 1), fingerprint: published)
            #expect(try await decisions(in: harness) == "approved [], undecided [1], refused []")
            _ = try await harness.store.fillTrustFingerprint(accountJID: testJIDString, peerJID: peer.description, deviceID: 1, fingerprint: published)

            #expect(try await decisions(in: harness) == "approved [], undecided [1], refused []")
            #expect(await !isTrusted(in: harness))
        }
    }

    @Test func `A device whose row could not be inserted is undecided`() async throws {
        try await withListing([1]) { harness in
            await harness.store.setFailing(.insertTrustIfAbsent)

            let undecided = try await undecided(in: harness)

            #expect(try await decisions(in: harness) == "approved [], undecided [1], refused []")
            #expect(undecided.devices.map(\.deviceID) == [1])
        }
    }

    // MARK: - Another Process

    /// The app holds the device's old key. `ducko` resets the sessions, stores the changed key as untrusted, and the user
    /// approves it there. The app may read the row between the two.
    @Test(arguments: [true, false])
    func `A grant another process made for another key than the held one leaves the held key undecided`(readsRefusal: Bool) async throws {
        try await withListing([1]) { harness in
            let held = try harness.server.fingerprint(of: 1, ownedBy: peer.description)
            try await harness.service.trustDevice(accountID: harness.accountID, peerJID: peer.description, deviceID: 1, fingerprint: held)
            let other = harness.otherProcess()
            try await store(.untrusted, fingerprint: otherKey, in: harness)
            if readsRefusal {
                #expect(try await decisions(in: harness) == "approved [], undecided [], refused [1]")
            }

            try await other.trustDevice(accountID: harness.accountID, peerJID: peer.description, deviceID: 1, fingerprint: otherKey)

            #expect(try await decisions(in: harness) == "approved [], undecided [1], refused []")
            #expect(await !isTrusted(in: harness))
            #expect(try await undecided(in: harness).devices.map(\.fingerprint) == [held])
            #expect(try await other.deviceDecisions(of: peer, accountID: harness.accountID).approved.map(\.deviceID) == [1])

            try await harness.service.trustDevice(accountID: harness.accountID, peerJID: peer.description, deviceID: 1, fingerprint: held)
            #expect(try await decisions(in: harness) == "approved [1], undecided [], refused []")
        }
    }

    /// Trust On First Use does not lift what the trust guard refuses, or the send would fail as a whole.
    @Test(arguments: [true, false])
    func `With Trust On First Use, a held key another process replaced counts as approved unless the guard refuses the device`(
        readsRefusal: Bool
    ) async throws {
        try await withListing([1], trustOnFirstUse: true) { harness in
            let held = try harness.server.fingerprint(of: 1, ownedBy: peer.description)
            try await harness.service.trustDevice(accountID: harness.accountID, peerJID: peer.description, deviceID: 1, fingerprint: held)
            if readsRefusal {
                try await store(.untrusted, fingerprint: otherKey, in: harness)
                _ = try await decisions(in: harness)
            }
            try await store(.trusted, fingerprint: otherKey, in: harness)

            #expect(await isTrusted(in: harness) == !readsRefusal)
            #expect(try await decisions(in: harness) == (readsRefusal ? "approved [], undecided [1], refused []" : "approved [1], undecided [], refused []"))
        }
    }

    @Test(arguments: [true, false])
    func `A distrust that could not be saved stands, also over a grant of another key`(grantsAnotherKey: Bool) async throws {
        try await withListing([1]) { harness in
            let held = try harness.server.fingerprint(of: 1, ownedBy: peer.description)
            try await harness.service.trustDevice(accountID: harness.accountID, peerJID: peer.description, deviceID: 1, fingerprint: held)
            await harness.store.setFailing(.markUntrusted)
            try? await harness.service.untrustDevice(accountID: harness.accountID, peerJID: peer.description, deviceID: 1)
            if grantsAnotherKey {
                try await store(.trusted, fingerprint: otherKey, in: harness)
            }

            #expect(try await decisions(in: harness) == "approved [], undecided [], refused [1]")
            #expect(await !isTrusted(in: harness))
        }
    }

    // MARK: - Own Devices

    @Test func `This device is approved among the account's own, under its own key, and another one is undecided`() async throws {
        try await withListing([1], otherOwnDevices: [3]) { harness in
            #expect(try await decisions(of: own, in: harness) == "approved [100], undecided [3], refused []")

            let undecided = try await undecided(of: [peer, own], in: harness)

            #expect(undecided.devices.map(\.id) == ["\(peer)-1", "\(own)-3"])
            #expect(try undecided.devices.last?.fingerprint == harness.server.fingerprint(of: 3, ownedBy: testJIDString))
            // This device's own approval says nothing about the contact.
            #expect(!undecided.hasApprovedDevice)
            #expect(undecided.readerJIDs == [peer.description])
            #expect(undecided.isFirstDecision)
        }
    }

    @Test(arguments: [[], [UInt32(3)]])
    func `A chat with oneself counts this device as approved and asks about the others`(otherOwnDevices: [UInt32]) async throws {
        try await withListing([], otherOwnDevices: otherOwnDevices) { harness in
            let undecided = try await undecided(of: [own], in: harness)

            #expect(undecided.devices.map(\.deviceID) == otherOwnDevices)
            #expect(undecided.hasApprovedDevice)
            #expect(!undecided.isFirstDecision)
            #expect(await isTrusted(100, of: own, in: harness))
        }
    }

    @Test(arguments: [true, false])
    func `A message to oneself reaches this device under its own key, and never under another one published for its id`(
        publishesAnotherKey: Bool
    ) async throws {
        try await withListing([]) { harness in
            if publishesAnotherKey {
                try harness.server.replaceKey(of: 100, ownedBy: testJIDString)
            }
            let resolution = await harness.service.shouldEncrypt(jid: own, accountID: harness.accountID, conversationEncryptionEnabled: true)
            guard case let .proceed(trusted, _) = resolution else { Issue.record("Expected to proceed, got \(resolution)"); return }
            #expect(trusted == [100])

            let encrypt = {
                try await harness.service.encryptMessage(content: [], legacyBody: nil, to: own, trustedDeviceIDs: trusted, accountID: harness.accountID)
            }

            if publishesAnotherKey {
                await #expect(throws: OMEMOModuleError.changedIdentityKey) { try await encrypt() }
            } else {
                #expect(try await encrypt().omemo2Encrypted != nil)
            }
        }
    }

    @Test func `This device is untrusted while another key is held for its id`() async throws {
        try await withListing([]) { harness in
            _ = harness.service.trustGuard(forAccountJID: testJIDString)
                .prepareGrant(peer: own, deviceID: 100, fingerprint: otherKey)

            let decisions = try await decisions(of: own, in: harness)

            #expect(decisions == "approved [], undecided [], refused [100]")
        }
    }

    /// `ducko omemo untrust` takes any device id, and a message to oneself would then fail for good.
    @Test func `A distrust of this device does not outlast the next send`() async throws {
        try await withListing([]) { harness in
            try await harness.service.untrustDevice(accountID: harness.accountID, peerJID: testJIDString, deviceID: 100)

            #expect(try await decisions(of: own, in: harness) == "approved [100], undecided [], refused []")
            #expect(!harness.service.trustGuard(forAccountJID: testJIDString).refuses(peer: own, deviceID: 100))
        }
    }

    @Test func `A contact's device with this device's id is like any other of theirs`() async throws {
        try await withListing([100]) { harness in
            let undecided = try await undecided(in: harness)

            #expect(try await decisions(in: harness) == "approved [], undecided [100], refused []")
            #expect(try undecided.devices.map(\.fingerprint) == [harness.server.fingerprint(of: 100, ownedBy: peer.description)])
        }
    }

    // MARK: - Unlisted Devices

    @Test(arguments: [(OMEMOTrustLevel?.none, false), (.trusted, true), (.untrusted, false)])
    func `A device on no list counts by the same rule for a message it sent`(level: OMEMOTrustLevel?, isApproved: Bool) async throws {
        try await withListing([1]) { harness in
            if let level {
                try await store(level, fingerprint: otherKey, deviceID: 9, in: harness)
            }

            #expect(await isTrusted(9, in: harness) == isApproved)
        }
    }

    @Test func `Decisions count without a connection, in what is shown too`() async throws {
        let harness = try await PeerListing.connect(listing: [1, 2, 3], trustOnFirstUse: false)
        try await store(.verified, fingerprint: otherKey, deviceID: 1, in: harness)
        try await store(.trusted, fingerprint: "", deviceID: 2, in: harness)
        await harness.disconnect()

        let (devices, isListed) = await harness.service.deviceInfoListing(for: peer.description, accountID: harness.accountID, lookingUpKeys: true)

        #expect(!isListed)
        #expect(devices.sorted { $0.deviceID < $1.deviceID }.map(\.trustLevel) == [.verified, .undecided])
        #expect(await isTrusted(1, in: harness))
        #expect(await !isTrusted(2, in: harness))
        #expect(await isTrusted(100, of: own, in: harness))
    }

    // MARK: - Keys

    @Test(arguments: [OMEMOServerFixture.BundleAnswer.missing, .withoutPreKeys])
    func `A device without a usable key is not asked about, as it can receive nothing`(answer: OMEMOServerFixture.BundleAnswer) async throws {
        try await withListing([1, 2]) { harness in
            harness.server.setBundle(answer, of: 1, ownedBy: peer.description)

            let undecided = try await undecided(in: harness)

            #expect(undecided.devices.map(\.deviceID) == [2])
        }
    }

    @Test func `A contact's key that cannot be read fails, and one of the account's own is left out`() async throws {
        try await withListing([1], otherOwnDevices: [3, 4]) { harness in
            harness.server.setBundle(.unreadable, of: 3, ownedBy: testJIDString)
            let undecided = try await undecided(of: [peer, own], in: harness)
            #expect(undecided.devices.map(\.deviceID) == [1, 4])

            harness.server.setBundle(.unreadable, of: 1, ownedBy: peer.description)
            let error = await #expect(throws: ChatService.ChatServiceError.self) { _ = try await self.undecided(of: [peer, own], in: harness) }
            if case .omemoDeviceListUnavailable(peer)? = error {} else { Issue.record("Expected an unreadable list, got \(String(describing: error))") }
        }
    }

    @Test func `A contact's list that cannot be read fails, and the account's own counts as none`() async throws {
        try await withListing([1]) { harness in
            // The own list was read at sign-in, so the module is made to read it again once that has ended.
            let module = try #require(await harness.accounts.connectedClient(for: harness.accountID)?.module(ofType: OMEMOModule.self))
            await module.awaitSetupAttempt()
            module.state.withLock { $0.deviceLists = [:] }
            try harness.server.setDevices(nil, of: testJIDString)
            #expect(try await undecided(of: [peer, own], in: harness).devices.map(\.deviceID) == [1])
            await #expect(throws: ChatService.ChatServiceError.self) { _ = try await undecided(of: [own], in: harness) }
        }
        try await withListing(nil) { harness in
            await #expect(throws: ChatService.ChatServiceError.self) { _ = try await undecided(in: harness) }
        }
    }

    @Test func `No more than 64 keys are looked up at a time, over all addresses`() async throws {
        try await withListing(Array(1 ... 50)) { harness in
            let member = try #require(BareJID.parse("carol@example.com"))
            try harness.server.setDevices(Array(1 ... 50), of: member.description)
            let transport = harness.server.transport
            await transport.blockSends { $0.contains(XMPPNamespaces.omemoBundles) && $0.contains("<items") }
            let service = harness.service
            let accountID = harness.accountID
            let lookup = Task { try await service.undecidedDevices(of: [peer, member], accountID: accountID) }
            try await eventually { await transport.blockedSendCount == 64 }
            await leaveTimeForUnwantedWork()
            #expect(await transport.blockedSendCount == 64)

            await transport.releaseBlockedSends()

            #expect(try await lookup.value.devices.map(\.deviceID) == Array(1 ... 50) + Array(1 ... 50))
        }
    }

    @Test func `A list that looks up keys shows those of every listed device, and none for one that cannot be read`() async throws {
        try await withListing([1, 2, 3]) { harness in
            try await store(.untrusted, fingerprint: "", deviceID: 2, in: harness)
            harness.server.setBundle(.unreadable, of: 3, ownedBy: peer.description)
            let keys = try [1, 2].map { try harness.server.fingerprint(of: $0, ownedBy: peer.description) }

            let plain = await harness.service.deviceInfoListing(for: peer.description, accountID: harness.accountID)
            #expect(await bundleRequests(in: harness) == 0)
            let listing = await harness.service.deviceInfoListing(for: peer.description, accountID: harness.accountID, lookingUpKeys: true)

            #expect(plain.devices.map(\.fingerprint) == ["", "", ""])
            #expect(listing.devices.map(\.fingerprint) == keys + [""])
            #expect(listing.devices.map(\.trustLevel) == [.undecided, .untrusted, .undecided])
        }
    }

    @Test func `Devices are grouped by owner, owners and devices in the order they come in`() {
        let devices = [("carol", 3), ("bob", 2), ("carol", 1), ("bob", 5)].map { owner, deviceID in
            OMEMODeviceInfo(peerJID: owner, deviceID: deviceID, fingerprint: "", trustLevel: .undecided, versions: [])
        }

        let groups = devices.groupedByOwner()

        #expect(groups.map(\.jid) == ["carol", "bob"])
        #expect(groups.map { $0.devices.map(\.deviceID) } == [[3, 1], [2, 5]])
    }

    // MARK: - Trust On First Use

    @Test func `With Trust On First Use an undecided device is approved, asked about by no one, and still shown as undecided`() async throws {
        try await withListing([1, 2], otherOwnDevices: [3], trustOnFirstUse: true) { harness in
            try await store(.untrusted, fingerprint: "", deviceID: 2, in: harness)

            #expect(try await decisions(in: harness) == "approved [1], undecided [], refused [2]")
            let undecided = try await undecided(of: [peer, own], in: harness)
            #expect(undecided.devices.isEmpty)
            #expect(undecided.hasApprovedDevice)
            #expect(await harness.service.deviceInfoList(for: peer.description, accountID: harness.accountID).map(\.trustLevel) == [.undecided, .untrusted])
        }
    }

    // MARK: - Stored Decisions

    @Test func `Each stored decision is announced once with whether the device is approved, and one that fails is not`() async throws {
        try await withListing([1]) { harness in
            var decisions: [String] = []
            let accountID = harness.accountID
            harness.service.onTrustDecision = { account, jid, deviceID, isApproved in
                decisions.append("\(account == accountID) \(jid) \(deviceID) \(isApproved)")
            }
            let key = try harness.server.fingerprint(of: 1, ownedBy: peer.description)

            try await harness.service.trustDevice(accountID: accountID, peerJID: peer.description, deviceID: 1, fingerprint: key)
            try await harness.service.verifyDevice(accountID: accountID, peerJID: "Peer@Example.com", deviceID: 1, fingerprint: key)
            try await harness.service.untrustDevice(accountID: accountID, peerJID: peer.description, deviceID: 1)
            await harness.store.setFailing(.saveTrust)
            try? await harness.service.trustDevice(accountID: accountID, peerJID: peer.description, deviceID: 1, fingerprint: key)

            #expect(decisions == ["true \(peer) 1 true", "true \(peer) 1 true", "true \(peer) 1 false"])
        }
    }

    /// The store write of the grant waits while the user refuses the device.
    @Test func `A grant overtaken by a distrust is announced as not approved`() async throws {
        try await withListing([1]) { harness in
            var approvals: [Bool] = []
            harness.service.onTrustDecision = { _, _, _, isApproved in approvals.append(isApproved) }
            let service = harness.service
            let accountID = harness.accountID
            await harness.store.setBeforeTrustWrite { @MainActor in
                try? await service.untrustDevice(accountID: accountID, peerJID: peer.description, deviceID: 1)
            }

            try await service.trustDevice(
                accountID: accountID, peerJID: peer.description, deviceID: 1, fingerprint: harness.server.fingerprint(of: 1, ownedBy: peer.description)
            )

            #expect(approvals == [false, false])
        }
    }
}
