import DuckoCore
import SwiftUI

/// Chooses which enabled account a sheet acts for; with a single enabled account it shows nothing. The sheet keeps
/// the selection on an enabled account with `enabledAccountSelection`.
struct AccountPicker: View {
    @Environment(AppEnvironment.self) private var environment
    @Binding var selection: UUID?
    let accessibilityID: String

    var body: some View {
        let accounts = environment.accountService.enabledAccounts
        if accounts.count > 1 {
            Picker("Account", selection: $selection) {
                ForEach(accounts) { account in
                    Text(account.displayTitle).tag(account.id as UUID?)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier(accessibilityID)
        }
    }
}
