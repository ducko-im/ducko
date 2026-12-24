import DuckoCore
import SwiftUI

/// The Accounts detail's Advanced section, closed at first: where and how the account connects and signs in. Server and
/// Port are saved together once the focus leaves both, or on Return in either. These settings apply the next time the
/// account signs in.
struct AccountAdvancedSection: View {
    private enum Field {
        case host, port, resource
    }

    @Environment(AppEnvironment.self) private var environment
    let account: Account
    let settings: AccountSettingsModel
    @Bindable var host: AccountFieldDraft
    @Bindable var port: AccountFieldDraft
    @Bindable var resource: AccountFieldDraft
    @State private var isExpanded = false
    @State private var pendingRequireTLS: Bool?
    @State private var pendingAllowsPLAIN: Bool?
    @State private var isSwitchConfirmPresented = false
    @State private var browserSwitch = BrowserSignInState()
    @FocusState private var focusedField: Field?

    private var accountService: AccountService {
        environment.accountService
    }

    var body: some View {
        Section(isExpanded: $isExpanded) {
            endpointRows
            resourceRow
            securityRows
            signInRows

            if AccountDetailDisplay.isConnected(accountService.connectionStates[account.id]) {
                Text("Changes apply the next time this account signs in.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } header: {
            DisclosureLabel("Advanced", isExpanded: $isExpanded)
                .sectionHeading()
                .accessibilityIdentifier("account-advanced-section")
        }
        .onChange(of: focusedField) { old, new in
            switch old {
            case .host, .port:
                if new != .host, new != .port { commitEndpoint() }
            case .resource:
                commitResource()
            case nil:
                break
            }
        }
    }

    @ViewBuilder
    private var endpointRows: some View {
        TextField("Server", text: $host.text, prompt: Text("Automatic"))
            .focused($focusedField, equals: .host)
            .onSubmit(commitEndpoint)
            .accessibilityIdentifier("account-host-field")
        TextField("Port", text: $port.text, prompt: Text("Automatic"))
            .focused($focusedField, equals: .port)
            .onSubmit(commitEndpoint)
            .accessibilityIdentifier("account-port-field")
        if let problem = AccountPortField.problem(host: host.text, port: port.text) {
            Text(problem)
                .inlineErrorText()
                .accessibilityIdentifier("account-port-error")
        }
    }

    private var resourceRow: some View {
        TextField(text: $resource.text, prompt: Text("Automatic")) {
            Text("Resource")
            Text("Servers that assign the resource themselves ignore this.")
        }
        .focused($focusedField, equals: .resource)
        .onSubmit(commitResource)
        .accessibilityIdentifier("account-resource-field")
    }

    @ViewBuilder
    private var securityRows: some View {
        Toggle("Require encryption", isOn: .pending($pendingRequireTLS, stored: account.requireTLS) { [settings, accountService, account] value in
            await settings.apply(.requireTLS(value), to: account.id, in: accountService)
        })
        .accessibilityIdentifier("requireTLSToggle")

        if account.signInMethod == .password {
            Toggle(isOn: .pending($pendingAllowsPLAIN, stored: account.allowsPLAIN) { [settings, accountService, account] value in
                await settings.setAllowsPLAIN(value, for: account.id, in: accountService)
            }) {
                Text("Allow sending the password")
                Text("For a server that offers only a sign-in that sends the password. \(plainAllowanceWarning)")
            }
            .accessibilityIdentifier("allowPlainToggle")
        }
    }

    @ViewBuilder
    private var signInRows: some View {
        switch account.signInMethod {
        case .password:
            LabeledContent("Sign-in") {
                HStack {
                    Text("Password")
                    BrowserSignInControl(
                        label: "Switch to Browser Sign-In…",
                        identifier: "sso-switch-button",
                        state: browserSwitch,
                        start: { isSwitchConfirmPresented = true }
                    )
                }
            }
            .confirmationDialog("Switch to sign-in through the browser?", isPresented: $isSwitchConfirmPresented) {
                Button("Switch to Browser Sign-In") {
                    switchSignIn()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Once the account has signed in through the browser, Ducko deletes its stored password.")
            }
            BrowserSignInFeedback(state: browserSwitch)
        case .browser:
            LabeledContent("Sign-in", value: "Browser")
        }
    }

    private func commitEndpoint() {
        Task { await settings.commitEndpoint(host: host, port: port, for: account.id, in: accountService) }
    }

    private func commitResource() {
        Task { await settings.commitResource(resource, for: account.id, in: accountService) }
    }

    private func switchSignIn() {
        Task {
            await browserSwitch.signIn { [accountService, account] clientID in
                try await accountService.switchToBrowserSignIn(accountID: account.id, clientID: clientID)
            }
        }
    }
}
