import DuckoCore
import SwiftUI

/// An account in the Accounts list: its avatar, name and connection status. Move Up and Move Down are in its context
/// menu, disabled where the account can't move that way. They are also in its accessibility actions, left out there
/// instead.
struct AccountListRow: View {
    @Environment(AppEnvironment.self) private var environment
    let account: Account
    /// Moves the account one place up, or nil when it is first.
    let moveUp: (() -> Void)?
    /// Moves the account one place down, or nil when it is last.
    let moveDown: (() -> Void)?

    var body: some View {
        let name = environment.ownName(of: account)
        HStack(spacing: 8) {
            AvatarView(imageData: environment.profileService.ownProfile(for: account.id)?.photoData, name: name, address: account.jid.description, size: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .singleLine()
                AccountStatusLine(state: environment.accountService.connectionStates[account.id])
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("account-row-\(account.jid)")
        .contextMenu {
            Button("Move Up") { moveUp?() }
                .disabled(moveUp == nil)
            Button("Move Down") { moveDown?() }
                .disabled(moveDown == nil)
        }
        .accessibilityActions {
            if let moveUp {
                Button("Move Up", action: moveUp)
            }
            if let moveDown {
                Button("Move Down", action: moveDown)
            }
        }
    }
}
