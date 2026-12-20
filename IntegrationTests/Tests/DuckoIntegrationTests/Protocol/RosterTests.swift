import DuckoCore
import DuckoXMPP
import Foundation
import Testing

extension DuckoIntegrationTests.ProtocolLayer {
    struct RosterTests {
        @Test @MainActor func `Roster loads on connect`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: ["alice": TestCredentials.alice])

                let alice = try #require(harness.accounts["alice"])

                let snapshot = try await harness.environment.rosterService.synchronizeRoster(accountID: alice.accountID)
                #expect(snapshot.allSatisfy { $0.accountID == alice.accountID })
            }
        }

        @Test @MainActor func `Add and remove roster item via module`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: ["alice": TestCredentials.alice])

                let alice = try #require(harness.accounts["alice"])
                let roster = try await harness.module(RosterModule.self, for: "alice")

                let bobBareJID = try harness.jid(for: TestCredentials.bob)
                let tempJID = try #require(BareJID.parse("inttest-\(UUID().uuidString.prefix(8))@\(bobBareJID.domainPart)"))

                // Register cleanup before any roster mutation.
                harness.addCleanup { _ = try? await roster.removeContact(jid: tempJID) }

                // Add contact and wait for roster push.
                try await roster.addContact(jid: tempJID, name: "Test")
                _ = try await alice.waitForEvent { event in
                    if case let .rosterUpdated(update) = event, case let .delta(item) = update.contents,
                       item.jid == tempJID, item.subscription != .remove {
                        return true
                    }
                    return false
                }

                // Remove contact and wait for removal push.
                try await roster.removeContact(jid: tempJID)
                _ = try await alice.waitForEvent { event in
                    if case let .rosterUpdated(update) = event, case let .delta(item) = update.contents,
                       item.jid == tempJID, item.subscription == .remove {
                        return true
                    }
                    return false
                }
            }
        }

        @Test(.enabled(if: TestCredentials.isDaveAvailable, TestCredentials.skipReason("The Dave credentials")))
        @MainActor func `Presence subscription is approved`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: [
                    "alice": TestCredentials.alice,
                    "dave": TestCredentials.dave
                ])

                let alice = try #require(harness.accounts["alice"])
                let dave = try #require(harness.accounts["dave"])
                let aliceBareJID = try harness.jid(for: TestCredentials.alice)
                let daveBareJID = try harness.jid(for: TestCredentials.dave)

                let aliceRoster = try await harness.module(RosterModule.self, for: "alice")
                let daveRoster = try await harness.module(RosterModule.self, for: "dave")

                try await SubscriptionDance.assertNoSubscription(
                    harness: harness,
                    first: TestCredentials.alice,
                    second: TestCredentials.dave
                )

                // Register cleanup before any roster mutation.
                harness.addCleanup { _ = try? await daveRoster.removeContact(jid: aliceBareJID) }
                harness.addCleanup { _ = try? await aliceRoster.removeContact(jid: daveBareJID) }

                // Alice subscribes to Dave.
                try await aliceRoster.subscribe(to: daveBareJID)

                // Dave sees the subscription request.
                _ = try await dave.waitForEvent { event in
                    if case let .presenceSubscriptionRequest(from) = event, from == aliceBareJID {
                        return true
                    }
                    return false
                }

                // Dave approves.
                try await daveRoster.approveSubscription(from: aliceBareJID)

                // Alice sees the approval.
                _ = try await alice.waitForEvent { event in
                    if case let .presenceSubscriptionApproved(from) = event, from == daveBareJID {
                        return true
                    }
                    return false
                }
            }
        }

        @Test(
            .enabled(if: TestCredentials.isDaveAvailable, TestCredentials.skipReason("The Dave credentials")),
            arguments: ["bob", "carol"]
        )
        @MainActor func `Peer has no baseline subscription with Dave`(
            peerLabel: String
        ) async throws {
            // Swift Testing renders the parameter value in test names and
            // reports; pass the label rather than the credential so the
            // password field doesn't leak into reflection-based displays.
            let peer = peerLabel == "bob" ? TestCredentials.bob : TestCredentials.carol

            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: [
                    peer.label: peer,
                    "dave": TestCredentials.dave
                ])

                try await SubscriptionDance.assertNoSubscription(
                    harness: harness,
                    first: peer,
                    second: TestCredentials.dave
                )
            }
        }

        @Test(.enabled(if: TestCredentials.isDaveAvailable, TestCredentials.skipReason("The Dave credentials")))
        @MainActor func `Presence subscription is denied`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: [
                    "alice": TestCredentials.alice,
                    "dave": TestCredentials.dave
                ])

                let alice = try #require(harness.accounts["alice"])
                let dave = try #require(harness.accounts["dave"])
                let aliceBareJID = try harness.jid(for: TestCredentials.alice)
                let daveBareJID = try harness.jid(for: TestCredentials.dave)

                let aliceRoster = try await harness.module(RosterModule.self, for: "alice")
                let daveRoster = try await harness.module(RosterModule.self, for: "dave")

                try await SubscriptionDance.assertNoSubscription(
                    harness: harness,
                    first: TestCredentials.alice,
                    second: TestCredentials.dave
                )

                // Register cleanup before any roster mutation.
                harness.addCleanup { _ = try? await daveRoster.removeContact(jid: aliceBareJID) }
                harness.addCleanup { _ = try? await aliceRoster.removeContact(jid: daveBareJID) }

                // Alice subscribes to Dave.
                try await aliceRoster.subscribe(to: daveBareJID)

                // Dave sees the subscription request.
                _ = try await dave.waitForEvent { event in
                    if case let .presenceSubscriptionRequest(from) = event, from == aliceBareJID {
                        return true
                    }
                    return false
                }

                // Dave denies.
                try await daveRoster.denySubscription(from: aliceBareJID)

                // Alice sees the revocation.
                _ = try await alice.waitForEvent { event in
                    if case let .presenceSubscriptionRevoked(from) = event, from == daveBareJID {
                        return true
                    }
                    return false
                }
            }
        }

        @Test @MainActor func `loadContacts populates roster service groups`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: ["alice": TestCredentials.alice])

                let alice = try #require(harness.accounts["alice"])

                // loadContacts should return without throwing; an empty roster is valid.
                try await harness.environment.rosterService.loadContacts(for: alice.accountID)
            }
        }

        @Test @MainActor func `Service addContact and removeContact round-trip`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: ["alice": TestCredentials.alice])

                let alice = try #require(harness.accounts["alice"])
                let bobBareJID = try harness.jid(for: TestCredentials.bob)
                let tempJID = try #require(BareJID.parse("inttest-\(UUID().uuidString.prefix(8))@\(bobBareJID.domainPart)"))

                // Register cleanup before roster mutation.
                harness.addCleanup {
                    _ = try? await harness.environment.rosterService.removeContact(
                        jidString: tempJID.description,
                        accountID: alice.accountID
                    )
                }

                let added = try await harness.environment.rosterService.addContact(
                    jid: tempJID,
                    name: nil,
                    groups: [],
                    accountID: alice.accountID
                )

                #expect(added.isComplete)
                #expect(added.subscriptionStatus == .sent)
                #expect(harness.environment.rosterService.contact(jidString: tempJID.description, accountID: alice.accountID) != nil)
                #expect(try await harness.environment.store.fetchContacts(for: alice.accountID).contains { $0.jid == tempJID })

                let removed = try await harness.environment.rosterService.removeContact(
                    jidString: tempJID.description,
                    accountID: alice.accountID
                )

                #expect(removed.isComplete)
                #expect(harness.environment.rosterService.contact(jidString: tempJID.description, accountID: alice.accountID) == nil)
                #expect(try await !harness.environment.store.fetchContacts(for: alice.accountID).contains { $0.jid == tempJID })
            }
        }

        @Test(.enabled(if: TestCredentials.isDaveAvailable, TestCredentials.skipReason("The Dave credentials")))
        @MainActor func `Service approveSubscription clears pending request`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: [
                    "alice": TestCredentials.alice,
                    "dave": TestCredentials.dave
                ])

                let alice = try #require(harness.accounts["alice"])
                let dave = try #require(harness.accounts["dave"])
                let aliceBareJID = try harness.jid(for: TestCredentials.alice)
                let daveBareJID = try harness.jid(for: TestCredentials.dave)

                let aliceRoster = try await harness.module(RosterModule.self, for: "alice")
                let daveRoster = try await harness.module(RosterModule.self, for: "dave")

                try await SubscriptionDance.assertNoSubscription(
                    harness: harness,
                    first: TestCredentials.alice,
                    second: TestCredentials.dave
                )

                // Register cleanup before any roster mutation.
                harness.addCleanup { _ = try? await daveRoster.removeContact(jid: aliceBareJID) }
                harness.addCleanup { _ = try? await aliceRoster.removeContact(jid: daveBareJID) }

                // Alice adds Dave via service (which also subscribes).
                let addOutcome = try await harness.environment.rosterService.addContact(
                    jid: daveBareJID,
                    name: nil,
                    groups: [],
                    accountID: alice.accountID
                )
                #expect(addOutcome.isComplete)

                // Dave waits for the subscription request.
                _ = try await dave.waitForEvent { event in
                    if case let .presenceSubscriptionRequest(from) = event, from == aliceBareJID {
                        return true
                    }
                    return false
                }

                // Dave approves via service.
                try await harness.environment.rosterService.approveSubscription(
                    jidString: aliceBareJID.description,
                    accountID: dave.accountID
                )

                // Verify pending request is cleared on Dave's side.
                try await dave.waitForCondition({ @MainActor in
                    !harness.environment.presenceService.pendingSubscriptionRequests(accountID: dave.accountID).contains(aliceBareJID)
                }, timeout: TestTimeout.event)
            }
        }

        @Test(.enabled(if: TestCredentials.isDaveAvailable, TestCredentials.skipReason("The Dave credentials")))
        @MainActor func `Service denySubscription clears pending request`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: [
                    "alice": TestCredentials.alice,
                    "dave": TestCredentials.dave
                ])

                let alice = try #require(harness.accounts["alice"])
                let dave = try #require(harness.accounts["dave"])
                let aliceBareJID = try harness.jid(for: TestCredentials.alice)
                let daveBareJID = try harness.jid(for: TestCredentials.dave)

                let aliceRoster = try await harness.module(RosterModule.self, for: "alice")
                let daveRoster = try await harness.module(RosterModule.self, for: "dave")

                try await SubscriptionDance.assertNoSubscription(
                    harness: harness,
                    first: TestCredentials.alice,
                    second: TestCredentials.dave
                )

                // Register cleanup before any roster mutation.
                harness.addCleanup { _ = try? await daveRoster.removeContact(jid: aliceBareJID) }
                harness.addCleanup { _ = try? await aliceRoster.removeContact(jid: daveBareJID) }

                // Alice adds Dave via service (which also subscribes).
                let addOutcome = try await harness.environment.rosterService.addContact(
                    jid: daveBareJID,
                    name: nil,
                    groups: [],
                    accountID: alice.accountID
                )
                #expect(addOutcome.isComplete)

                // Dave waits for the subscription request.
                _ = try await dave.waitForEvent { event in
                    if case let .presenceSubscriptionRequest(from) = event, from == aliceBareJID {
                        return true
                    }
                    return false
                }

                // Wait for service state to register the pending request.
                try await dave.waitForCondition({ @MainActor in
                    harness.environment.presenceService.pendingSubscriptionRequests(accountID: dave.accountID).contains(aliceBareJID)
                }, timeout: TestTimeout.event)

                // Dave denies via service.
                try await harness.environment.rosterService.denySubscription(
                    jidString: aliceBareJID.description,
                    accountID: dave.accountID
                )

                // Verify pending request is cleared on Dave's side.
                try await dave.waitForCondition({ @MainActor in
                    !harness.environment.presenceService.pendingSubscriptionRequests(accountID: dave.accountID).contains(aliceBareJID)
                }, timeout: TestTimeout.event)

                // Alice sees the revocation.
                _ = try await alice.waitForEvent { event in
                    if case let .presenceSubscriptionRevoked(from) = event, from == daveBareJID {
                        return true
                    }
                    return false
                }
            }
        }

        @Test @MainActor func `Service shareStatus pre-approves an address in neither roster`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: ["alice": TestCredentials.alice])

                let alice = try await SubscriptionEndpoint.resolve(credential: TestCredentials.alice, on: harness)
                let tempJID = try #require(BareJID.parse("inttest-\(UUID().uuidString.prefix(8))@\(alice.jid.domainPart)"))

                // Register cleanup before any roster mutation.
                harness.addCleanup { _ = try? await alice.roster.removeContact(jid: tempJID) }

                if let contact = try await Self.shareStatusBeforeAsked(with: tempJID, from: alice, harness: harness) {
                    #expect(contact.subscription == Contact.Subscription.none)
                }
            }
        }

        @Test(.enabled(if: TestCredentials.isDaveAvailable, TestCredentials.skipReason("The Dave credentials")))
        @MainActor func `Service shareStatus pre-approves a contact whose status you see`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: [
                    "alice": TestCredentials.alice,
                    "dave": TestCredentials.dave
                ])

                try await SubscriptionDance.assertNoSubscription(
                    harness: harness,
                    first: TestCredentials.alice,
                    second: TestCredentials.dave
                )

                let alice = try await SubscriptionEndpoint.resolve(credential: TestCredentials.alice, on: harness)
                let dave = try await SubscriptionEndpoint.resolve(credential: TestCredentials.dave, on: harness)
                let rosterService = harness.environment.rosterService

                // Register cleanup before any roster mutation.
                harness.addCleanup { _ = try? await dave.roster.removeContact(jid: alice.jid) }
                harness.addCleanup { _ = try? await alice.roster.removeContact(jid: dave.jid) }

                try await SubscriptionDance.subscribeAndApproveInHarness(requester: alice, approver: dave)

                try await alice.account.waitForCondition({ @MainActor in
                    guard let contact = rosterService.contact(jidString: dave.jid.description, accountID: alice.account.accountID) else {
                        return false
                    }
                    return contact.subscription != Contact.Subscription.none
                }, timeout: TestTimeout.event)
                let subscription = rosterService.contact(jidString: dave.jid.description, accountID: alice.account.accountID)?.subscription
                try #require(subscription == .to)

                if let contact = try await Self.shareStatusBeforeAsked(with: dave.jid, from: alice, recipient: dave, harness: harness) {
                    #expect(contact.subscription == .to)
                }
            }
        }

        @Test(.enabled(if: TestCredentials.isDaveAvailable, TestCredentials.skipReason("The Dave credentials")))
        @MainActor func `Service updateContact reaches another resource without asking for status`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: [
                    "alice": TestCredentials.alice,
                    "dave": TestCredentials.dave
                ])

                let alice = try #require(harness.accounts["alice"])
                let dave = try #require(harness.accounts["dave"])
                let aliceBareJID = try harness.jid(for: TestCredentials.alice)
                let daveBareJID = try harness.jid(for: TestCredentials.dave)
                let aliceRoster = try await harness.module(RosterModule.self, for: "alice")
                let rosterService = harness.environment.rosterService

                try await SubscriptionDance.assertNoSubscription(
                    harness: harness,
                    first: TestCredentials.alice,
                    second: TestCredentials.dave
                )

                let second = try await Self.buildSecondAliceRosterClient(harness: harness)

                // Register cleanup before any roster mutation.
                harness.addCleanup { _ = try? await aliceRoster.removeContact(jid: daveBareJID) }

                // A roster item for Dave with no subscription either way, so a stray subscription request would reach him.
                _ = try await aliceRoster.addContact(jid: daveBareJID)
                try await alice.waitForCondition({ @MainActor in
                    rosterService.contact(jidString: daveBareJID.description, accountID: alice.accountID) != nil
                }, timeout: TestTimeout.event)
                let contact = try #require(rosterService.contact(jidString: daveBareJID.description, accountID: alice.accountID))

                let name = "Dave-\(UUID().uuidString.prefix(8))"
                let group = "Group-\(UUID().uuidString.prefix(8))"
                let outcome = try await rosterService.updateContact(
                    contact, name: name, groups: [group], clearsAlias: false, accountID: alice.accountID
                )
                #expect(outcome.isComplete)

                let pushed = try await TestHarness.waitForRawEvent(in: second.events) { event -> RosterItem? in
                    if case let .rosterUpdated(update) = event, case let .delta(item) = update.contents,
                       item.jid == daveBareJID, item.name == name {
                        return item
                    }
                    return nil
                }
                #expect(pushed.groups == [group])

                let updated = try #require(rosterService.contact(jidString: daveBareJID.description, accountID: alice.accountID))
                #expect(updated.subscription == .none)
                #expect(!updated.isPendingSubscription)

                await #expect(throws: TestHarnessError.timeout) {
                    _ = try await dave.waitForEvent(matching: { event in
                        if case let .presenceSubscriptionRequest(from) = event, from == aliceBareJID { return true }
                        return false
                    }, timeout: TestTimeout.subscriptionRequestProbe)
                }
            }
        }

        // MARK: - Helpers

        /// Shares the sender's status with `jid`, which has not asked to see it. Where the test server offers
        /// pre-approval, expects the pre-approval to go out and returns the contact once the server's roster push marks
        /// it pre-approved. Elsewhere, expects the share to be refused, checks with `expectNothingShared` that nothing
        /// went out, and returns nil. `recipient` is the account behind `jid`, when the test has one.
        @MainActor
        private static func shareStatusBeforeAsked(
            with jid: BareJID,
            from sender: SubscriptionEndpoint,
            recipient: SubscriptionEndpoint? = nil,
            harness: TestHarness
        ) async throws -> Contact? {
            let rosterService = harness.environment.rosterService
            let accountID = sender.account.accountID
            guard TestCredentials.isPreApprovalAvailable else {
                do {
                    let result = try await rosterService.shareStatus(jidString: jid.description, accountID: accountID)
                    Issue.record("Expected the share to be refused, got \(result)")
                } catch RosterService.RosterServiceError.preApprovalUnavailable {}
                try await expectNothingShared(with: jid, from: sender, recipient: recipient, harness: harness)
                return nil
            }

            try #require(
                sender.roster.supportsPreApproval,
                "DUCKO_TEST_PRE_APPROVAL is on, but the test server does not advertise urn:xmpp:features:pre-approval"
            )
            #expect(try await rosterService.shareStatus(jidString: jid.description, accountID: accountID) == .preApprovalSent)
            try await sender.account.waitForCondition({ @MainActor in
                rosterService.contact(jidString: jid.description, accountID: accountID)?.isPreApproved == true
            }, timeout: TestTimeout.event)
            let contact: Contact = try #require(rosterService.contact(jidString: jid.description, accountID: accountID))
            return contact
        }

        /// Checks that a refused share sent nothing: the sender's roster never marks `jid` pre-approved, and a message
        /// sent after the refusal reaches `recipient` with no approval before it. Stanzas between two entities arrive
        /// in order (RFC 6120 §10.1), so that message rules out a stray `subscribed`.
        @MainActor
        private static func expectNothingShared(
            with jid: BareJID,
            from sender: SubscriptionEndpoint,
            recipient: SubscriptionEndpoint?,
            harness: TestHarness
        ) async throws {
            let rosterService = harness.environment.rosterService
            let accountID = sender.account.accountID
            await #expect(throws: TestHarnessError.timeout) {
                try await sender.account.waitForCondition({ @MainActor in
                    rosterService.contact(jidString: jid.description, accountID: accountID)?.isPreApproved == true
                }, timeout: TestTimeout.subscriptionRequestProbe)
            }

            guard let recipient else { return }
            let senderJID = sender.jid
            let body = "after-refused-share-\(UUID().uuidString.prefix(8))"
            let chat = try await harness.module(ChatModule.self, for: sender.credential.label)
            try await chat.sendMessage(to: .bare(recipient.jid), body: body)
            let received = try await recipient.account.collectEvents(until: { event in
                if case let .messageReceived(message) = event, message.body == body { return true }
                return false
            })
            #expect(!received.contains { event in
                if case let .presenceSubscriptionApproved(from) = event { return from == senderJID }
                return false
            })
        }

        /// Builds a second alice connection with RosterModule, and returns once it has its roster. A server sends roster
        /// pushes only to the resources that requested the roster.
        @MainActor
        private static func buildSecondAliceRosterClient(harness: TestHarness) async throws -> XMPPClient {
            let client = try await harness.buildStandaloneClient(
                for: TestCredentials.alice, resource: "roster2", modules: [RosterModule()]
            )
            try await TestHarness.waitForRawEvent(in: client.events) { event in
                if case let .rosterUpdated(update) = event, update.origin == .initial { return true }
                return false
            }
            return client
        }
    }
}
