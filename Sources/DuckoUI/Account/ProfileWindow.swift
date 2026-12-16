import DuckoCore
import SwiftUI

/// The My Profile window for one account. The form scrolls inside a fixed width.
public struct ProfileWindow: View {
    @Environment(AppEnvironment.self) private var environment
    private let ref: ProfileWindowRef

    public init(ref: ProfileWindowRef) {
        self.ref = ref
    }

    public var body: some View {
        content
            .frame(width: 400)
            .frame(minHeight: 480, idealHeight: 600)
            .containerAccessibilityIdentifier(AccountIndicator.qualified(
                "profile-window", accountID: ref.accountID, qualify: true, accountService: environment.accountService
            ))
    }

    @ViewBuilder
    private var content: some View {
        if let account = environment.accountService.accounts.first(where: { $0.id == ref.accountID }) {
            ProfileEditView(account: account)
        } else {
            Text("This account no longer exists.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
