import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// A fingerprint written after the account was read keeps the settings stored since.
@MainActor
struct AccountServiceFingerprintTests {
    private let store = MockPersistenceStore()
    private let transport = MockTransport()
    private let service: AccountService

    init() {
        self.service = makeAccountService(store: store, clientFactory: MockXMPPClientFactory(transport: transport))
    }

    private func connect(storedFingerprint: String?, serverFingerprint: String) async throws -> UUID {
        let account = Account(
            id: UUID(), jid: BareJID.parse("alice@example.com")!, isEnabled: true, connectOnLaunch: false,
            certificateFingerprint: storedFingerprint, createdAt: Date()
        )
        await store.addAccount(account)
        try await service.loadAccounts()
        await transport.setTLSInfo(TLSInfo(protocolVersion: "TLS 1.3", cipherSuite: nil, certificateSHA256: serverFingerprint))
        try await driveMockTLSConnect(service, accountID: account.id, transport: transport)
        return account.id
    }

    @Test(.timeLimit(.minutes(1)))
    func `Trusting a new certificate keeps a setting stored before its write`() async throws {
        let id = try await connect(storedFingerprint: "old", serverFingerprint: "new")
        try #require(service.certificateWarnings[id] != nil)

        service.trustNewCertificate(for: id)
        try await store.updateAccountSetting(.displayName("Alice"), accountID: id)
        try await eventually { service.accounts.first?.certificateFingerprint == "new" }

        let stored = try #require(try await store.fetchAccounts().first)
        #expect(stored.certificateFingerprint == "new")
        #expect(stored.displayName == "Alice")
        await service.disconnect(accountID: id)
    }

    @Test(.timeLimit(.minutes(1)))
    func `The first certificate seen keeps a setting stored while its write was pending`() async throws {
        let write = (entered: AsyncSemaphore(), release: AsyncSemaphore())
        await store.installCertificateFingerprintWriteGate(entered: write.entered, release: write.release)
        let id = try await connect(storedFingerprint: nil, serverFingerprint: "first")

        try #require(try await boundedOutcome { await write.entered.wait() } != nil)
        try await store.updateAccountSetting(.displayName("Alice"), accountID: id)
        await write.release.signal()
        try await eventually { service.accounts.first?.certificateFingerprint == "first" }

        let stored = try #require(try await store.fetchAccounts().first)
        #expect(stored.certificateFingerprint == "first")
        #expect(stored.displayName == "Alice")
        await service.disconnect(accountID: id)
    }
}
