import DuckoCore
import SwiftUI

struct AccountsPreferencesView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(StatusBarPreferences.self) private var statusBarPreferences
    @State private var selectedAccountID: UUID?
    /// Held here, since the detail view starts over when another account is selected.
    @State private var settings = AccountSettingsModel()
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
                .frame(width: 200)

            accountDetail
                .frame(maxWidth: .infinity)
        }
        .frame(height: 540)
        .task {
            try? await environment.accountService.loadAccounts()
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
                    AccountListRow(
                        account: account,
                        moveUp: index > 0 ? { moveAccount(account.id, to: index - 1) } : nil,
                        moveDown: index < accounts.count - 1 ? { moveAccount(account.id, to: index + 1) } : nil
                    )
                }
                .onMove { sources, destination in
                    guard let source = sources.first else { return }
                    moveAccount(accounts[source].id, to: Self.index(movingFrom: source, toOffset: destination))
                }
            }
            // The inset style draws the selection as a rounded highlight inset from the list's edges, in the accent
            // color while the list has the keyboard.
            .listStyle(.inset)
            .takesKeyboardOnClick()
            .clipShape(.rect(cornerRadius: Self.listCornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: Self.listCornerRadius)
                    .strokeBorder(.separator)
                    .allowsHitTesting(false)
            }

            HStack(spacing: 6) {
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
                .accessibilityIdentifier("account-remove-button")

                Spacer()
            }
            .padding(.leading, 4)
            // As tall as the detail's bottom-row buttons, so the list ends where they start and + and − sit on their
            // center line.
            .frame(height: Self.bottomRowHeight)
        }
        // The grouped form beside it insets its cards by 20 points, so the list's top lines up with the header card's
        // and the buttons below it with the detail's bottom row.
        .padding([.leading, .vertical], 20)
    }

    private static let listCornerRadius: CGFloat = 8
    private static let bottomRowHeight: CGFloat = 24

    // MARK: - Account Detail

    @ViewBuilder
    private var accountDetail: some View {
        if let account = accounts.first(where: { $0.id == selectedAccountID }) {
            AccountDetailView(
                account: account,
                settings: settings,
                // Held here, since the detail view starts over when another account is selected. It names the account,
                // which may no longer be the one in view.
                onPasswordChangeLateFailure: { error in
                    passwordChangeError = "\(account.jid.description): \(error.localizedDescription)"
                }
            )
            // Each account gets its own fields and sign-in state rather than the previous selection's.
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
