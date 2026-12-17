import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private struct SettingWriteError: Error {}

@MainActor
struct AccountServiceSettingsTests {
    private let store = MockPersistenceStore()
    private let account = Account(id: UUID(), jid: BareJID.parse("alice@example.com")!, isEnabled: true, connectOnLaunch: false, createdAt: Date())

    private func makeLoadedService(clientFactory: any XMPPClientFactory = DefaultXMPPClientFactory()) async throws -> AccountService {
        await store.addAccount(account)
        let service = makeAccountService(store: store, clientFactory: clientFactory)
        try await service.loadAccounts()
        return service
    }

    @Test
    func `Two settings written back to back are both stored and shown`() async throws {
        let service = try await makeLoadedService()

        let naming = Task { try await service.applySetting(.displayName("Alice"), to: account.id) }
        let securing = Task { try await service.applySetting(.requireTLS(false), to: account.id) }
        try await naming.value
        try await securing.value

        let stored = try #require(try await store.fetchAccounts().first)
        #expect(stored.displayName == "Alice")
        #expect(!stored.requireTLS)
        #expect(service.accounts.first?.displayName == "Alice")
        #expect(service.accounts.first?.requireTLS == false)
    }

    @Test
    func `A failed setting write shows the stored accounts again and rethrows`() async throws {
        let service = try await makeLoadedService()
        try await store.setAllowsPLAIN(true, accountID: account.id)
        await store.setAccountSettingWriteError(SettingWriteError())

        await #expect(throws: SettingWriteError.self) {
            try await service.applySetting(.displayName("Alice"), to: account.id)
        }

        #expect(service.accounts.first?.allowsPLAIN == true)
        #expect(service.accounts.first?.displayName == nil)
    }

    /// Preferences can connect a disabled account by hand. Its chats then stay until the user disconnects it, so no
    /// reconnect or failed sign-in closes their tabs, drafts included.
    @Test
    func `A disabled account shows its chats from a connect by hand until it is disconnected`() async throws {
        let service = try await makeLoadedService()
        #expect(service.showsChats(of: account.id))
        #expect(!service.showsChats(of: UUID()))

        try await service.applySetting(.isEnabled(false), to: account.id)
        #expect(!service.showsChats(of: account.id))

        service.connectionResources[account.id] = AccountService.AccountConnectionResources()
        service.connectionStates[account.id] = .error("Temporary sign-in failure")
        #expect(service.showsChats(of: account.id))

        await service.disconnect(accountID: account.id)
        #expect(!service.showsChats(of: account.id))
    }

    @Test
    func `Disabling an account runs the disable hook, and enabling it again does not`() async throws {
        let service = try await makeLoadedService()
        var disabledIDs: [UUID] = []
        service.onAccountDisabled = { disabledIDs.append($0) }

        try await service.applySetting(.isEnabled(false), to: account.id)
        #expect(disabledIDs == [account.id])
        #expect(service.accounts.first?.isEnabled == false)

        try await service.applySetting(.isEnabled(true), to: account.id)
        #expect(disabledIDs == [account.id])
        #expect(service.accounts.first?.isEnabled == true)
    }

    @Test
    func `A setting whose write succeeds does not throw when the reload after it fails`() async throws {
        let service = try await makeLoadedService()
        await store.setFetchAccountsError(SettingWriteError())

        try await service.applySetting(.displayName("Alice"), to: account.id)

        await store.setFetchAccountsError(nil)
        let stored = try #require(try await store.fetchAccounts().first)
        #expect(stored.displayName == "Alice")
    }

    @Test
    func `Disabling a connected account runs the disable hook after the teardown`() async throws {
        let transport = MockTransport()
        let service = try await makeLoadedService(clientFactory: MockXMPPClientFactory(transport: transport))
        var disabledIDs: [UUID] = []
        service.onAccountDisabled = { disabledIDs.append($0) }
        _ = try await driveMockConnect(service, accountID: account.id, transport: transport)

        try await service.applySetting(.isEnabled(false), to: account.id)

        #expect(disabledIDs == [account.id])
        #expect(service.accounts.first?.isEnabled == false)
    }

    @Test
    func `A connect made while a disable tears down the session keeps the new session's roster`() async throws {
        let first = MockTransport()
        let second = MockTransport()
        let vendor = TransportVendor([first, second])
        let service = try await makeLoadedService(clientFactory: MockXMPPClientFactory(transportForAccount: { _ in vendor.next() }))
        var disabledIDs: [UUID] = []
        service.onAccountDisabled = { disabledIDs.append($0) }
        _ = try await driveMockConnect(service, accountID: account.id, transport: first)
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await first.installDisconnectGate(entered: entered, release: release)

        let disabling = Task { try await service.applySetting(.isEnabled(false), to: account.id) }
        let parked = try await boundedOutcome { await entered.wait() }
        try #require(parked != nil, "the disable never reached the transport teardown")
        _ = try await driveMockConnect(service, accountID: account.id, transport: second)
        await release.signal()
        try await disabling.value

        #expect(disabledIDs.isEmpty)
        #expect(service.connectedClient(for: account.id) != nil)
        await service.disconnect(accountID: account.id)
    }

    @Test
    func `Enabling an account again while its disable tears down the session skips the disable hook`() async throws {
        let transport = MockTransport()
        let service = try await makeLoadedService(clientFactory: MockXMPPClientFactory(transport: transport))
        var disabledIDs: [UUID] = []
        service.onAccountDisabled = { disabledIDs.append($0) }
        _ = try await driveMockConnect(service, accountID: account.id, transport: transport)
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await transport.installDisconnectGate(entered: entered, release: release)

        let disabling = Task { try await service.applySetting(.isEnabled(false), to: account.id) }
        let parked = try await boundedOutcome { await entered.wait() }
        try #require(parked != nil, "the disable never reached the transport teardown")
        try await service.applySetting(.isEnabled(true), to: account.id)
        await release.signal()
        try await disabling.value

        #expect(disabledIDs.isEmpty)
        #expect(service.accounts.first?.isEnabled == true)
    }
}
