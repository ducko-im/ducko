import DuckoCore
import SwiftUI

struct AccountsPreferencesView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(StatusBarPreferences.self) private var statusBarPreferences
    @State private var selectedAccountID: UUID?
    @State private var editingAccount: Account?
    @State private var isShowingAddSheet = false
    @State private var isDeleteConfirmPresented = false
    @State private var moveError: String?
    /// A password change that failed after its sheet was dismissed, with the account it was for.
    @State private var passwordChangeError: String?

    private var accounts: [Account] {
        environment.accountService.accounts
    }

    var body: some View {
        HStack(spacing: 0) {
            accountList
                .frame(width: 220)

            accountDetail
                .frame(maxWidth: .infinity)
        }
        .frame(height: 460)
        .task {
            try? await environment.accountService.loadAccounts()
        }
        .sheet(item: $editingAccount) { account in
            AccountEditSheet(account: account)
        }
        .sheet(isPresented: $isShowingAddSheet) {
            AccountAddSheet()
        }
        .confirmationDialog("Remove Account?", isPresented: $isDeleteConfirmPresented) {
            Button("Remove Account Only") {
                deleteSelectedAccount(includeHistory: false)
            }
            Button("Remove Account and Delete Chat History", role: .destructive) {
                deleteSelectedAccount(includeHistory: true)
            }
        } message: {
            Text("Do you also want to delete all chat history for this account? This cannot be undone.")
        }
        .alert("Could Not Save the Account Order", isPresented: Binding(
            get: { moveError != nil },
            set: { if !$0 { moveError = nil } }
        )) {
            Button("OK") { moveError = nil }
        } message: {
            if let moveError {
                Text(moveError)
            }
        }
        .alert("Could Not Change the Password", isPresented: Binding(
            get: { passwordChangeError != nil },
            set: { if !$0 { passwordChangeError = nil } }
        )) {
            Button("OK") { passwordChangeError = nil }
        } message: {
            if let passwordChangeError {
                Text(passwordChangeError)
            }
        }
    }

    // MARK: - Account List

    private var accountList: some View {
        VStack(alignment: .leading, spacing: 0) {
            List(selection: $selectedAccountID) {
                ForEach(accounts.enumerated(), id: \.element.id) { index, account in
                    HStack {
                        connectionIndicator(for: account.id)
                        Text(account.displayTitle)
                            .singleLine()
                    }
                    .accessibilityIdentifier("account-row-\(account.jid)")
                    .contextMenu {
                        Button("Move Up") { moveAccount(account.id, to: index - 1) }
                            .disabled(index == 0)
                        Button("Move Down") { moveAccount(account.id, to: index + 1) }
                            .disabled(index == accounts.count - 1)
                    }
                    .accessibilityActions {
                        if index > 0 {
                            Button("Move Up") { moveAccount(account.id, to: index - 1) }
                        }
                        if index < accounts.count - 1 {
                            Button("Move Down") { moveAccount(account.id, to: index + 1) }
                        }
                    }
                }
                .onMove { sources, destination in
                    guard let source = sources.first else { return }
                    moveAccount(accounts[source].id, to: Self.index(movingFrom: source, toOffset: destination))
                }
            }
            .listStyle(.bordered)
            .takesKeyboardOnClick()

            HStack(spacing: 0) {
                Button {
                    isShowingAddSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Add Account")
                .accessibilityIdentifier("account-add-button")

                Button {
                    guard selectedAccountID != nil else { return }
                    isDeleteConfirmPresented = true
                } label: {
                    Image(systemName: "minus")
                }
                .buttonStyle(.borderless)
                .disabled(selectedAccountID == nil)
                .accessibilityLabel("Remove Account")

                Spacer()
            }
            .padding(.top, 6)
        }
        .padding([.leading, .vertical])
    }

    // MARK: - Account Detail

    @ViewBuilder
    private var accountDetail: some View {
        if let account = accounts.first(where: { $0.id == selectedAccountID }) {
            AccountDetailView(
                account: account,
                onEdit: { editingAccount = account },
                // Held here, since the detail view starts over when another account is selected. It names the account,
                // which may no longer be the one in view.
                onPasswordChangeLateFailure: { error in
                    passwordChangeError = "\(account.jid.description): \(error.localizedDescription)"
                }
            )
            // Each account gets its own sign-in state rather than the previous selection's.
            .id(account.id)
        } else {
            Text("Select an account")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Actions

    /// `onMove` counts the drop offset before the row is taken out, so for a drop below the row's own place the offset is
    /// one past the index the row ends up at.
    static func index(movingFrom source: Int, toOffset destination: Int) -> Int {
        destination > source ? destination - 1 : destination
    }

    private func moveAccount(_ accountID: UUID, to index: Int) {
        guard accounts.firstIndex(where: { $0.id == accountID }) != index else { return }
        Task {
            do {
                try await environment.accountService.moveAccount(accountID, to: index)
                environment.holdIdentityAfterReorder(preferences: statusBarPreferences)
            } catch {
                moveError = error.localizedDescription
            }
        }
    }

    private func deleteSelectedAccount(includeHistory: Bool) {
        guard let id = selectedAccountID else { return }
        Task {
            await environment.removeAccount(id, includeHistory: includeHistory)
            selectedAccountID = nil
        }
    }

    private func connectionIndicator(for accountID: UUID) -> some View {
        let state = environment.accountService.connectionStates[accountID]
        let color: Color = switch state {
        case .connected:
            .green
        case .connecting:
            .yellow
        case .error:
            .red
        case .disconnected, .none:
            .gray
        }
        return Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .accessibilityLabel(stateLabel(state))
    }

    private func stateLabel(_ state: AccountService.ConnectionState?) -> String {
        switch state {
        case .connected: "Connected"
        case .connecting: "Connecting"
        case .error: "Error"
        case .disconnected, .none: "Disconnected"
        }
    }
}

// MARK: - Account Detail View

private struct AccountDetailView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var isShowingConnectionInfo = false
    @State private var isShowingServerInfo = false
    @State private var isShowingBlockedContacts = false
    @State private var isShowingChangePassword = false
    @State private var isShowingRegistrationForm = false
    @State private var isCancelAccountConfirmPresented = false
    @State private var cancelAccountError: String?
    @State private var browserSignIn = BrowserSignInState()
    let account: Account
    let onEdit: () -> Void
    let onPasswordChangeLateFailure: (any Error) -> Void

    private var connectionState: AccountService.ConnectionState? {
        environment.accountService.connectionStates[account.id]
    }

    private var isConnected: Bool {
        if case .connected = connectionState { return true }
        return false
    }

    private var isError: Bool {
        if case .error = connectionState { return true }
        return false
    }

    var body: some View {
        Form {
            Section("Account") {
                LabeledContent("JID", value: account.jid.description)

                if let displayName = account.displayName {
                    LabeledContent("Display Name", value: displayName)
                }

                if let host = account.host {
                    LabeledContent("Host", value: host)
                }

                if let port = account.port {
                    LabeledContent("Port", value: "\(port)")
                }

                if let resource = account.resource {
                    LabeledContent("Resource", value: resource)
                }
            }

            Section("Status") {
                LabeledContent("Enabled", value: account.isEnabled ? "Yes" : "No")
                LabeledContent("Connect on Launch", value: account.connectOnLaunch ? "Yes" : "No")
                LabeledContent("Require TLS", value: account.requireTLS ? "Yes" : "No")
                LabeledContent("Sign-In", value: account.signInMethod == .browser ? "Browser" : "Password")
                if account.signInMethod == .password {
                    LabeledContent("Allow Sending Password", value: account.allowsPLAIN ? "Yes" : "No")
                }
                LabeledContent("Connection") {
                    Text(connectionLabel)
                        .foregroundStyle(isError ? Color.red : .secondary)
                }
            }

            Section {
                HStack {
                    Button("Edit…") {
                        onEdit()
                    }
                    .accessibilityIdentifier("account-edit-button")

                    if isConnected {
                        actionsMenu
                    }

                    Spacer()

                    connectionButton
                }

                if account.signInMethod == .browser {
                    BrowserSignInControl(
                        label: "Sign In with Browser…",
                        identifier: "sso-detail-sign-in-button",
                        state: browserSignIn,
                        start: signInWithBrowser
                    )
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $isShowingConnectionInfo) {
            if let info = environment.accountService.tlsInfo(for: account.id) {
                ConnectionInfoView(tlsInfo: info)
            }
        }
        .onChange(of: environment.accountService.tlsInfo(for: account.id) == nil) { _, unavailable in
            if unavailable { isShowingConnectionInfo = false }
        }
        .sheet(isPresented: $isShowingServerInfo) {
            ServerInfoView(accountID: account.id)
        }
        .sheet(isPresented: $isShowingBlockedContacts) {
            BlockedContactsSheet(accountID: account.id)
        }
        .sheet(isPresented: $isShowingChangePassword) {
            ChangePasswordSheet(accountID: account.id, onLateFailure: onPasswordChangeLateFailure)
        }
        .sheet(isPresented: $isShowingRegistrationForm) {
            RegistrationFormSheet(accountID: account.id)
        }
        .confirmationDialog("Unregister Account?", isPresented: $isCancelAccountConfirmPresented) {
            Button("Unregister Account Only") {
                cancelAccount(includeHistory: false)
            }
            Button("Unregister Account and Delete Chat History", role: .destructive) {
                cancelAccount(includeHistory: true)
            }
        } message: {
            Text("This will permanently unregister your account from the server and remove it locally. You can also choose to delete all chat history. This action cannot be undone.")
        }
        .alert("Account Unregistration Failed", isPresented: Binding(
            get: { cancelAccountError != nil },
            set: { if !$0 { cancelAccountError = nil } }
        )) {
            Button("OK") { cancelAccountError = nil }
        } message: {
            if let cancelAccountError {
                Text(cancelAccountError)
            }
        }
    }

    private var actionsMenu: some View {
        Menu("Actions") {
            if environment.accountService.tlsInfo(for: account.id) != nil {
                Button("Connection Info…") {
                    isShowingConnectionInfo = true
                }
            }

            Button("Server Info…") {
                isShowingServerInfo = true
            }

            Button("Blocked Contacts…") {
                isShowingBlockedContacts = true
            }

            Divider()

            Button("Change Password…") {
                isShowingChangePassword = true
            }

            Button("Check Registration…") {
                isShowingRegistrationForm = true
            }

            Divider()

            Button("Unregister Account…", role: .destructive) {
                isCancelAccountConfirmPresented = true
            }
        }
        .fixedSize()
        .accessibilityIdentifier("account-actions-menu")
    }

    private var connectionLabel: String {
        switch connectionState {
        case .connected: "Connected"
        case .connecting: "Connecting…"
        case let .error(message): message
        case .disconnected, .none: "Disconnected"
        }
    }

    @ViewBuilder
    private var connectionButton: some View {
        switch connectionState {
        case .connected, .connecting:
            Button("Disconnect") {
                Task {
                    await environment.accountService.disconnect(accountID: account.id)
                }
            }
        case .disconnected, .error, .none:
            Button("Connect") {
                Task {
                    try? await environment.accountService.connect(accountID: account.id)
                }
            }
        }
    }

    private func signInWithBrowser() {
        Task {
            await browserSignIn.signIn { clientID in
                try await environment.accountService.signInWithBrowser(accountID: account.id, clientID: clientID)
            }
        }
    }

    private func cancelAccount(includeHistory: Bool) {
        Task {
            do {
                try await environment.cancelAccount(account.id, includeHistory: includeHistory)
            } catch {
                cancelAccountError = error.localizedDescription
            }
        }
    }
}

// MARK: - Account Edit Sheet

/// The text of a port field.
enum AccountPortField {
    /// Whether the text is empty, which means no port, or a port from 1 to 65535.
    static func isValid(_ text: String) -> Bool {
        text.isEmpty || Int(text).map { (1 ... 65535).contains($0) } == true
    }
}

private struct AccountEditSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    @State private var displayName: String
    @State private var host: String
    @State private var portString: String
    @State private var resource: String
    @State private var connectOnLaunch: Bool
    @State private var isEnabled: Bool
    @State private var requireTLS: Bool
    @State private var allowsPLAIN: Bool
    @State private var isSwitchConfirmPresented = false
    @State private var browserSignIn = BrowserSignInState()

    private let accountID: UUID
    private let initialAllowsPLAIN: Bool
    private let signsInWithPassword: Bool

    init(account: Account) {
        self.accountID = account.id
        _displayName = State(initialValue: account.displayName ?? "")
        _host = State(initialValue: account.host ?? "")
        _portString = State(initialValue: account.port.map(String.init) ?? "")
        _resource = State(initialValue: account.resource ?? "")
        _connectOnLaunch = State(initialValue: account.connectOnLaunch)
        _isEnabled = State(initialValue: account.isEnabled)
        _requireTLS = State(initialValue: account.requireTLS)
        _allowsPLAIN = State(initialValue: account.allowsPLAIN)
        self.initialAllowsPLAIN = account.allowsPLAIN
        self.signsInWithPassword = account.signInMethod == .password
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Display Name", text: $displayName)
                TextField("Host (optional)", text: $host)
                TextField("Port (optional)", text: $portString)
                if !AccountPortField.isValid(portString) {
                    Text("Enter a port from 1 to 65535, or leave it empty.")
                        .foregroundStyle(.red)
                        .font(.callout)
                }
                TextField("Resource (optional)", text: $resource)
                Toggle("Connect on Launch", isOn: $connectOnLaunch)
                Toggle("Require TLS", isOn: $requireTLS)
                    .accessibilityIdentifier("requireTLSToggle")
                Toggle(isOn: $allowsPLAIN) {
                    Text("Allow Sending Password (PLAIN)")
                    Text("For a server that offers only a sign-in that sends the password. \(plainAllowanceWarning)")
                }
                .accessibilityIdentifier("allowPlainToggle")
                Toggle("Enabled", isOn: $isEnabled)

                if signsInWithPassword {
                    BrowserSignInControl(
                        label: "Switch to Browser Sign-In…",
                        identifier: "sso-switch-button",
                        state: browserSignIn,
                        start: { isSwitchConfirmPresented = true }
                    )
                }
            }
            .formStyle(.grouped)

            HStack {
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button("Save") {
                    save()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!AccountPortField.isValid(portString))
            }
            .padding()
        }
        .frame(width: 400)
        .confirmationDialog("Switch to sign-in through the browser?", isPresented: $isSwitchConfirmPresented) {
            Button("Switch to Browser Sign-In") {
                switchSignIn()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Once the account has signed in through the browser, Ducko deletes its stored password.")
        }
    }

    private func switchSignIn() {
        Task {
            await browserSignIn.signIn { clientID in
                try await environment.accountService.switchToBrowserSignIn(accountID: accountID, clientID: clientID)
                dismiss()
            }
        }
    }

    private func save() {
        guard var account = environment.accountService.accounts.first(where: { $0.id == accountID }) else { return }
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        account.displayName = trimmedName.isEmpty ? nil : trimmedName
        account.host = host.isEmpty ? nil : host
        account.port = Int(portString)
        account.resource = resource.isEmpty ? nil : resource
        account.connectOnLaunch = connectOnLaunch
        account.requireTLS = requireTLS
        account.isEnabled = isEnabled
        let allowsPLAIN = allowsPLAIN
        Task {
            try? await environment.accountService.updateAccount(account, allowsPLAIN: allowsPLAIN, openedWith: initialAllowsPLAIN)
            dismiss()
        }
    }
}

// MARK: - Account Add Sheet

private struct AccountAddSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    @State private var jid = ""
    @State private var password = ""
    @State private var errorMessage: String?
    @State private var isAdding = false
    /// Whether the first sign-in was refused because the server offers only PLAIN.
    @State private var isPLAINRefused = false
    /// Whether the password sign-in failed where the server offers sign-in through a browser.
    @State private var isBrowserSignInOffered = false
    @State private var browserSignIn = BrowserSignInState()
    @FocusState private var isAddressFocused: Bool

    /// Whether a password sign-in or a sign-in through the browser is in progress.
    private var isBusy: Bool {
        isAdding || browserSignIn.isSigningIn
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Address", text: $jid, prompt: Text(verbatim: "alice@example.com"))
                    .textContentType(.username)
                    .focused($isAddressFocused)
                    // A sign-in in progress keeps the address it started with, so its outcome never lands on another one.
                    .disabled(isBusy)
                    .onChange(of: jid) { browserSignIn.reset() }
                SecureField("Password", text: $password)

                if let errorMessage = errorMessage ?? browserSignIn.errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                        .font(.callout)
                }

                if isPLAINRefused, !isBusy {
                    PlainRefusalRetry {
                        addAccount(allowsPLAIN: true)
                    }
                }

                if isBrowserSignInOffered, !isBusy {
                    BrowserSignInOffer {
                        addBrowserAccount()
                    }
                }

                BrowserSignInClientIDSlot(state: browserSignIn)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()

                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Sign In with Browser…") {
                    addBrowserAccount()
                }
                .disabled(isBusy || !JIDValidation.isValidUserOrRoomJID(jid))
                .accessibilityIdentifier("sso-sign-in-button")

                Button("Add") {
                    addAccount()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(jid.isEmpty || password.isEmpty || isBusy)
            }
            .taskButtonRowPadding()
        }
        .frame(width: 400)
        .defaultFocus($isAddressFocused, true)
    }

    private func addAccount(allowsPLAIN: Bool = false) {
        errorMessage = nil
        isPLAINRefused = false
        isBrowserSignInOffered = false
        browserSignIn.reset()
        isAdding = true
        Task {
            do {
                // `createAndConnect` already connects, persists the password, and reloads
                // accounts; leaving it connected lets the new account's roster appear
                // without a relaunch.
                _ = try await environment.accountService.createAndConnect(jidString: jid, password: password, allowsPLAIN: allowsPLAIN)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isPLAINRefused = AccountService.isPLAINRefusal(error)
                isBrowserSignInOffered = AccountService.isBrowserSignInOffered(error)
                isAdding = false
            }
        }
    }

    private func addBrowserAccount() {
        errorMessage = nil
        isPLAINRefused = false
        isBrowserSignInOffered = false
        Task {
            await browserSignIn.signIn { clientID in
                _ = try await environment.accountService.addBrowserAccount(address: jid, clientID: clientID)
                dismiss()
            }
        }
    }
}

// MARK: - Change Password Sheet

/// Changes an account's password on its server. A refused change keeps the sheet open with the error. A change that
/// fails after the sheet was dismissed goes to `onLateFailure`.
private struct ChangePasswordSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let accountID: UUID
    /// Called with the error of a change that failed after the sheet was dismissed, which the sheet no longer shows.
    let onLateFailure: (any Error) -> Void
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var errorMessage: String?
    @State private var submission = SubmissionOpenings()
    @FocusState private var isNewPasswordFocused: Bool

    var body: some View {
        TaskForm(
            explanation: nil,
            primaryTitle: "Change Password",
            primaryIdentifier: "change-password-button",
            isPrimaryDisabled: newPassword.isEmpty || newPassword != confirmPassword,
            isPrimaryInProgress: submission.isInProgress,
            errorMessage: errorMessage,
            errorIdentifier: "change-password-error",
            width: 400,
            primaryAction: changePassword
        ) {
            SecureField("New Password", text: $newPassword)
                .focused($isNewPasswordFocused)
                .accessibilityIdentifier("new-password-field")
            SecureField("Confirm", text: $confirmPassword)
                .accessibilityIdentifier("confirm-password-field")
        }
        .defaultFocus($isNewPasswordFocused, true)
        .onDisappear { submission.close() }
    }

    private func changePassword() {
        guard !newPassword.isEmpty, newPassword == confirmPassword, !submission.isInProgress else { return }
        errorMessage = nil

        let token = submission.begin()
        Task {
            defer { submission.finish(token) }
            do {
                try await environment.accountService.changePassword(accountID: accountID, newPassword: newPassword)
                if submission.isCurrent(token) { dismiss() }
            } catch {
                if submission.isCurrent(token) {
                    errorMessage = error.localizedDescription
                } else {
                    onLateFailure(error)
                }
            }
        }
    }
}
