import DuckoCore
import SwiftUI

/// The selected account in Accounts preferences. Each setting is saved where it is shown: a toggle when clicked, a text
/// field on Return or when the focus leaves it, including when another account is selected. A failed save shows its
/// error and the stored value again.
struct AccountDetailView: View {
    @Environment(AppEnvironment.self) private var environment
    let account: Account
    let settings: AccountSettingsModel
    /// Called with the error of a password change that failed after its sheet was dismissed.
    let onPasswordChangeLateFailure: (any Error) -> Void
    @State private var displayName: AccountFieldDraft
    @State private var host: AccountFieldDraft
    @State private var port: AccountFieldDraft
    @State private var resource: AccountFieldDraft
    @State private var pendingEnabled: Bool?
    @State private var pendingConnectOnLaunch: Bool?
    @State private var browserSignIn = BrowserSignInState()
    @State private var isShowingChangePassword = false
    @State private var isUnregisterConfirmPresented = false
    @State private var unregisterError: String?
    @FocusState private var isDisplayNameFocused: Bool

    private var accountService: AccountService {
        environment.accountService
    }

    init(account: Account, settings: AccountSettingsModel, onPasswordChangeLateFailure: @escaping (any Error) -> Void) {
        self.account = account
        self.settings = settings
        self.onPasswordChangeLateFailure = onPasswordChangeLateFailure
        _displayName = State(initialValue: AccountFieldDraft(account.displayName ?? ""))
        _host = State(initialValue: AccountFieldDraft(account.host ?? ""))
        _port = State(initialValue: AccountFieldDraft(account.port.map(String.init) ?? ""))
        _resource = State(initialValue: AccountFieldDraft(account.resource ?? ""))
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                AccountHeaderCard(account: account)
                feedbackSection
                settingsSection
                AccountStatusCard(account: account)
                AccountAdvancedSection(account: account, settings: settings, host: host, port: port, resource: resource)
            }
            .formStyle(.grouped)

            bottomRow
        }
        // The detail is rebuilt for each selected account, so this saves an edit left in a field when another account
        // is selected, against the account the edit was for.
        .onDisappear(perform: commitFields)
        .sheet(isPresented: $isShowingChangePassword) {
            ChangePasswordSheet(accountID: account.id, onLateFailure: onPasswordChangeLateFailure)
        }
        .confirmationDialog("Unregister Account?", isPresented: $isUnregisterConfirmPresented) {
            Button("Unregister Account Only") {
                unregister(includeHistory: false)
            }
            Button("Unregister Account and Delete Chat History", role: .destructive) {
                unregister(includeHistory: true)
            }
        } message: {
            Text("This will permanently unregister your account from the server and remove it locally. You can also choose to delete all chat history. This action cannot be undone.")
        }
        .alert("Account Unregistration Failed", isPresented: Binding(
            get: { unregisterError != nil },
            set: { if !$0 { unregisterError = nil } }
        )) {
            Button("OK") { unregisterError = nil }
        } message: {
            if let unregisterError {
                Text(unregisterError)
            }
        }
    }

    // MARK: - Sections

    /// The account's last failed save, and the browser sign-in's failure or its client ID field.
    @ViewBuilder
    private var feedbackSection: some View {
        let error = settings.errors[account.id]
        if error != nil || browserSignIn.errorMessage != nil || browserSignIn.clientIDPrompt != nil {
            Section {
                if let error {
                    Text(error)
                        .inlineErrorText()
                        .accessibilityIdentifier("account-settings-error")
                }
                BrowserSignInFeedback(state: browserSignIn)
            }
        }
    }

    private var settingsSection: some View {
        Section {
            TextField("Display Name", text: $displayName.text, prompt: Text(account.jid.localPart ?? account.jid.domainPart))
                .focused($isDisplayNameFocused)
                .onSubmit(commitDisplayName)
                .onChange(of: isDisplayNameFocused) { _, focused in
                    if !focused { commitDisplayName() }
                }
                .accessibilityIdentifier("account-display-name-field")

            Toggle("Enabled", isOn: .pending($pendingEnabled, stored: account.isEnabled) { [settings, accountService, account] value in
                await settings.apply(.isEnabled(value), to: account.id, in: accountService)
            })
            .accessibilityIdentifier("account-enabled-toggle")

            Toggle(
                "Connect when Ducko opens",
                isOn: .pending($pendingConnectOnLaunch, stored: account.connectOnLaunch) { [settings, accountService, account] value in
                    await settings.apply(.connectOnLaunch(value), to: account.id, in: accountService)
                }
            )
            .accessibilityIdentifier("account-connect-on-launch-toggle")
        }
    }

    private var bottomRow: some View {
        let buttons = AccountDetailDisplay.bottomButtons(
            accountService.connectionStates[account.id], signInMethod: account.signInMethod
        )
        return HStack {
            Button("Unregister Account…") {
                isUnregisterConfirmPresented = true
            }
            .destructivePushButtonStyle()
            .disabled(!buttons.isUnregisterEnabled)
            .accessibilityIdentifier("account-unregister-button")

            Spacer()

            switch buttons.trailing {
            case let .changePassword(isEnabled):
                Button("Change Password…") {
                    isShowingChangePassword = true
                }
                .disabled(!isEnabled)
                .accessibilityIdentifier("account-change-password-button")
            case .signInWithBrowser:
                BrowserSignInControl(
                    label: "Sign In with Browser…",
                    identifier: "sso-detail-sign-in-button",
                    state: browserSignIn,
                    start: signInWithBrowser
                )
            }
        }
        .taskButtonRowPadding()
    }

    // MARK: - Actions

    private func commitDisplayName() {
        Task { await settings.commitDisplayName(displayName, for: account.id, in: accountService) }
    }

    private func commitFields() {
        let (settings, accountService, accountID) = (settings, accountService, account.id)
        let (displayName, host, port, resource) = (displayName, host, port, resource)
        Task {
            await settings.commitDisplayName(displayName, for: accountID, in: accountService)
            await settings.commitEndpoint(host: host, port: port, for: accountID, in: accountService)
            await settings.commitResource(resource, for: accountID, in: accountService)
        }
    }

    private func signInWithBrowser() {
        Task {
            await browserSignIn.signIn { [accountService, account] clientID in
                try await accountService.signInWithBrowser(accountID: account.id, clientID: clientID)
            }
        }
    }

    private func unregister(includeHistory: Bool) {
        Task {
            do {
                try await environment.cancelAccount(account.id, includeHistory: includeHistory)
            } catch {
                unregisterError = error.localizedDescription
            }
        }
    }
}
