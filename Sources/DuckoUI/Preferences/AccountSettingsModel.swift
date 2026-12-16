import DuckoCore
import Foundation
import Observation

/// Saves the Accounts detail's settings, each on its own, and keeps each account's last save failure. A failure outlives
/// selecting another account, and the account's next successful save clears it.
@MainActor @Observable
final class AccountSettingsModel {
    private(set) var errors: [UUID: String] = [:]

    /// Saves `change`, and returns whether it was saved.
    @discardableResult
    func apply(_ change: AccountSettingChange, to accountID: UUID, in accountService: AccountService) async -> Bool {
        await save(for: accountID) {
            try await accountService.applySetting(change, to: accountID)
        }
    }

    /// Saves whether a server that offers only PLAIN gets the password, and returns whether it was saved.
    @discardableResult
    func setAllowsPLAIN(_ allowed: Bool, for accountID: UUID, in accountService: AccountService) async -> Bool {
        await save(for: accountID) {
            try await accountService.setAllowsPLAIN(allowed, for: accountID)
        }
    }

    /// Saves the Display Name field's text, or nothing when the field already sent it.
    func commitDisplayName(_ draft: AccountFieldDraft, for accountID: UUID, in accountService: AccountService) async {
        guard let value = draft.takeCommit() else { return }
        if await !apply(.displayName(value.isEmpty ? nil : value), to: accountID, in: accountService) {
            draft.reset(to: storedAccount(accountID, in: accountService)?.displayName ?? "")
        }
    }

    /// Saves the Resource field's text, or nothing when the field already sent it.
    func commitResource(_ draft: AccountFieldDraft, for accountID: UUID, in accountService: AccountService) async {
        guard let value = draft.takeCommit() else { return }
        if await !apply(.resource(value.isEmpty ? nil : value), to: accountID, in: accountService) {
            draft.reset(to: storedAccount(accountID, in: accountService)?.resource ?? "")
        }
    }

    /// Saves the Server and Port fields together. A server without a port gets the default port, and clearing the server
    /// clears the port too. Nothing is saved while `AccountPortField.problem` reports one, or when neither field
    /// changed since it last sent.
    func commitEndpoint(
        host: AccountFieldDraft, port: AccountFieldDraft, for accountID: UUID, in accountService: AccountService
    ) async {
        let hostValue = host.trimmedText
        if hostValue.isEmpty, !host.lastCommitted.isEmpty {
            port.text = ""
        }
        guard AccountPortField.problem(host: host.text, port: port.text) == nil else { return }
        if !hostValue.isEmpty, port.trimmedText.isEmpty {
            port.text = String(AccountPortField.defaultPort)
        }
        let hostChanged = host.takeCommit() != nil
        let portChanged = port.takeCommit() != nil
        guard hostChanged || portChanged else { return }

        let change = AccountSettingChange.endpoint(
            host: hostValue.isEmpty ? nil : hostValue,
            port: hostValue.isEmpty ? nil : Int(port.lastCommitted)
        )
        if await !apply(change, to: accountID, in: accountService) {
            let stored = storedAccount(accountID, in: accountService)
            host.reset(to: stored?.host ?? "")
            port.reset(to: stored?.port.map(String.init) ?? "")
        }
    }

    private func save(for accountID: UUID, _ write: () async throws -> Void) async -> Bool {
        do {
            try await write()
            errors[accountID] = nil
            return true
        } catch {
            errors[accountID] = error.localizedDescription
            return false
        }
    }

    private func storedAccount(_ accountID: UUID, in accountService: AccountService) -> Account? {
        accountService.accounts.first { $0.id == accountID }
    }
}
