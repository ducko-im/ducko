import DuckoTestSupport
import Foundation
import struct os.OSAllocatedUnfairLock
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let accountJID = BareJID(localPart: "alice", domainPart: "example.com")!

private func storedPreKeys(_ ids: some Sequence<UInt32>, isUsed: Bool = false) -> [OMEMOStoredPreKey] {
    ids.map { OMEMOStoredPreKey(accountJID: accountJID.description, keyID: $0, keyData: Data(repeating: 0xD4, count: 32), isUsed: isUsed) }
}

/// Records the IQs a module driven without a client sends, answering each with an empty result.
private final class IQRecorder: Sendable {
    private let sent = OSAllocatedUnfairLock<[DuckoXMPP.XMLElement]>(initialState: [])

    var context: ModuleContext {
        ModuleContext(
            sendStanza: { _, onAccepted in onAccepted?() },
            sendIQ: { [sent] iq, _ in
                sent.withLock { $0.append(iq.element) }
                return nil
            },
            emitEvent: { _ in },
            generateID: { "id" },
            connectedJID: { FullJID.parse("alice@example.com/res") },
            domain: "example.com"
        )
    }

    var iqs: [String] {
        sent.withLock { $0.map(\.xmlString) }
    }
}

extension OMEMOServiceTests {
    @MainActor
    struct PreKeyMaintenance {
        private let store = MockOMEMOStore()
        private let service: OMEMOService

        init() {
            self.service = OMEMOService(omemoStore: store)
        }

        private func seedStoredIdentity(preKeyIDs: [UInt32]) async {
            await store.seedFromIdentityData(makeIdentityData(preKeyIDs: preKeyIDs), accountJID: accountJID.description)
        }

        @Test func `marks consumed pre-keys as used`() async throws {
            await seedStoredIdentity(preKeyIDs: [1, 2, 3])

            await service.maintainPreKeys(accountJID: accountJID.description, module: StubPreKeyModule(identity: nil, consumed: [1, 3]))

            let preKeys = try await store.loadPreKeys(for: accountJID.description)
            #expect(Set(preKeys.filter(\.isUsed).map(\.keyID)) == [1, 3])
            #expect(Set(preKeys.filter { !$0.isUsed }.map(\.keyID)) == [2])
            let usedKeysErased = preKeys.filter(\.isUsed).allSatisfy(\.keyData.isEmpty)
            #expect(usedKeysErased)
        }

        @Test func `A key exchange's pre-key is recorded as used and the pre-keys are topped up past every id in use`() async throws {
            await seedStoredIdentity(preKeyIDs: Array(1 ... 5))
            await store.seedPreKeys(storedPreKeys([40], isUsed: true))
            let module = StubPreKeyModule(identity: makeIdentityData(preKeyIDs: [1, 2, 3, 4, 5, 60]))

            await service.maintainPreKeys(accountJID: accountJID.description, module: module, consumedPreKeyIDs: [2])

            let preKeys = try await store.loadPreKeys(for: accountJID.description)
            #expect(preKeys.first { $0.keyID == 2 }?.isUsed == true)
            let added = try #require(module.added.first)
            #expect(added.count == OMEMOPreKeyManager.targetPreKeyCount - 4)
            #expect(added.min() == 61)
            #expect(preKeys.count { !$0.isUsed } == OMEMOPreKeyManager.targetPreKeyCount)
            #expect(module.publishAttempts == 1)
        }

        @Test func `A failed publish is tried again at the next run, with nothing new used up`() async {
            await seedStoredIdentity(preKeyIDs: Array(1 ... 30))
            let module = StubPreKeyModule(identity: makeIdentityData(preKeyIDs: Array(1 ... 30)))
            module.setPublishFails(true)
            await service.maintainPreKeys(accountJID: accountJID.description, module: module)
            #expect(module.publishAttempts == 1)

            module.setPublishFails(false)
            await service.maintainPreKeys(accountJID: accountJID.description, module: module)

            #expect(module.publishAttempts == 2)
            #expect(!module.bundleNeedsPublish)
        }

        @Test func `A device whose identity is not stored yet is left to first-time persistence`() async {
            let module = StubPreKeyModule(identity: makeIdentityData(preKeyIDs: [1]))

            await service.maintainPreKeys(accountJID: accountJID.description, module: module)

            #expect(await store.savePreKeysCalls == 0)
            #expect(module.added.isEmpty)
            #expect(module.publishAttempts == 0)
        }

        @Test func `Pre-keys used up elsewhere are retired from the module, and its own used ones are not`() async throws {
            await seedStoredIdentity(preKeyIDs: Array(1 ... 30))
            try await store.consumePreKey(id: 5, accountJID: accountJID.description)
            let module = StubPreKeyModule(identity: makeIdentityData(preKeyIDs: Array(1 ... 30)), consumed: [9])

            await service.maintainPreKeys(accountJID: accountJID.description, module: module, consumedPreKeyIDs: [12])

            #expect(module.retired == [5, 12])
            #expect(module.publishAttempts == 1)
        }

        /// An earlier module can take up a pre-key after this module was built, recording it only in the trust guard.
        @Test func `Pre-keys the trust guard recorded as used are retired from the module`() async throws {
            await seedStoredIdentity(preKeyIDs: Array(1 ... 30))
            _ = try service.trustGuard(forAccountJID: accountJID.description).admitKeyExchange(
                from: OMEMODeviceKey(jid: #require(BareJID(localPart: "peer", domainPart: "example.com")), deviceID: 1), offering: omemoFingerprint(of: Array(repeating: 0xAB, count: 32), format: .omemo2),
                standIn: .none, preKey: OMEMOTrustGuard.PreKeyUse(id: 7, ownDeviceID: makeIdentityData().deviceID, isUsedByThisModule: false)
            )
            let module = StubPreKeyModule(identity: makeIdentityData(preKeyIDs: Array(1 ... 30)))

            await service.maintainPreKeys(accountJID: accountJID.description, module: module)

            #expect(module.retired.contains(7))
        }

        @Test func `Pre-keys that could not be stored are not handed out, and the next run tops up again`() async throws {
            await seedStoredIdentity(preKeyIDs: [1])
            let module = StubPreKeyModule(identity: makeIdentityData(preKeyIDs: [1]))
            await store.setFailing(.savePreKeys)

            await service.maintainPreKeys(accountJID: accountJID.description, module: module)
            #expect(module.added.isEmpty)

            await store.setFailing(.savePreKeys, false)
            await service.maintainPreKeys(accountJID: accountJID.description, module: module)

            #expect(module.added.count == 1)
            #expect(try await store.loadPreKeys(for: accountJID.description).count { !$0.isUsed } == OMEMOPreKeyManager.targetPreKeyCount)
        }
    }

    /// The app and the CLI can rotate the signed pre-key of one profile, so each run takes up what the store holds.
    @MainActor
    struct SignedPreKeyRotation {
        /// Which signed pre-keys a module holds, and which it holds after a run over the stored keys.
        struct Reconcile: Sendable, CustomTestStringConvertible {
            let held: (current: UInt32, retained: [UInt32])
            let stored: [(keyID: UInt32, ageInDays: Double)]
            let installed: (current: UInt32, retained: [UInt32])
            let testDescription: String
        }

        private let store = MockOMEMOStore()
        private let service: OMEMOService

        init() {
            self.service = OMEMOService(omemoStore: store)
        }

        private func seedStoredIdentity(signedPreKeys: [(keyID: UInt32, ageInDays: Double)]) async {
            await Self.seedStoredIdentity(in: store, signedPreKeys: signedPreKeys)
        }

        private static func seedStoredIdentity(in store: MockOMEMOStore, signedPreKeys: [(keyID: UInt32, ageInDays: Double)]) async {
            await store.seedIdentity(OMEMOStoredIdentity(
                accountJID: accountJID.description, deviceID: 4242, identityKeyData: Data(repeating: 0xA1, count: 32), registrationID: 0
            ))
            await store.seedPreKeys(storedPreKeys(1 ... 30))
            for (keyID, ageInDays) in signedPreKeys {
                await store.seedSignedPreKey(OMEMOStoredSignedPreKey(
                    accountJID: accountJID.description, keyID: keyID, keyData: Data(repeating: 0xB2, count: 32),
                    signature: Data(repeating: 0xC3, count: 64), timestamp: Date(timeIntervalSinceNow: -ageInDays * 86400)
                ))
            }
        }

        @Test(arguments: [(8.0, true), (1.0, false)])
        func `A signed pre-key seven days old is replaced, and the replaced key is still taken`(ageInDays: Double, rotates: Bool) async throws {
            await seedStoredIdentity(signedPreKeys: [(7, ageInDays)])
            let module = StubPreKeyModule(identity: makeIdentityData(preKeyIDs: Array(1 ... 30)))

            await service.maintainPreKeys(accountJID: accountJID.description, module: module)

            let stored = try await store.loadSignedPreKeys(for: accountJID.description)
            let identity = try #require(module.ownIdentityData)
            #expect((identity.signedPreKeyID != 7) == rotates)
            #expect(stored.map(\.keyID) == (rotates ? [identity.signedPreKeyID, 7] : [7]))
            #expect(stored.first?.keyData == Data(identity.signedPreKeyRaw))
            #expect(identity.retainedSignedPreKeys.map(\.keyID) == (rotates ? [7] : []))
        }

        @Test func `A rotation deletes the keys older than the one it replaces, and the module no longer holds them`() async throws {
            await seedStoredIdentity(signedPreKeys: [(9, 8), (7, 16)])
            let module = StubPreKeyModule(identity: makeIdentityData(preKeyIDs: Array(1 ... 30), signedPreKeyID: 9, retainedSignedPreKeyIDs: [7]))

            await service.maintainPreKeys(accountJID: accountJID.description, module: module)

            let identity = try #require(module.ownIdentityData)
            #expect(identity.signedPreKeyID != 9)
            #expect(try await store.loadSignedPreKeys(for: accountJID.description).map(\.keyID) == [identity.signedPreKeyID, 9])
            #expect(identity.retainedSignedPreKeys.map(\.keyID) == [9])
        }

        /// Each draw falls past 2^31 - 1 half the time when the whole 32-bit range is drawn from.
        @Test func `A new signed pre-key's id is a positive integer up to 2^31 - 1`() async throws {
            for _ in 0 ..< 32 {
                let store = MockOMEMOStore()
                let service = OMEMOService(omemoStore: store)
                await Self.seedStoredIdentity(in: store, signedPreKeys: [(7, 8)])
                let module = StubPreKeyModule(identity: makeIdentityData(preKeyIDs: Array(1 ... 30)))

                await service.maintainPreKeys(accountJID: accountJID.description, module: module)

                let keyID = try #require(module.ownIdentityData?.signedPreKeyID)
                #expect(keyID != 7)
                #expect((1 ... UInt32(Int32.max)).contains(keyID))
            }
        }

        @Test(arguments: [
            Reconcile(
                held: (7, []), stored: [(9, 8), (7, 9)], installed: (9, [7]),
                testDescription: "another process rotated"
            ),
            Reconcile(
                held: (9, [7]), stored: [(9, 8), (8, 8.5), (7, 16)], installed: (9, [8, 7]),
                testDescription: "the module holds the newest key but not one stored beside it"
            )
        ])
        func `A module holding other signed pre-keys than the store takes up the stored ones instead of rotating`(_ reconcile: Reconcile) async throws {
            await seedStoredIdentity(signedPreKeys: reconcile.stored)
            let module = StubPreKeyModule(identity: makeIdentityData(
                preKeyIDs: Array(1 ... 30), signedPreKeyID: reconcile.held.current, retainedSignedPreKeyIDs: reconcile.held.retained
            ))

            await service.maintainPreKeys(accountJID: accountJID.description, module: module)

            let identity = try #require(module.ownIdentityData)
            #expect(identity.signedPreKeyID == reconcile.installed.current)
            #expect(identity.retainedSignedPreKeys.map(\.keyID) == reconcile.installed.retained)
            #expect(try await store.loadSignedPreKeys(for: accountJID.description).map(\.keyID) == reconcile.stored.map(\.keyID))
        }

        @Test func `Two processes rotating from the same key at once keep both new keys and the replaced one`() async throws {
            await seedStoredIdentity(signedPreKeys: [(7, 8)])
            let arrived = AsyncSemaphore()
            let release = AsyncSemaphore()
            await store.setBeforeSignedPreKeySave {
                await arrived.signal()
                await release.wait()
            }
            let other = OMEMOService(omemoStore: store)
            let modules = [StubPreKeyModule(identity: makeIdentityData(preKeyIDs: Array(1 ... 30))), StubPreKeyModule(identity: makeIdentityData(preKeyIDs: Array(1 ... 30)))]

            async let first: Void = service.maintainPreKeys(accountJID: accountJID.description, module: modules[0])
            async let second: Void = other.maintainPreKeys(accountJID: accountJID.description, module: modules[1])
            // Both have loaded the key they replace before either saves its new one.
            let bothArrived = try await boundedOutcome(timeout: .seconds(5)) {
                await arrived.wait()
                await arrived.wait()
            }
            await release.signal()
            await release.signal()
            _ = await (first, second)

            #expect(bothArrived != nil)
            let newKeyIDs = modules.compactMap(\.ownIdentityData?.signedPreKeyID)
            #expect(Set(newKeyIDs).count == 2)
            #expect(try await Set(store.loadSignedPreKeys(for: accountJID.description).map(\.keyID)) == Set(newKeyIDs + [7]))
        }

        @Test func `A signed pre-key missing from the store is stored from the module`() async throws {
            await seedStoredIdentity(signedPreKeys: [])
            let module = StubPreKeyModule(identity: makeIdentityData(preKeyIDs: Array(1 ... 30)))

            await service.maintainPreKeys(accountJID: accountJID.description, module: module)

            let stored = try await store.loadSignedPreKeys(for: accountJID.description)
            #expect(stored.map(\.keyID) == [7])
            #expect(stored.first?.keyData == Data(makeIdentityData().signedPreKeyRaw))
            #expect(module.ownIdentityData?.signedPreKeyID == 7)
        }
    }

    @MainActor
    struct BuildModule {
        private let store = MockOMEMOStore()
        private let service: OMEMOService

        init() {
            self.service = OMEMOService(omemoStore: store)
        }

        /// A module built from the store, with its identity installed as an established session installs it.
        private func buildInstalledModule(recorder: IQRecorder, accountID: UUID = UUID()) async -> OMEMOModule {
            let pepModule = PEPModule()
            pepModule.setUp(recorder.context)
            let module = await service.buildModule(for: accountJID, accountID: accountID, pepModule: pepModule)
            module.setUp(recorder.context)
            module.handleSessionEstablished(resumed: true)
            return module
        }

        @Test(arguments: [MockOMEMOStore.FailingCall.loadIdentity, .loadPreKeys, .loadSignedPreKeys, .loadSessions, .loadAllTrust])
        func `Keys that cannot be read never make a new device`(failing: MockOMEMOStore.FailingCall) async throws {
            await store.seedFromIdentityData(makeIdentityData(preKeyIDs: [1]), accountJID: accountJID.description)
            await store.setFailing(failing)
            let recorder = IQRecorder()

            let module = await buildInstalledModule(recorder: recorder)
            try await module.handleConnect()

            #expect(module.ownIdentityData == nil)
            #expect(recorder.iqs.isEmpty)
        }

        @Test func `Stored trust rows reach the account's guard`() async throws {
            let peer = try #require(BareJID.parse("peer@example.com"))
            let pinned = Array(repeating: UInt8(0xAB), count: 32)
            for (deviceID, fingerprint, level) in [(UInt32(1), "", OMEMOTrustLevel.untrusted), (2, omemoFingerprint(of: pinned, format: .omemo2), .undecided)] {
                try await store.saveTrust(OMEMOTrust(
                    accountJID: accountJID.description, peerJID: peer.description, deviceID: deviceID, fingerprint: fingerprint, trustLevel: level
                ))
            }

            _ = await buildInstalledModule(recorder: IQRecorder())

            let trustGuard = service.trustGuard(forAccountJID: accountJID.description)
            #expect(trustGuard.admitSession(with: OMEMODeviceKey(jid: peer, deviceID: 1), fingerprint: omemoFingerprint(of: pinned, format: .omemo2)) == .untrusted)
            #expect(trustGuard.heldFingerprint(peer: peer, deviceID: 2) == omemoFingerprint(of: pinned, format: .omemo2))
        }

        @Test func `A pre-key a key exchange used in this process is left out of the built module`() async throws {
            await store.seedFromIdentityData(makeIdentityData(preKeyIDs: [1, 2]), accountJID: accountJID.description)
            let peer = try #require(BareJID(localPart: "peer", domainPart: "example.com"))
            _ = service.trustGuard(forAccountJID: accountJID.description).admitKeyExchange(
                from: OMEMODeviceKey(jid: peer, deviceID: 1), offering: omemoFingerprint(of: Array(repeating: 0xAB, count: 32), format: .omemo2), standIn: .none,
                preKey: OMEMOTrustGuard.PreKeyUse(id: 2, ownDeviceID: makeIdentityData().deviceID, isUsedByThisModule: false)
            )

            let module = await buildInstalledModule(recorder: IQRecorder())

            #expect(module.ownIdentityData?.preKeys.map(\.keyID) == [1])
        }

        @Test func `The newest stored signed pre-key is the built module's current one, and the older ones are retained`() async throws {
            await store.seedFromIdentityData(makeIdentityData(preKeyIDs: [1], signedPreKeyID: 7), accountJID: accountJID.description)
            await store.seedSignedPreKey(OMEMOStoredSignedPreKey(
                accountJID: accountJID.description, keyID: 5, keyData: Data(repeating: 0xB2, count: 32),
                signature: Data(repeating: 0xC3, count: 64), timestamp: Date(timeIntervalSinceNow: -86400)
            ))

            let module = await buildInstalledModule(recorder: IQRecorder())

            let identity = try #require(module.ownIdentityData)
            #expect(identity.signedPreKeyID == 7)
            #expect(identity.retainedSignedPreKeys.map(\.keyID) == [5])
        }

        @Test func `A new installation's module is guarded too`() async {
            let module = await buildInstalledModule(recorder: IQRecorder())

            #expect(module.state.withLock { $0.trustGuard } === service.trustGuard(forAccountJID: accountJID.description))
        }

        @Test func `A missing signed pre-key is replaced for the stored device and stored before it is published`() async throws {
            await store.seedIdentity(OMEMOStoredIdentity(
                accountJID: accountJID.description, deviceID: 4242, identityKeyData: Data(repeating: 0xA1, count: 32), registrationID: 0
            ))
            await store.seedPreKeys(storedPreKeys(1 ... 30))
            let recorder = IQRecorder()

            let module = await buildInstalledModule(recorder: recorder)
            // Armed: nothing was published yet, and the replacement is stored already.
            #expect(recorder.iqs.isEmpty)
            let signedPreKey = try #require(await store.loadSignedPreKeys(for: accountJID.description).first)
            await service.maintainPreKeys(accountJID: accountJID.description, module: module)

            #expect(module.ownIdentityData?.deviceID == 4242)
            let publish = try #require(recorder.iqs.first { $0.contains("<publish") })
            #expect(publish.contains("<publish node=\"\(XMPPNamespaces.omemoBundles)\"><item id=\"4242\">"))
            #expect(publish.contains("<spk id=\"\(signedPreKey.keyID)\">"))
            #expect(publish.contains(Base64.encode(Array(signedPreKey.signature))))
        }

        @Test func `A replacement signed pre-key that cannot be stored is never published`() async throws {
            await store.seedIdentity(OMEMOStoredIdentity(
                accountJID: accountJID.description, deviceID: 4242, identityKeyData: Data(repeating: 0xA1, count: 32), registrationID: 0
            ))
            await store.seedPreKeys(storedPreKeys(1 ... 30))
            await store.setFailing(.saveSignedPreKey)
            let recorder = IQRecorder()

            let module = await buildInstalledModule(recorder: recorder)
            try await module.handleConnect()

            #expect(module.ownIdentityData == nil)
            #expect(recorder.iqs.isEmpty)
        }

        @Test func `A stored session that cannot be decoded, as one in the earlier encoding, is skipped and the others are restored`() async throws {
            await store.seedFromIdentityData(makeIdentityData(preKeyIDs: [1]), accountJID: accountJID.description)
            let rows = try [(UInt32(1), Data([0xFF])), (2, Data(storedSessionData(isRatchetOnly: true))), (3, Data(storedSessionData()))]
            for (deviceID, data) in rows {
                try await store.saveSession(OMEMOStoredSession(
                    accountJID: accountJID.description, peerJID: "peer@example.com", peerDeviceID: deviceID, version: .omemo2,
                    sessionData: data, associatedData: Data(repeating: 0, count: 64)
                ))
            }

            let module = await buildInstalledModule(recorder: IQRecorder())

            let peer = try #require(BareJID.parse("peer@example.com"))
            #expect(module.exportSession(jid: peer, deviceID: 3, version: .omemo2) != nil)
            #expect(module.exportSession(jid: peer, deviceID: 2, version: .omemo2) == nil)
            #expect(module.exportSession(jid: peer, deviceID: 1, version: .omemo2) == nil)
            #expect(module.ownIdentityData != nil)
        }

        @Test func `A device's sessions in both versions are restored side by side, exported by version, and saved back as a row each`() async throws {
            let accounts = makeAccountService(store: MockPersistenceStore())
            service.setAccountService(accounts)
            let accountID = try await accounts.createAccount(jidString: accountJID.description, requireTLS: false)
            await store.seedFromIdentityData(makeIdentityData(preKeyIDs: [1]), accountJID: accountJID.description)
            let peer = try #require(BareJID.parse("peer@example.com"))
            let records = try [OMEMOWireFormat.omemo2, .legacy].map { try (version: $0, data: storedSessionData(format: $0)) }
            for record in records {
                try await store.saveSession(OMEMOStoredSession(
                    accountJID: accountJID.description, peerJID: peer.description, peerDeviceID: 7, version: record.version,
                    sessionData: Data(record.data), associatedData: Data(storedAssociatedData(format: record.version))
                ))
            }

            let module = await buildInstalledModule(recorder: IQRecorder(), accountID: accountID)
            try await store.deleteSession(accountJID: accountJID.description, peerJID: peer.description, peerDeviceID: 7, version: nil)
            await service.saveModuleSessions(module: module, accountID: accountID)

            for record in records {
                let exported = module.exportSession(jid: peer, deviceID: 7, version: record.version)
                #expect(exported?.sessionData == record.data)
                #expect(exported?.associatedData == storedAssociatedData(format: record.version))
            }
            let entryVersions = module.allSessionEntries().map(\.version)
            #expect(Set(entryVersions) == [.omemo2, .legacy])
            let saved = try await store.loadSessions(for: accountJID.description)
            #expect(Dictionary(uniqueKeysWithValues: saved.map { ($0.version, $0.sessionData) }) == [
                .omemo2: Data(records[0].data), .legacy: Data(records[1].data)
            ])
        }
    }

    /// Upkeep follows the events that change which pre-keys are in use: a contact's key exchange and a resumed stream.
    @MainActor
    struct Triggers {
        private let omemoStore = MockOMEMOStore()
        private let service: OMEMOService

        init() {
            self.service = OMEMOService(omemoStore: omemoStore)
        }

        @Test func `A contact's key exchange records the pre-key it used`() async throws {
            await omemoStore.seedFromIdentityData(makeIdentityData(preKeyIDs: [1, 2, 3]), accountJID: testJIDString)
            let accounts = makeAccountService(store: MockPersistenceStore())
            service.setAccountService(accounts)
            let accountID = try await accounts.createAccount(jidString: testJIDString, requireTLS: false)
            let peer = try #require(BareJID.parse("peer@example.com"))

            await service.handleEvent(
                .omemoSessionEstablished(jid: peer, deviceID: 7, version: .omemo2, identityKey: Array(repeating: 0xAB, count: 32), consumedPreKeyID: 2),
                accountID: accountID
            )

            let preKeys = try await omemoStore.loadPreKeys(for: testJIDString)
            #expect(preKeys.filter(\.isUsed).map(\.keyID) == [2])
        }

        @Test func `A resumed stream runs upkeep`() async throws {
            await omemoStore.seedFromIdentityData(makeIdentityData(preKeyIDs: [1]), accountJID: testJIDString)
            let accounts = makeAccountService(store: MockPersistenceStore())
            service.setAccountService(accounts)
            let accountID = try await accounts.createAccount(jidString: testJIDString, requireTLS: false)
            let resumedJID = try #require(FullJID.parse("\(testJIDString)/res"))

            await service.handleEvent(.streamResumed(resumedJID), accountID: accountID)

            #expect(await omemoStore.loadPreKeysCalls == 1)
        }
    }

    @MainActor
    struct SavesWhileConnecting {
        /// The client stays in its handshake, so the account counts as connecting, as it does while the server replays
        /// stanzas after a resume. A refusal keeps its level, and a grant made without a key becomes undecided.
        @Test(arguments: [nil, OMEMOTrustLevel.untrusted, .trusted])
        func `A session and its trust row are saved while the account is still connecting`(storedLevel: OMEMOTrustLevel?) async throws {
            let store = MockPersistenceStore()
            let omemoStore = MockOMEMOStore()
            let transport = MockTransport()
            let peer = try #require(BareJID.parse("peer@example.com"))
            let omemoModule = OMEMOModule(pepModule: PEPModule())
            try omemoModule.restoreSessions([OMEMOModule.StoredSessionEntry(
                jid: peer, deviceID: 7, version: .omemo2, sessionData: storedSessionData(), associatedData: Array(repeating: 0, count: 64)
            )])
            let accounts = makeAccountService(
                store: store, clientFactory: MockXMPPClientFactory(transport: transport, modules: [omemoModule])
            )
            let service = OMEMOService(omemoStore: omemoStore)
            service.setAccountService(accounts)
            let accountID = try await accounts.createAccount(jidString: testJIDString, requireTLS: false)
            if let storedLevel {
                try await omemoStore.saveTrust(OMEMOTrust(
                    accountJID: testJIDString, peerJID: peer.description, deviceID: 7, fingerprint: "", trustLevel: storedLevel
                ))
            }
            let connection = Task { try await accounts.connect(accountID: accountID, password: "secret") }
            try await eventually { accounts.client(for: accountID) != nil }
            try #require(accounts.connectedClient(for: accountID) == nil)

            await service.handleEvent(
                .omemoSessionEstablished(jid: peer, deviceID: 7, version: .omemo2, identityKey: Array(repeating: 0xAB, count: 32), consumedPreKeyID: nil),
                accountID: accountID
            )

            #expect(try await omemoStore.loadSessions(for: testJIDString).map(\.peerDeviceID) == [7])
            let trust = try await omemoStore.loadAllDevices(for: peer.description, accountJID: testJIDString)
            #expect(trust.map(\.fingerprint) == [String(repeating: "ab", count: 32)])
            #expect(trust.map(\.trustLevel) == [storedLevel == .untrusted ? .untrusted : .undecided])
            await accounts.disconnect(accountID: accountID)
            _ = await connection.result
        }
    }
}
