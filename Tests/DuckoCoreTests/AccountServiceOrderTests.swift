import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private struct OrderWriteError: Error {}

@MainActor
struct AccountServiceOrderTests {
    private let store = MockPersistenceStore()
    private let accounts = ["a@example.com", "b@example.com", "c@example.com"].map { jid in
        Account(id: UUID(), jid: BareJID.parse(jid)!, isEnabled: true, connectOnLaunch: false, createdAt: Date())
    }

    private func makeLoadedService() async throws -> AccountService {
        for account in accounts {
            await store.addAccount(account)
        }
        let service = makeAccountService(store: store)
        try await service.loadAccounts()
        return service
    }

    @Test
    func `moveAccount stores the new order and publishes it`() async throws {
        let service = try await makeLoadedService()

        try await service.moveAccount(accounts[2].id, to: 0)

        let expected = [accounts[2].id, accounts[0].id, accounts[1].id]
        #expect(service.accounts.map(\.id) == expected)
        #expect(try await store.fetchAccounts().map(\.id) == expected)
    }

    @Test(arguments: [(-1, 0), (7, 2)])
    func `moveAccount moves an account given an index past either end to that end`(_ index: Int, _ landsAt: Int) async throws {
        let service = try await makeLoadedService()

        try await service.moveAccount(accounts[1].id, to: index)

        #expect(service.accounts.firstIndex { $0.id == accounts[1].id } == landsAt)
    }

    @Test
    func `moveAccount shows the stored order again when the write fails`() async throws {
        let service = try await makeLoadedService()
        await store.setSetAccountOrderError(OrderWriteError())

        await #expect(throws: OrderWriteError.self) {
            try await service.moveAccount(accounts[2].id, to: 0)
        }

        #expect(service.accounts.map(\.id) == accounts.map(\.id))
    }

    @Test
    func `moveAccount refuses an account it does not list`() async throws {
        let service = try await makeLoadedService()

        await #expect(throws: AccountService.AccountServiceError.self) {
            try await service.moveAccount(UUID(), to: 0)
        }

        #expect(try await store.fetchAccounts().map(\.id) == accounts.map(\.id))
    }
}
