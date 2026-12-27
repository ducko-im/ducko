import DuckoCore
import DuckoXMPP
import Foundation
import Testing

extension DuckoIntegrationTests.ProtocolLayer {
    @MainActor
    struct CallTests {
        /// Each side is an app of its own, since one app holds one call at a time.
        @Test func `A call rings on both of bob's devices, and the second stops when the first accepts`() async throws {
            try await Self.withDevice(of: TestCredentials.alice) { alice in
                try await Self.withDevice(of: TestCredentials.bob) { first in
                    try await Self.withDevice(of: TestCredentials.bob) { second in
                        try await alice.calls.startCall(with: TestCredentials.bob.jid, accountID: alice.accountID)
                        try await alice.waitUntil { $0.current?.phase == .peerRinging }
                        try await first.waitUntil { $0.ringingCall != nil }
                        try await second.waitUntil { $0.ringingCall != nil }

                        try await first.calls.accept(#require(first.calls.ringingCall).id)
                        try await second.waitUntil { $0.calls.isEmpty }
                        #expect(second.calls.lastEnded?.record.outcome == .answeredElsewhere)
                        for side in [alice, first] {
                            try await side.waitUntil { $0.current?.phase == .live }
                        }

                        try alice.calls.hangUp(#require(alice.calls.current).id)
                        try await first.waitUntil { $0.calls.isEmpty }
                        #expect(first.calls.lastEnded?.record.outcome == .answered)
                    }
                }
            }
        }

        @Test func `A call goes on over a dropped and resumed stream, and what was sent meanwhile arrives`() async throws {
            let relay = ConnectionRelay()
            try await Self.withDevice(of: TestCredentials.alice, through: relay) { alice in
                try await Self.withDevice(of: TestCredentials.bob) { bob in
                    try await alice.calls.startCall(with: TestCredentials.bob.jid, accountID: alice.accountID)
                    try await bob.waitUntil { $0.ringingCall != nil }
                    try await bob.calls.accept(#require(bob.calls.ringingCall).id)
                    for side in [alice, bob] {
                        try await side.waitUntil { $0.current?.phase == .live }
                    }

                    async let disconnected = alice.account.waitForEvent { if case .disconnected = $0 { true } else { false } }
                    async let resumed = alice.account.waitForEvent(
                        matching: { if case .streamResumed = $0 { true } else { false } }, timeout: TestTimeout.streamResume
                    )
                    await relay.dropConnections()
                    _ = try await disconnected
                    alice.engine.media?.find(address: "192.0.2.1")
                    bob.engine.media?.find(address: "192.0.2.2")
                    _ = try await resumed

                    try await alice.waitUntil { _ in alice.engine.media?.knows(address: "192.0.2.2") == true }
                    try await bob.waitUntil { _ in bob.engine.media?.knows(address: "192.0.2.1") == true }
                    let call = try #require(alice.calls.current)
                    #expect(call.phase == .live && !call.isDetached)

                    try bob.calls.hangUp(#require(bob.calls.current).id)
                    try await alice.waitUntil { $0.calls.isEmpty }
                    #expect(alice.calls.lastEnded?.record.outcome == .answered)
                    #expect(alice.calls.lastEnded?.record.problem == nil)
                }
            }
        }

        // MARK: - Relays

        @Test(.enabled(if: TestCredentials.isRelayAvailable, TestCredentials.relayUnavailable))
        func `The server names its relay and gives credentials for it`() async throws {
            try await TestHarness.withHarness { harness in
                let services = try await Self.services(of: TestCredentials.alice, in: harness)
                let relay = try #require(services.first { $0.type == .turn })
                #expect(relay.credentials?.expires != nil)
                #expect(services.contains { $0.type == .stun && $0.host == relay.host })
            }
        }

        @Test(.enabled(if: TestCredentials.isServerWithoutRelayAvailable, TestCredentials.serverWithoutRelayUnavailable))
        func `A server without a relay is asked and names none`() async throws {
            try await TestHarness.withHarness { harness in
                let services = try await Self.services(of: TestCredentials.erin, in: harness, port: TestCredentials.noRelayPort)
                #expect(services.isEmpty)
            }
        }

        private static func services(
            of credential: TestCredentials.Credential, in harness: TestHarness, port: UInt16? = nil
        ) async throws -> [ExternalServicesModule.Service] {
            let module = ExternalServicesModule()
            _ = try await harness.buildStandaloneSession(for: credential, resource: "services", port: port, modules: [module])
            return try await module.services()
        }

        // MARK: - Devices

        /// A signed-in app that takes calls.
        @MainActor
        private struct Device {
            let account: ConnectedAccount
            let calls: CallService
            let engine: SilentCallEngine

            var accountID: UUID {
                account.accountID
            }

            func waitUntil(_ condition: @MainActor @escaping (CallService) -> Bool) async throws {
                try await account.waitForCondition({ [calls] in condition(calls) }, timeout: TestTimeout.call)
            }
        }

        /// Runs `body` with a device of its own signed in as `credential`, through `relay` when one is given.
        private static func withDevice(
            of credential: TestCredentials.Credential, through relay: ConnectionRelay? = nil, _ body: (Device) async throws -> Void
        ) async throws {
            let engine = SilentCallEngine()
            try await TestHarness.withHarness(callEngine: engine) { harness in
                var endpoints: [String: (host: String, port: Int)] = [:]
                if let relay {
                    // Cutting the relay drops the device as a lost network does.
                    harness.addCleanup { await relay.stop() }
                    let server = try harness.jid(for: credential).domainPart
                    endpoints[credential.label] = try await (host: "127.0.0.1", port: Int(relay.start(forwardingTo: server, port: TestCredentials.clientPort)))
                }
                try await harness.setUp(accounts: [credential.label: credential], endpoints: endpoints)
                let account = try #require(harness.accounts[credential.label])
                try await body(Device(account: account, calls: harness.environment.callService, engine: engine))
            }
        }
    }
}
