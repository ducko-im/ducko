import DuckoCore
import DuckoXMPP
import Foundation
import Testing

extension DuckoIntegrationTests.ProtocolLayer {
    struct OMEMOTests {
        // MARK: - Protocol Layer

        /// Each harness setup captures the account's identity and the next one loads it, so a run publishes one
        /// device per account rather than one per test.
        @Test(.timeLimit(.minutes(1))) @MainActor func `a second harness setup reuses Alice's captured device`() async throws {
            var firstDeviceID: UInt32?
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: ["alice": TestCredentials.alice])
                try await harness.awaitOMEMOSetup(for: "alice")
                firstDeviceID = try await harness.module(OMEMOModule.self, for: "alice").ownIdentityData?.deviceID
            }
            let expected = try #require(firstDeviceID)
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: ["alice": TestCredentials.alice])
                try await harness.awaitOMEMOSetup(for: "alice")
                #expect(try await harness.module(OMEMOModule.self, for: "alice").ownIdentityData?.deviceID == expected)
            }
        }

        @Test(.timeLimit(.minutes(1))) @MainActor func `OMEMO bundle publish lists Alice's own device`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: ["alice": TestCredentials.alice], loadOMEMOFixtures: true)
                Self.enableTOFU(harness: harness)

                let aliceJID = try harness.jid(for: TestCredentials.alice)
                let aliceOMEMO = try await harness.module(OMEMOModule.self, for: "alice")
                let accountID = try #require(harness.accounts["alice"]?.accountID)

                // Setup runs beside the session, so the identity is ready once its first attempt had its outcome. The
                // service learns the outcome from the account's events, which can trail the module by a moment.
                try await harness.awaitOMEMOSetup(for: "alice")
                let deadline = ContinuousClock.now + .seconds(5)
                while harness.environment.omemoService.setupState(accountID: accountID) != .complete, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(50))
                }
                #expect(harness.environment.omemoService.setupState(accountID: accountID) == .complete)
                let deviceID = try #require(aliceOMEMO.ownIdentityData).deviceID

                // A fresh PEP items IQ get shows what the server holds without
                // waiting for `.pepItemsPublished`. PEP device lists are
                // append-only — assert containment, not count.
                let devices = try await aliceOMEMO.fetchDeviceList(for: aliceJID, forceRefresh: true, version: .omemo2)
                #expect(devices.contains(deviceID))
                let pep = try await harness.module(PEPModule.self, for: "alice")
                let bundles = try await pep.retrieveItems(node: XMPPNamespaces.omemoBundles, itemID: "\(deviceID)")
                #expect(bundles.first?.payload.name == "bundle")
            }
        }

        @Test(.timeLimit(.minutes(2))) @MainActor func `Legacy OMEMO publication lists Alice's device and reaches Bob`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: [
                    "alice": TestCredentials.alice,
                    "bob": TestCredentials.bob
                ], loadOMEMOFixtures: true)

                let alice = try #require(harness.accounts["alice"])
                let bob = try #require(harness.accounts["bob"])
                let aliceJID = try harness.jid(for: TestCredentials.alice)
                let aliceOMEMO = try await harness.module(OMEMOModule.self, for: "alice")

                // The legacy publication follows the setup attempt, and waits for pre-key upkeep when fewer than 20
                // pre-keys are left.
                try await harness.awaitOMEMOSetup(for: "alice")
                let deviceID = try #require(aliceOMEMO.ownIdentityData).deviceID
                try await alice.waitForCondition({
                    let devices = await (try? aliceOMEMO.fetchDeviceList(for: aliceJID, forceRefresh: true, version: .legacy)) ?? []
                    return devices.contains(deviceID)
                }, timeout: TestTimeout.omemoSession)

                // The legacy bundle carries the OMEMO 2 identity in its Curve25519 form, after libsignal's 0x05 type byte.
                let pep = try await harness.module(PEPModule.self, for: "alice")
                let items = try await pep.retrieveItems(node: XMPPNamespaces.omemoLegacyBundles(deviceID: deviceID), itemID: "current")
                let bundle = try #require(items.first?.payload)
                #expect(bundle.name == "bundle" && bundle.namespace == XMPPNamespaces.omemoLegacy)
                let identityKeyText = try #require(bundle.child(named: "identityKey")?.textContent)
                let identityKey = try #require(Data(base64Encoded: identityKeyText))
                // A fresh identity reaches the store on a detached task.
                try await alice.waitForCondition {
                    await harness.environment.omemoService.ownFingerprint(accountID: alice.accountID) != nil
                }
                let fingerprint = try #require(await harness.environment.omemoService.ownFingerprint(accountID: alice.accountID))
                let curveKeyHex = OMEMODeviceInfo.formatFingerprint(fingerprint).replacing(" ", with: "")
                #expect(identityKey.map { String(format: "%02x", $0) }.joined() == "05" + curveKeyHex)

                // Bob's caps ask for the legacy list (+notify), so the server sends him its last item when he signs in
                // again. No waiter runs for him meanwhile, so the router holds the notification for the wait below. An
                // earlier notification, from before Alice's device joined the list, is passed over.
                await harness.environment.accountService.disconnect(accountID: bob.accountID)
                try await harness.environment.accountService.connect(accountID: bob.accountID, password: TestCredentials.bob.password)
                _ = try await bob.waitForEvent(
                    matching: { event in
                        guard case let .omemoDeviceListReceived(jid, devices, .legacy) = event else { return false }
                        return jid == aliceJID && devices.contains(deviceID)
                    },
                    timeout: TestTimeout.omemoSession
                )
            }
        }

        @Test(.timeLimit(.minutes(2))) @MainActor func `OMEMO session establishes between Alice and Bob`() async throws {
            try await TestHarness.withHarness { harness in
                try await Self.setUpAliceBobWithTOFU(harness: harness)
                let ctx = try await Self.primeBobForEncryption(harness: harness)
                let body = "omemo-msg-\(UUID().uuidString.prefix(8))"
                try await harness.environment.chatService.sendMessage(to: ctx.bobJID, body: body, accountID: ctx.alice.accountID)

                _ = try await ctx.alice.waitForEvent(
                    matching: { event in
                        if case let .omemoSessionEstablished(jid, _, _, _, _) = event, jid == ctx.bobJID { return true }
                        return false
                    },
                    timeout: TestTimeout.omemoSession
                )

                _ = try await ctx.bob.waitForEvent(
                    matching: { event in
                        if case let .omemoEncryptedMessageReceived(_, .decrypted(decrypted), _) = event,
                           decrypted.message.body == body {
                            return true
                        }
                        return false
                    },
                    timeout: TestTimeout.omemoSession
                )
            }
        }

        @Test(.timeLimit(.minutes(2))) @MainActor func `Encrypted OMEMO message body round-trips to Bob`() async throws {
            try await TestHarness.withHarness { harness in
                try await Self.setUpAliceBobWithTOFU(harness: harness)
                let ctx = try await Self.primeBobForEncryption(harness: harness)
                let body = "omemo-msg-\(UUID().uuidString.prefix(8))"
                try await harness.environment.chatService.sendMessage(to: ctx.bobJID, body: body, accountID: ctx.alice.accountID)

                let decryptedBody = try await ctx.bob.waitForEvent(
                    extracting: { event in
                        if case let .omemoEncryptedMessageReceived(_, .decrypted(decrypted), _) = event,
                           decrypted.message.body == body {
                            return decrypted.message.body
                        }
                        return nil
                    },
                    timeout: TestTimeout.omemoSession
                )
                #expect(decryptedBody == body)
            }
        }

        @Test(.timeLimit(.minutes(2))) @MainActor func `OMEMO multi-recipient send reaches Bob and Carol`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: [
                    "alice": TestCredentials.alice,
                    "bob": TestCredentials.bob,
                    "carol": TestCredentials.carol
                ], loadOMEMOFixtures: true)
                Self.enableTOFU(harness: harness)

                let alice = try #require(harness.accounts["alice"])
                let bob = try #require(harness.accounts["bob"])
                let carol = try #require(harness.accounts["carol"])
                let aliceOMEMO = try await harness.module(OMEMOModule.self, for: "alice")
                let bobJID = try harness.jid(for: TestCredentials.bob)
                let carolJID = try harness.jid(for: TestCredentials.carol)

                try await Self.primePeerForEncryption(harness: harness, aliceOMEMO: aliceOMEMO, aliceID: alice.accountID, peerLabel: "bob", peerJID: bobJID)
                try await Self.primePeerForEncryption(harness: harness, aliceOMEMO: aliceOMEMO, aliceID: alice.accountID, peerLabel: "carol", peerJID: carolJID)

                let bobBody = "omemo-bob-\(UUID().uuidString.prefix(8))"
                let carolBody = "omemo-carol-\(UUID().uuidString.prefix(8))"
                try await harness.environment.chatService.sendMessage(to: bobJID, body: bobBody, accountID: alice.accountID)
                try await harness.environment.chatService.sendMessage(to: carolJID, body: carolBody, accountID: alice.accountID)

                _ = try await bob.waitForEvent(
                    matching: { event in
                        if case let .omemoEncryptedMessageReceived(_, .decrypted(decrypted), _) = event,
                           decrypted.message.body == bobBody {
                            return true
                        }
                        return false
                    },
                    timeout: TestTimeout.omemoSession
                )
                _ = try await carol.waitForEvent(
                    matching: { event in
                        if case let .omemoEncryptedMessageReceived(_, .decrypted(decrypted), _) = event,
                           decrypted.message.body == carolBody {
                            return true
                        }
                        return false
                    },
                    timeout: TestTimeout.omemoSession
                )
            }
        }

        // MARK: - Service Layer

        @Test(.timeLimit(.minutes(2))) @MainActor func `Service encrypted send persists the message on Bob's side`() async throws {
            try await TestHarness.withHarness { harness in
                try await Self.setUpAliceBobWithTOFU(harness: harness)
                let ctx = try await Self.primeBobForEncryption(harness: harness)
                let aliceJID = try harness.jid(for: TestCredentials.alice)

                let body = "omemo-service-\(UUID().uuidString.prefix(8))"
                try await harness.environment.chatService.sendMessage(to: harness.jid(for: TestCredentials.bob), body: body, accountID: ctx.alice.accountID)

                _ = try await ctx.bob.waitForEvent(
                    matching: { event in
                        if case .omemoEncryptedMessageReceived = event { return true }
                        return false
                    },
                    timeout: TestTimeout.omemoSession
                )

                let bobConversation = try await harness.environment.chatService.openConversation(for: aliceJID, accountID: ctx.bob.accountID)

                // OMEMOService persists via a detached Task after the event
                // fires, so wait for the transcript to catch up before asserting.
                try await ctx.bob.waitForCondition {
                    let messages = await harness.environment.chatService.loadMessages(for: bobConversation.id)
                    guard let last = messages.last else { return false }
                    return last.isEncrypted && last.body == body
                }
                let messages = await harness.environment.chatService.loadMessages(for: bobConversation.id)
                let persisted = try #require(messages.last)
                #expect(persisted.isEncrypted)
                #expect(persisted.body == body)
            }
        }

        @Test(.timeLimit(.minutes(2))) @MainActor func `Encrypted send targets Bob's locked full JID`() async throws {
            try await TestHarness.withHarness { harness in
                try await Self.setUpAliceBobWithTOFU(harness: harness)
                let ctx = try await Self.primeBobForEncryption(harness: harness)
                let aliceJID = try harness.jid(for: TestCredentials.alice)
                let bobJID = ctx.bobJID

                // Bob messages Alice first (plaintext) so Alice's ChatService locks Bob's bound resource (RFC 6121 §5.1).
                // Bob's restored device can take up key exchanges Alice sent it in earlier tests, which would switch his
                // chat with her to encrypted, so he switches it off.
                let bobAliceConversation = try await harness.environment.chatService.openConversation(for: aliceJID, accountID: ctx.bob.accountID)
                try await harness.environment.chatService.setEncryptionEnabled(false, for: bobAliceConversation.id, accountID: ctx.bob.accountID)
                let lockBody = "lock-\(UUID().uuidString.prefix(8))"
                try await harness.environment.chatService.sendMessage(to: aliceJID, body: lockBody, accountID: ctx.bob.accountID)

                // The lock is learned right after the message is stored, with no wait in between, so a stored inbound from
                // Bob implies that it is set. Wait for that before Alice replies.
                let aliceBobConversation = try await harness.environment.chatService.openConversation(for: bobJID, accountID: ctx.alice.accountID)
                try await ctx.alice.waitForCondition {
                    let messages = await harness.environment.chatService.loadMessages(for: aliceBobConversation.id)
                    return messages.contains { !$0.isOutgoing && $0.body == lockBody }
                }

                // Alice's encrypted reply must be addressed to Bob's full (locked) JID. Prosody preserves the
                // `to` it was sent, so a resource-qualified `to` on the encrypted stanza Bob receives proves the
                // lock drove the routing — while OMEMO device resolution stays on the bare JID (covered by the
                // round-trip tests above).
                let body = "omemo-locked-\(UUID().uuidString.prefix(8))"
                try await harness.environment.chatService.sendMessage(to: bobJID, body: body, accountID: ctx.alice.accountID)

                let receivedTo = try await ctx.bob.waitForEvent(
                    extracting: { event -> JID? in
                        // The priming reset's empty key exchange carries no payload, and went out before the lock. A
                        // delayed copy is one the server stored for Bob while he was offline in an earlier test, which
                        // Openfire delivers at sign-in.
                        guard case let .messageReceived(message) = event,
                              message.element.child(named: "encrypted", namespace: XMPPNamespaces.omemo)?.child(named: "payload") != nil,
                              message.element.child(named: "delay", namespace: XMPPNamespaces.delay) == nil,
                              message.to?.bareJID == bobJID else { return nil }
                        return message.to
                    },
                    timeout: TestTimeout.omemoSession
                )

                let isFullJID = if case .full = receivedTo { true } else { false }
                #expect(isFullJID)
            }
        }

        @Test(.timeLimit(.minutes(2))) @MainActor func `Service reaction to an encrypted message goes out encrypted`() async throws {
            try await TestHarness.withHarness { harness in
                try await Self.setUpAliceBobWithTOFU(harness: harness)
                let ctx = try await Self.primeBobForEncryption(harness: harness)
                let aliceJID = try harness.jid(for: TestCredentials.alice)
                let bobJID = ctx.bobJID
                let chatService = harness.environment.chatService
                let aliceChat = try await chatService.openConversation(for: bobJID, accountID: ctx.alice.accountID)
                let bobChat = try await chatService.openConversation(for: aliceJID, accountID: ctx.bob.accountID)

                let body = "omemo-react-\(UUID().uuidString.prefix(8))"
                try await chatService.sendMessage(to: bobJID, body: body, accountID: ctx.alice.accountID)
                let bobRow = try await harness.storedMessage(in: bobChat.id, for: "bob", timeout: TestTimeout.omemoSession) { $0.body == body }
                #expect(bobRow.isEncrypted)

                let toggle = try await chatService.toggleReaction("👍", on: bobRow, in: bobChat, acceptsUnencrypted: false, accountID: ctx.bob.accountID)
                #expect(toggle.isOn)
                #expect(toggle.encryption == .encrypted)

                let reacted = try await harness.storedMessage(body, showing: ["👍"], in: aliceChat.id, for: "alice")
                let stanzaID = try #require(reacted.reactions.first?.stanzaID)
                let received = try await ctx.alice.waitForEvent(extracting: { event -> XMPPMessage? in
                    guard case let .messageReceived(message) = event, message.id == stanzaID else { return nil }
                    return message
                })
                #expect(received.element.child(named: "encrypted", namespace: XMPPNamespaces.omemo) != nil)
                #expect(received.reactions == nil)
            }
        }

        @Test(.timeLimit(.minutes(2))) @MainActor func `The room's echo of an encrypted correction leaves no notice`() async throws {
            try await TestHarness.withHarness { harness in
                try await Self.setUpAliceBobWithTOFU(harness: harness)
                let ctx = try await Self.primeBobForEncryption(harness: harness)
                let chatService = harness.environment.chatService
                let aliceID = ctx.alice.accountID
                let roomJID = try await Self.createNonAnonymousRoom(withMember: ctx.bobJID, harness: harness)
                let aliceRoom = try await harness.storedRoom(roomJID, for: "alice")
                let bobRoom = try await harness.storedRoom(roomJID, for: "bob")
                try await chatService.setEncryptionEnabled(true, for: aliceRoom.id, accountID: aliceID)

                let body = "omemo-room-\(UUID().uuidString.prefix(8))"
                try await chatService.sendGroupMessage(to: roomJID, body: body, accountID: aliceID)
                let original = try await harness.storedMessage(in: aliceRoom.id, for: "alice") { $0.body == body && $0.serverID != nil }
                #expect(original.isEncrypted)
                let bobRow = try await harness.storedMessage(in: bobRoom.id, for: "bob", timeout: TestTimeout.omemoSession) { $0.body == body }

                let newBody = "omemo-room-\(UUID().uuidString.prefix(8))"
                let encryptedRoom = try await harness.storedRoom(roomJID, for: "alice") { $0.encryptionEnabled }
                try await chatService.sendCorrection(of: original, newBody: newBody, in: encryptedRoom, accountID: aliceID)
                _ = try await harness.storedMessage(in: bobRoom.id, for: "bob") { $0.id == bobRow.id && $0.isEdited && $0.body == newBody }

                // The room echoes in the order sent, so once Alice has the echo of a later message, she has had that of
                // the correction.
                let laterBody = "omemo-room-\(UUID().uuidString.prefix(8))"
                try await chatService.sendGroupMessage(to: roomJID, body: laterBody, accountID: aliceID)
                let later = try await harness.storedMessage(in: aliceRoom.id, for: "alice") { $0.body == laterBody && $0.serverID != nil }

                let messages = await chatService.loadMessages(for: aliceRoom.id)
                #expect(messages.map(\.id) == [original.id, later.id])
                #expect(messages.first?.body == newBody)
            }
        }

        @Test(.timeLimit(.minutes(2))) @MainActor func `Service trust device transitions through trust levels`() async throws {
            try await TestHarness.withHarness { harness in
                try await Self.setUpAliceBobWithTOFU(harness: harness)
                let ctx = try await Self.primeBobForEncryption(harness: harness)

                let body = "omemo-trust-\(UUID().uuidString.prefix(8))"
                try await harness.environment.chatService.sendMessage(to: ctx.bobJID, body: body, accountID: ctx.alice.accountID)

                // Wait for the session so fingerprints are populated organically.
                _ = try await ctx.bob.waitForEvent(
                    matching: { event in
                        if case .omemoEncryptedMessageReceived = event { return true }
                        return false
                    },
                    timeout: TestTimeout.omemoSession
                )

                let initial = await harness.environment.omemoService.deviceInfoList(for: ctx.bobJID.description, accountID: ctx.alice.accountID)
                let seeded = try #require(initial.first(where: { !$0.fingerprint.isEmpty }))
                try await Self.assertTrustTransitions(
                    harness: harness, accountID: ctx.alice.accountID,
                    peerJID: ctx.bobJID.description, seeded: seeded
                )
            }
        }

        /// Drives trustDevice → untrustDevice → verifyDevice on the OMEMOService
        /// and asserts `deviceInfoList` reflects each transition. Scoped strictly
        /// to the seeded device ID so PEP's append-only semantics don't leak
        /// unrelated devices into the assertion.
        @MainActor
        private static func assertTrustTransitions(
            harness: TestHarness, accountID: UUID,
            peerJID: String, seeded: OMEMODeviceInfo
        ) async throws {
            try await harness.environment.omemoService.trustDevice(
                accountID: accountID, peerJID: peerJID,
                deviceID: seeded.deviceID, fingerprint: seeded.fingerprint
            )
            var list = await harness.environment.omemoService.deviceInfoList(for: peerJID, accountID: accountID)
            var entry = try #require(list.first { $0.deviceID == seeded.deviceID })
            #expect(entry.trustLevel == .trusted)

            try await harness.environment.omemoService.untrustDevice(
                accountID: accountID, peerJID: peerJID, deviceID: seeded.deviceID
            )
            list = await harness.environment.omemoService.deviceInfoList(for: peerJID, accountID: accountID)
            entry = try #require(list.first { $0.deviceID == seeded.deviceID })
            #expect(entry.trustLevel == .untrusted)

            try await harness.environment.omemoService.verifyDevice(
                accountID: accountID, peerJID: peerJID,
                deviceID: seeded.deviceID, fingerprint: seeded.fingerprint
            )
            list = await harness.environment.omemoService.deviceInfoList(for: peerJID, accountID: accountID)
            entry = try #require(list.first { $0.deviceID == seeded.deviceID })
            #expect(entry.trustLevel == .verified)
        }

        @Test @MainActor func `Service ownFingerprint returns a stable hex string`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: ["alice": TestCredentials.alice], loadOMEMOFixtures: true)

                let alice = try #require(harness.accounts["alice"])

                // OMEMOService.handleConnected persists the identity on a
                // detached Task that outlives setUp's initial roster response wait, so
                // wait until the store is populated.
                try await alice.waitForCondition {
                    await harness.environment.omemoService.ownFingerprint(accountID: alice.accountID) != nil
                }
                let firstFingerprint = try #require(await harness.environment.omemoService.ownFingerprint(accountID: alice.accountID))
                let secondFingerprint = try #require(await harness.environment.omemoService.ownFingerprint(accountID: alice.accountID))
                #expect(!firstFingerprint.isEmpty)
                #expect(firstFingerprint == secondFingerprint)
            }
        }

        // MARK: - Helpers

        /// Connects alice and bob and enables TOFU for the harness scope. Every
        /// Alice→Bob encryption test needs both steps in the same order.
        @MainActor
        private static func setUpAliceBobWithTOFU(harness: TestHarness) async throws {
            try await harness.setUp(accounts: [
                "alice": TestCredentials.alice,
                "bob": TestCredentials.bob
            ], loadOMEMOFixtures: true)
            enableTOFU(harness: harness)
        }

        /// Test-local context produced by `primeBobForEncryption`.
        @MainActor
        private struct EncryptionContext {
            let alice: ConnectedAccount
            let bob: ConnectedAccount
            let bobJID: BareJID
        }

        /// Seeds alice's OMEMOService with bob's undecided device records
        /// (TOFU promotes them to encryptable), opens the bob conversation, and
        /// flips encryption on. Returns the context every encrypted-send test
        /// needs; the test just adds its specific body and assertions.
        @MainActor
        private static func primeBobForEncryption(harness: TestHarness) async throws -> EncryptionContext {
            let alice = try #require(harness.accounts["alice"])
            let bob = try #require(harness.accounts["bob"])
            let aliceOMEMO = try await harness.module(OMEMOModule.self, for: "alice")
            let bobJID = try harness.jid(for: TestCredentials.bob)

            try await primePeerForEncryption(
                harness: harness, aliceOMEMO: aliceOMEMO,
                aliceID: alice.accountID, peerLabel: "bob", peerJID: bobJID
            )
            return EncryptionContext(alice: alice, bob: bob, bobJID: bobJID)
        }

        /// Creates a room of Alice's that shows everyone's real address and has `member` as a member, which an encrypted
        /// room message needs, and joins it as both.
        @MainActor
        private static func createNonAnonymousRoom(withMember member: BareJID, harness: TestHarness) async throws -> BareJID {
            let roomJID = try await harness.createEphemeralRoom(using: "alice")
            let alice = try #require(harness.accounts["alice"])
            let bob = try #require(harness.accounts["bob"])
            let chatService = harness.environment.chatService
            var fields = try await chatService.getRoomConfig(jidString: roomJID.description, accountID: alice.accountID).fields
            let whois = try #require(fields.firstIndex { $0.variable == "muc#roomconfig_whois" })
            fields[whois].values = ["anyone"]
            try await chatService.submitRoomConfig(jidString: roomJID.description, fields: fields, accountID: alice.accountID)
            let aliceMUC = try await harness.module(MUCModule.self, for: "alice")
            try await aliceMUC.setAffiliation(jid: member, in: roomJID, to: .member)
            try await harness.joinRoom(roomJID, as: "bob", using: "bob")

            // A client reads a room's features when it joins, so Alice joins again. Bob keeps the room open meanwhile.
            try await aliceMUC.leaveRoom(roomJID)
            _ = try await bob.waitForEvent { $0.isDeparture(of: "alice", from: roomJID) }
            try await harness.joinRoom(roomJID, as: "alice", using: "alice")
            return roomJID
        }

        /// Waits for both accounts' OMEMO setup, which `setUp` does not, so the
        /// peer's device is published before alice refreshes its list.
        @MainActor
        private static func primePeerForEncryption(
            harness: TestHarness, aliceOMEMO: OMEMOModule, aliceID: UUID,
            peerLabel: String, peerJID: BareJID
        ) async throws {
            try await harness.awaitOMEMOSetup(for: "alice")
            try await harness.awaitOMEMOSetup(for: peerLabel)
            _ = try await aliceOMEMO.fetchDeviceList(for: peerJID, forceRefresh: true, version: .omemo2)
            try await awaitPeerDeviceInStore(
                harness: harness, peerLabel: peerLabel,
                accountID: aliceID, peerJID: peerJID
            )
            // A device restored from its fixture comes back without its sessions, while alice may have taken up one
            // of its key exchanges from an earlier test at sign-in. A reset starts both sides from a fresh key exchange.
            _ = try await harness.environment.omemoService.resetSessions(peerJID: peerJID.description, deviceID: nil, accountID: aliceID)
            let conversation = try await harness.environment.chatService.openConversation(for: peerJID, accountID: aliceID)
            try await harness.environment.chatService.setEncryptionEnabled(true, for: conversation.id, accountID: aliceID)
        }

        /// Polls alice's OMEMOStore until the peer's fresh-this-session deviceID
        /// (as reported by the peer's own OMEMOModule) is present.
        ///
        /// Alice's view of peer devices is populated asynchronously: the peer
        /// publishes during its setup, alice's server relays a PEP +notify,
        /// and `OMEMOService.handleDeviceListReceived` persists via a detached
        /// task. Without this wait, encrypt can race the +notify and omit the
        /// peer's current device — the stanza goes out with no key for the
        /// online resource, and decryption falls through to `notForThisDevice`.
        @MainActor
        private static func awaitPeerDeviceInStore(
            harness: TestHarness, peerLabel: String,
            accountID: UUID, peerJID: BareJID,
            timeout: Duration = TestTimeout.omemoSession
        ) async throws {
            let peer = try #require(harness.accounts[peerLabel])
            let peerOMEMO = try await harness.module(OMEMOModule.self, for: peerLabel)
            let peerDeviceID = try #require(peerOMEMO.ownIdentityData?.deviceID)

            try await peer.waitForCondition({
                let infos = await harness.environment.omemoService.deviceInfoList(
                    for: peerJID.description, accountID: accountID
                )
                return infos.contains(where: { $0.deviceID == peerDeviceID })
            }, timeout: timeout)
        }

        /// Enables trust-on-first-use for the current harness scope and restores
        /// the prior value at teardown. Without TOFU, `.undecided` peer devices
        /// yield no encryption targets and no session can be driven.
        @MainActor
        private static func enableTOFU(harness: TestHarness) {
            let prior = OMEMOPreferences.shared.trustOnFirstUse
            OMEMOPreferences.shared.trustOnFirstUse = true
            harness.addCleanup {
                await MainActor.run {
                    OMEMOPreferences.shared.trustOnFirstUse = prior
                }
            }
        }
    }
}
