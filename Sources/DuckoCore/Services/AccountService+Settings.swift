import Foundation

public extension AccountService {
    /// Saves one account setting, leaving the account's other settings as stored, then reloads `accounts` from the store,
    /// also when the write fails. Throws only when the write fails. A failed reload after a successful write leaves
    /// `accounts` as it was, except that a disabled account is marked disabled there. Disabling the account disconnects
    /// it.
    func applySetting(_ change: AccountSettingChange, to accountID: UUID) async throws {
        do {
            try await store.updateAccountSetting(change, accountID: accountID)
        } catch {
            try? await loadAccounts()
            throw error
        }
        guard case .isEnabled(false) = change else {
            try? await loadAccounts()
            return
        }
        await disconnect(accountID: accountID)
        let enabledAgain: Bool
        do {
            try await loadAccounts()
            enabledAgain = accounts.first { $0.id == accountID }?.isEnabled == true
        } catch {
            enabledAgain = false
        }
        // A connect, or a re-enable the reload saw, made while the teardown suspended owns the account now, and the hook
        // would purge its roster. A failed reload counts as still disabled.
        guard connectionResources[accountID] == nil, !enabledAgain else { return }
        // In the same turn as the hook, so a load that starts afterwards reads the account as disabled even when the
        // reload above failed.
        if let index = accounts.firstIndex(where: { $0.id == accountID }) {
            accounts[index].isEnabled = false
        }
        onAccountDisabled?(accountID)
    }
}
