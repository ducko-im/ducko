import Foundation

public extension AccountService {
    /// Moves an account to `index` in the account order. An index past either end moves it to that end. `accounts` shows
    /// the new order at once, then reloads from the store, which puts back the stored order when the write fails.
    func moveAccount(_ accountID: UUID, to index: Int) async throws {
        guard let current = accounts.firstIndex(where: { $0.id == accountID }) else {
            throw AccountServiceError.accountNotFound(accountID)
        }
        var reordered = accounts
        let account = reordered.remove(at: current)
        reordered.insert(account, at: min(max(index, 0), reordered.count))
        accounts = reordered
        do {
            try await store.setAccountOrder(accounts.map(\.id))
        } catch {
            try? await loadAccounts()
            throw error
        }
        try await loadAccounts()
    }
}
