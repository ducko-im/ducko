import DuckoXMPP
import Foundation
import Testing

extension DuckoIntegrationTests.UILayer {
    /// Calls to people outside the contact list, who may learn no address of the user's but the relay's.
    @Suite(.enabled(
        if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
        "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
    ))
    @MainActor
    struct UICallRelayTests {
        /// Both sides take the relay only, since neither has the other as a contact, so nothing else can connect them.
        @Test(.enabled(if: TestCredentials.isRelayAvailable && TestCredentials.isDaveAvailable, TestCredentials.relayUnavailable))
        func `Two people who are not contacts talk through the relay`() async throws {
            let (alice, dave) = (TestCredentials.alice, TestCredentials.dave)
            try await UISeededApp.withCallApps([alice, dave]) { apps in
                try await apps[0].waitForConnection()
                try await apps[1].waitForConnection()
                try await apps[1].openNewChat(with: alice.jid)
                try await Self.placeCall(to: dave, in: apps[0])

                // A stranger's call does not ring, but calling back answers it.
                try await apps[1].waitForText(/Calling you…/, underIdentifier: "message-list")
                try await apps[1].click(identifier: "call-button")
                for app in apps {
                    try await app.waitForRunningTime()
                }
                try await apps[0].click(identifier: "call-hang-up")
                try await apps[1].waitForLengthOfEndedCall(underIdentifier: "message-list")
            }
        }

        @Test(.enabled(if: TestCredentials.isRelayAvailable && TestCredentials.isDaveAvailable, TestCredentials.relayUnavailable))
        func `Someone who is not a contact learns the relay's address and no other`() async throws {
            try await TestHarness.withHarness { harness in
                let dave = try await CallPeer(TestCredentials.dave, in: harness)
                let relay = try await dave.relayHost()
                try await UISeededApp.withCallApps([TestCredentials.alice]) { apps in
                    try await apps[0].waitForConnection()
                    try await Self.placeCall(to: TestCredentials.dave, in: apps[0])
                    try await Self.answer(on: dave)

                    // The engine knows its own addresses before it hears from the relay, so they would have come first.
                    try await dave.receivedCandidate()
                    try await apps[0].click(identifier: "call-hang-up")
                    try await dave.receivedCallMessage { _, message in if case .finish = message.action { true } else { nil } }
                    let candidates = await dave.candidates
                    for candidate in candidates {
                        #expect(candidate.attribute("type") == "relay" && candidate.attribute("ip") == relay)
                        #expect(candidate.attribute("rel-addr") == nil && candidate.attribute("rel-port") == nil)
                    }
                }
            }
        }

        @Test(.enabled(if: TestCredentials.isRelayAvailable && TestCredentials.isDaveAvailable, TestCredentials.relayUnavailable))
        func `With the relay down, someone who is not a contact is given no address up to the end of the call`() async throws {
            try await TestHarness.withHarness { harness in
                let dave = try await CallPeer(TestCredentials.dave, in: harness)
                try await ShellCommand.withStoppedRelay {
                    try await UISeededApp.withCallApps([TestCredentials.alice]) { apps in
                        try await apps[0].waitForConnection()
                        try await Self.placeCall(to: TestCredentials.dave, in: apps[0])
                        try await Self.answer(on: dave)
                        // The call ends by itself, and until then the app could have announced an address.
                        try await apps[0].waitForText(/Connection lost/, underIdentifier: "message-list")
                    }
                    try await dave.receivedCallMessage { _, message in if case .finish = message.action { true } else { nil } }
                    #expect(dave.candidates.isEmpty)
                    let texts = dave.callStanzas.map(\.xmlString)
                    #expect(texts.allSatisfy { $0.firstMatch(of: /\d{1,3}(\.\d{1,3}){3}/) == nil })
                }
            }
        }

        @Test(.enabled(if: TestCredentials.isServerWithoutRelayAvailable, TestCredentials.serverWithoutRelayUnavailable))
        func `Without a relay Ducko asks first, and nothing reaches the other side before the user agrees`() async throws {
            let port = TestCredentials.noRelayPort
            try await TestHarness.withHarness { harness in
                let frank = try await CallPeer(TestCredentials.frank, in: harness, port: port)
                try await UISeededApp.withCallApps([TestCredentials.erin], port: port) { apps in
                    try await apps[0].waitForConnection()
                    try await Self.placeCall(to: TestCredentials.frank, in: apps[0])
                    let warning = "your server offers no relay"
                    try await apps[0].waitForAlert(/your server offers no relay/)
                    try await frank.awaitServer()
                    #expect(await frank.callStanzas.isEmpty)

                    try await apps[0].clickConfirmationDialogButton(dialogText: warning, buttonLabel: "Call Anyway")
                    try await frank.receivedCallMessage(timeout: TestTimeout.call) { _, message in
                        if case .propose = message.action { true } else { nil }
                    }
                    #expect(await frank.callStanzas.count == 1)
                    try await apps[0].click(identifier: "call-hang-up")
                }
            }
        }

        /// Opens a chat with `peer` and presses its call button.
        private static func placeCall(to peer: TestCredentials.Credential, in app: AppAccessor) async throws {
            try await app.openNewChat(with: peer.jid)
            try await app.waitForElement(identifier: "call-button", timeout: TestTimeout.call)
            try await app.click(identifier: "call-button")
        }

        /// Answers the call that reaches `peer` and waits for the session it is offered.
        private static func answer(on peer: CallPeer) async throws {
            let (caller, id) = try await peer.receivedCallMessage(timeout: TestTimeout.call) { sender, message in
                if case .propose = message.action { (sender, message.id) } else { nil }
            }
            peer.answer(id, from: caller)
            _ = try await peer.received(timeout: TestTimeout.call) { $0.child(named: "jingle")?.attribute("action") == "session-initiate" ? true : nil }
        }
    }
}
