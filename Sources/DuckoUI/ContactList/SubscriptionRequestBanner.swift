import DuckoCore
import SwiftUI

struct SubscriptionRequestBanner: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var errorMessage: String?

    var body: some View {
        let accounts = environment.accountService.enabledAccounts
        let presenceService = environment.presenceService
        if accounts.contains(where: { !presenceService.pendingSubscriptionRequests(accountID: $0.id).isEmpty }) {
            VStack(spacing: 4) {
                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                        .font(.callout)
                        .padding(.horizontal, 12)
                }

                ForEach(accounts) { account in
                    ForEach(presenceService.pendingSubscriptionRequests(accountID: account.id), id: \.description) { jid in
                        requestRow(jidString: jid.description, account: account, showsAccount: accounts.count > 1)
                    }
                }
            }
            .padding(.vertical, 4)
            .background(.yellow.opacity(0.1))
        }
    }

    private func requestRow(jidString: String, account: Account, showsAccount: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 0) {
                Text("\(jidString) wants to subscribe")
                    .font(.callout)
                    .singleLine()
                if showsAccount {
                    Text("To \(account.displayTitle)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .singleLine()
                }
            }

            Spacer()

            Button("Accept") {
                approve(jidString: jidString, accountID: account.id)
            }
            .tint(.green)

            Button("Decline") {
                deny(jidString: jidString, accountID: account.id)
            }
            .tint(.red)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    private func approve(jidString: String, accountID: UUID) {
        Task {
            do {
                try await environment.rosterService.approveSubscription(
                    jidString: jidString,
                    accountID: accountID
                )
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func deny(jidString: String, accountID: UUID) {
        Task {
            do {
                try await environment.rosterService.denySubscription(
                    jidString: jidString,
                    accountID: accountID
                )
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
