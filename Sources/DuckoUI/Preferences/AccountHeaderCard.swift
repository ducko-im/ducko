import DuckoCore
import SwiftUI

/// The top of the Accounts detail: the account's avatar, name, address and connection status, with Connect or
/// Disconnect. A Connect that fails shows its error in the status line, or below it when the status line doesn't.
struct AccountHeaderCard: View {
    @Environment(AppEnvironment.self) private var environment
    let account: Account
    @State private var connectError: String?

    private var connectionState: AccountService.ConnectionState? {
        environment.accountService.connectionStates[account.id]
    }

    /// Whether the status line already shows the failure of the connection.
    private var isShowingError: Bool {
        if case .error = connectionState { return true }
        return false
    }

    var body: some View {
        let name = environment.ownName(of: account)
        Section {
            HStack(spacing: 12) {
                AvatarView(imageData: environment.profileService.ownProfile(for: account.id)?.photoData, name: name, address: account.jid.description, size: 56)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.headline)
                        .singleLine()
                    Text(account.jid.description)
                        .foregroundStyle(.secondary)
                        .singleLine()
                    AccountStatusLine(state: connectionState)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                connectionButton
            }

            if let connectError, !isShowingError {
                Text(connectError)
                    .inlineErrorText()
            }
        }
    }

    @ViewBuilder
    private var connectionButton: some View {
        switch connectionState {
        case .connected, .connecting:
            Button("Disconnect") {
                connectError = nil
                Task {
                    await environment.accountService.disconnect(accountID: account.id)
                }
            }
        case .disconnected, .error, .none:
            Button("Connect") {
                connectError = nil
                Task {
                    do {
                        try await environment.accountService.connect(accountID: account.id)
                    } catch is CancellationError {
                        return
                    } catch {
                        connectError = error.localizedDescription
                    }
                }
            }
        }
    }
}
