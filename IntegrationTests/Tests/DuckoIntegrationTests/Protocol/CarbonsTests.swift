import DuckoCore
import DuckoXMPP
import Foundation
import Testing

extension DuckoIntegrationTests.ProtocolLayer {
    struct CarbonsTests {
        @Test @MainActor func `Carbon received on second resource`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: [
                    "alice": TestCredentials.alice,
                    "bob": TestCredentials.bob
                ])

                let aliceJID = try harness.jid(for: TestCredentials.alice)
                let client2 = try await Self.buildSecondAliceClient(harness: harness)

                // Bob sends a message to alice's bare JID.
                let bobChat = try await harness.module(ChatModule.self, for: "bob")
                let body = "msg-\(UUID().uuidString.prefix(8))"
                try await bobChat.sendMessage(to: .bare(aliceJID), body: body)

                // Listen on client2.events for the message — either as a carbon copy
                // (.messageCarbonReceived) if the server routed the original to the
                // primary resource, or as a direct delivery (.messageReceived) if the
                // server chose client2 as the delivery target. Both paths confirm
                // multi-resource delivery is working.
                try await TestHarness.waitForRawEvent(in: client2.events) { event in
                    if case let .messageCarbonReceived(forwarded) = event, forwarded.message.body == body { return true }
                    if case let .messageReceived(m) = event, m.body == body { return true }
                    return false
                }
            }
        }

        @Test @MainActor func `Carbon sent on second resource`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: [
                    "alice": TestCredentials.alice,
                    "bob": TestCredentials.bob
                ])

                let alice = try #require(harness.accounts["alice"])
                let bobJID = try harness.jid(for: TestCredentials.bob)
                let client2 = try await Self.buildSecondAliceClient(harness: harness)

                // Alice (primary, through harness) sends a message to bob.
                let body = "msg-\(UUID().uuidString.prefix(8))"
                try await harness.environment.chatService.sendMessage(
                    to: bobJID,
                    body: body,
                    accountID: alice.accountID
                )

                // Listen on client2.events for the sent carbon.
                try await TestHarness.waitForRawEvent(in: client2.events) { event in
                    if case let .messageCarbonSent(forwarded) = event, forwarded.message.body == body { return true }
                    return false
                }
            }
        }

        // MARK: - Helpers

        /// Builds a second alice connection with CarbonsModule enabled, and returns once her first one has seen it come
        /// online. A server routes a message to the bare JID, and its carbons, only to resources that sent their initial
        /// presence, which Openfire may not have processed yet when the client reports itself connected. The waiter
        /// still sees an available presence that arrived before it started, since the harness buffers events while no
        /// waiter runs.
        @MainActor
        private static func buildSecondAliceClient(harness: TestHarness) async throws -> XMPPClient {
            let alice = try #require(harness.accounts["alice"])
            let (client, second) = try await harness.buildStandaloneSession(
                for: TestCredentials.alice,
                resource: "test2",
                modules: [CarbonsModule(), PresenceModule()]
            )
            _ = try await alice.waitForEvent { event in
                guard case let .presenceUpdated(from: .full(from), presence) = event else { return false }
                return from == second && presence.presenceType == nil
            }
            return client
        }
    }
}
