import DuckoXMPP
import Foundation
import Testing

extension DuckoIntegrationTests.CLILayer {
    struct CLICallTests {
        @Test
        @MainActor func `REPL /calls lists an incoming call, and /decline-call tells the caller`() async throws {
            try await TestHarness.withHarness { harness in
                let alice = try await CallPeer(TestCredentials.alice, in: harness)
                let bobJID = try harness.jid(for: TestCredentials.bob)

                try await CLIProcess.withProcess { bobCLI in
                    let session = try await REPLSession.start(cli: bobCLI, credentials: TestCredentials.bob, arguments: ["--output", "plain"])
                    await bobCLI.addCleanup { await session.terminate() }

                    let id = await alice.call(bobJID)
                    _ = try await session.waitForOutput(containing: "Incoming audio call")

                    try await session.send("/calls")
                    _ = try await session.waitForOutput(containing: "<- \(TestCredentials.alice.jid): Audio call, waiting for an answer (id: \(id))")

                    try await session.send("/decline-call")
                    _ = try await session.waitForOutput(containing: "Declined the call from \(TestCredentials.alice.jid).")
                    let reason = try await alice.receivedCallMessage { sender, message -> CallEndReason? in
                        guard case let .reject(reason, _) = message.action, message.id == id, sender.bareJID == bobJID else { return nil }
                        return reason
                    }
                    #expect(reason.condition == .decline)
                }
            }
        }
    }
}
