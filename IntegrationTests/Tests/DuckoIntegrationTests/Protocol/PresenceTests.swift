import DuckoCore
import DuckoXMPP
import Foundation
import Testing

extension DuckoIntegrationTests.ProtocolLayer {
    struct PresenceTests {
        // MARK: - Shared Helper

        /// Sets up Alice and Bob with a one-directional presence subscription:
        /// Bob subscribes to Alice, Alice approves, so Alice's broadcasts reach Bob.
        ///
        /// Per RFC 6121 §4.5.2, Alice's server routes her presence to contacts with
        /// `subscription='from'` or `'both'`. Bob sending the subscribe request puts
        /// `subscription='from'` on Alice's side after approval.
        @MainActor
        private static func setUpBobSubscribedToAlice(_ harness: TestHarness) async throws {
            try await harness.setUp(accounts: [
                "alice": TestCredentials.alice,
                "bob": TestCredentials.bob
            ])

            let bob = try #require(harness.accounts["bob"])
            let aliceEndpoint = try await SubscriptionEndpoint.resolve(credential: TestCredentials.alice, on: harness)
            let bobEndpoint = try await SubscriptionEndpoint.resolve(credential: TestCredentials.bob, on: harness)

            // Conditional cleanup registered via `onMutationDetected` so a
            // failure during `approve` or the fatal approval-push wait still
            // tears down the just-mutated subscription. See
            // `SubscriptionDance.subscribeAndApprove`.
            try await SubscriptionDance.subscribeAndApproveInHarness(
                requester: bobEndpoint,
                approver: aliceEndpoint,
                onMutationDetected: {
                    harness.addCleanup { _ = try? await bobEndpoint.roster.removeContact(jid: aliceEndpoint.jid) }
                    harness.addCleanup { _ = try? await aliceEndpoint.roster.removeContact(jid: bobEndpoint.jid) }
                }
            )

            // RFC 6121 §3.1.5/§3.1.6: after `<presence type="subscribed">` is
            // delivered, Alice's server still has work to do (roster push, current
            // presence to Bob). `.presenceSubscriptionApproved` is not a routing
            // barrier — Alice's next broadcast can race that flow and be silently
            // dropped because Bob's roster entry isn't yet `from`/`both` server-side.
            // Drive a unique sentinel broadcast through the live path and wait for
            // Bob to observe it; only then is the route proven settled for the test.
            let alicePresence = try await harness.module(PresenceModule.self, for: "alice")
            let warmup = "warmup-\(UUID().uuidString.prefix(8))"
            try await alicePresence.broadcastPresence(show: nil, status: warmup)
            _ = try await bob.waitForEvent { event in
                if case let .presenceUpdated(from: _, presence) = event,
                   presence.status == warmup,
                   presence.presenceType == nil {
                    return true
                }
                return false
            }
        }

        // MARK: - Tests

        @Test @MainActor func `Broadcasting available presence is observed by a subscribed peer`() async throws {
            try await TestHarness.withHarness { harness in
                try await Self.setUpBobSubscribedToAlice(harness)

                let bob = try #require(harness.accounts["bob"])
                let alicePresence = try await harness.module(PresenceModule.self, for: "alice")
                let status = "available-\(UUID().uuidString.prefix(8))"
                try await alicePresence.broadcastPresence(show: nil, status: status)

                _ = try await bob.waitForEvent { event in
                    if case let .presenceUpdated(from: _, presence) = event,
                       presence.status == status,
                       presence.presenceType == nil {
                        return true
                    }
                    return false
                }
            }
        }

        @Test @MainActor func `Status message round-trips`() async throws {
            try await TestHarness.withHarness { harness in
                try await Self.setUpBobSubscribedToAlice(harness)

                let bob = try #require(harness.accounts["bob"])
                let alicePresence = try await harness.module(PresenceModule.self, for: "alice")
                let status = "my-status-\(UUID().uuidString.prefix(8))"
                try await alicePresence.broadcastPresence(show: nil, status: status)

                _ = try await bob.waitForEvent { event in
                    if case let .presenceUpdated(from: _, presence) = event,
                       presence.status == status {
                        return true
                    }
                    return false
                }
            }
        }

        @Test(arguments: [XMPPPresence.Show.chat, .away, .xa, .dnd])
        @MainActor func `Show states are propagated`(show: XMPPPresence.Show) async throws {
            try await TestHarness.withHarness { harness in
                try await Self.setUpBobSubscribedToAlice(harness)

                let bob = try #require(harness.accounts["bob"])
                let alicePresence = try await harness.module(PresenceModule.self, for: "alice")
                try await alicePresence.broadcastPresence(show: show)

                _ = try await bob.waitForEvent { event in
                    if case let .presenceUpdated(from: _, presence) = event,
                       presence.show == show {
                        return true
                    }
                    return false
                }
            }
        }

        @Test @MainActor func `Service setPresence updates myPresence and broadcasts`() async throws {
            try await TestHarness.withHarness { harness in
                try await Self.setUpBobSubscribedToAlice(harness)

                let alice = try #require(harness.accounts["alice"])
                let bob = try #require(harness.accounts["bob"])

                await harness.environment.presenceService.setPresence(
                    .away,
                    message: "afk",
                    accountID: alice.accountID
                )

                // Bob observes the broadcast.
                _ = try await bob.waitForEvent { event in
                    if case let .presenceUpdated(from: _, presence) = event,
                       presence.show == .away {
                        return true
                    }
                    return false
                }

                // Verify service-level state.
                try await alice.waitForCondition({ @MainActor in
                    harness.environment.presenceService.myPresence == .away
                        && harness.environment.presenceService.myStatusMessage == "afk"
                }, timeout: TestTimeout.event)
            }
        }

        @Test @MainActor func `Service applyPresence offline disconnects the account`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: ["alice": TestCredentials.alice])

                let alice = try #require(harness.accounts["alice"])

                await harness.environment.presenceService.applyPresence(
                    .offline,
                    message: nil,
                    accountID: alice.accountID,
                    connect: { _ in },
                    disconnect: { id in
                        await harness.environment.accountService.disconnect(accountID: id)
                    }
                )

                try await alice.waitForCondition({ @MainActor in
                    harness.environment.presenceService.myPresence == .offline
                }, timeout: TestTimeout.event)

                try await alice.waitForCondition({ @MainActor in
                    if case .disconnected = harness.environment.accountService.connectionStates[alice.accountID] {
                        return true
                    }
                    return false
                }, timeout: TestTimeout.event)
            }
        }
    }
}
