import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// Features after TLS that offer `mechanisms`.
private func offering(_ mechanisms: [String]) -> String {
    let listed = mechanisms.map { "<mechanism>\($0)</mechanism>" }.joined()
    return "<stream:features><mechanisms xmlns='urn:ietf:params:xml:ns:xmpp-sasl'>\(listed)</mechanisms></stream:features>"
}

@MainActor
struct AccountServiceBrowserSignInCheckTests {
    private let transport = MockTransport()
    private let service: AccountService

    init() {
        self.service = makeAccountService(store: MockPersistenceStore())
        service.openRegistrationSession = { [transport] domain, host, port, from in
            try await RegistrationSession.open(domain: domain, host: host ?? domain, port: port, from: from, transport: transport)
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [(["SCRAM-SHA-1", "OAUTHBEARER"], true), (["SCRAM-SHA-1"], false)])
    func `The check reports the server's offer, naming the account after TLS, then closes the connection`(
        mechanisms: [String], offered: Bool
    ) async throws {
        let service = service
        let check = Task { await service.checkBrowserSignInOffered(address: "Alice@Example.com") }
        await negotiateRegistrationStream(on: transport, postTLSFeatures: offering(mechanisms))

        #expect(await check.value == offered)
        _ = try await sentStanza(on: transport, containing: "from=\"alice@example.com\"")
        try await eventually { await !transport.isConnected }
    }

    @Test
    func `A check whose connection fails reports no offer`() async {
        service.openRegistrationSession = { _, _, _, _ in
            throw XMPPRegistrationClient.RegistrationClientError.connectionFailed("unreachable")
        }

        #expect(await service.checkBrowserSignInOffered(address: "alice@example.com") == false)
    }

    @Test(arguments: ["", "example.com", "alice@", "alice@example.com/laptop"])
    func `An address that names no account opens no connection`(address: String) async {
        service.openRegistrationSession = { _, _, _, _ in
            Issue.record("A connection opened for \(address)")
            throw CancellationError()
        }

        #expect(await service.checkBrowserSignInOffered(address: address) == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func `A server that does not answer before the deadline reports no offer, and its connection is given up`() async throws {
        service.browserSignInCheckDeadline = .milliseconds(50)
        await transport.installConnectGate(entered: AsyncSemaphore(), release: AsyncSemaphore())

        #expect(await service.checkBrowserSignInOffered(address: "alice@example.com") == false)
        try await eventually { await transport.disconnectCount == 1 }
        #expect(await transport.isConnected == false)
    }
}
