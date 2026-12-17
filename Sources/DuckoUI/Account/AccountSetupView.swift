import AppKit
import DuckoCore
import SwiftUI

struct AccountSetupView: View {
    @Environment(AppEnvironment.self) private var environment
    @Binding var importInProgress: Bool
    let hasImportableData: Bool
    let onImportFinish: () -> Void
    @State private var mode: SetupMode
    @State private var jidString = ""
    @State private var password = ""
    @State private var serverDomain = ""
    @State private var username = ""
    @State private var email = ""
    @State private var adiumImportCache: AdiumImportCache?
    @State private var isImporting = false
    @State private var isConnecting = false
    @State private var errorMessage: String?
    /// Whether the login's first sign-in was refused because the server offers only PLAIN.
    @State private var isPLAINRefused = false
    /// Whether the login's password sign-in failed where the server offers sign-in through a browser.
    @State private var isBrowserSignInOffered = false
    /// The address whose server was found to offer sign-in through the browser, by the check or by a failed sign-in.
    @State private var confirmedBrowserSignInAddress: String?
    /// The address once the user has finished typing it: the field lost focus or Return was pressed. Only that address
    /// is checked for sign-in through the browser.
    @State private var committedAddress: String?
    @FocusState private var isAddressFocused: Bool
    @State private var browserSignIn = BrowserSignInState()
    /// A registration whose server asked for more than the username, password and email, shown in a sheet while it
    /// holds its connection open.
    @State private var pendingRegistration: PendingRegistrationSheet.Item?

    enum SetupMode: String, CaseIterable {
        case importAdium = "Import"
        case login = "Login"
        case register = "Register"
    }

    init(importInProgress: Binding<Bool>, hasImportableData: Bool, onImportFinish: @escaping () -> Void) {
        _importInProgress = importInProgress
        self.hasImportableData = hasImportableData
        self.onImportFinish = onImportFinish
        _mode = State(initialValue: Self.initialMode(hasImportableData: hasImportableData))
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            // Every tab fills the same area below the header, so switching tabs never moves the header or resizes the
            // window.
            Group {
                switch mode {
                case .importAdium:
                    AdiumOnboardingImportView(
                        importInProgress: $importInProgress,
                        isImporting: $isImporting,
                        cache: $adiumImportCache,
                        existingAccountJIDs: [],
                        showsChooseFolder: false,
                        onFinish: onImportFinish
                    )
                case .login:
                    loginForm
                case .register:
                    registerForm
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(width: 400, height: 520)
        .sheet(item: $pendingRegistration) { item in
            PendingRegistrationSheet(pending: item.pending) { failure in
                errorMessage = failure
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 12) {
            // Not `applicationIconImage`, which shows the current status in the Dock.
            if let iconImage = NSImage(named: NSImage.applicationIconName) {
                Image(nsImage: iconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 96, height: 96)
                    .accessibilityHidden(true)
            }

            Text("Welcome to Ducko")
                .font(.largeTitle)
                .bold()

            Text(subtitleText)
                .foregroundStyle(.secondary)
                .singleLine()

            Picker("Mode", selection: $mode) {
                ForEach(Self.visibleModes(hasImportableData: hasImportableData), id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(importInProgress)
            .accessibilityIdentifier("setup-mode-picker")
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
    }

    // MARK: - Login

    private var loginForm: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Address", text: $jidString, prompt: Text(verbatim: "alice@example.com"))
                        .textContentType(.username)
                        .accessibilityIdentifier("jid-field")
                        .focused($isAddressFocused)
                        // A sign-in in progress keeps the address it started with, so its outcome never lands on another one.
                        .disabled(isBusy)
                        .onChange(of: jidString) { addressChanged() }
                        .onChange(of: isAddressFocused) {
                            if !isAddressFocused { committedAddress = jidString }
                        }
                        .onSubmit { committedAddress = jidString }

                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .accessibilityIdentifier("password-field")
                } footer: {
                    loginFooter
                }
            }
            .formStyle(.grouped)

            HStack {
                if showsBrowserSignInButton {
                    ProgressButton(
                        title: "Sign In with Browser…",
                        identifier: "sso-sign-in-button",
                        isDisabled: isBusy,
                        isInProgress: browserSignIn.isSigningIn
                    ) {
                        Task { await signInWithBrowser() }
                    }
                }

                Spacer()

                ProgressButton(
                    title: "Connect",
                    identifier: "connect-button",
                    isDisabled: isBusy || jidString.isEmpty || password.isEmpty,
                    isInProgress: isConnecting
                ) {
                    Task { await connectAccount() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .taskButtonRowPadding()
        }
        .browserSignInCheck(address: committedAddress, confirmedAddress: $confirmedBrowserSignInAddress)
    }

    private var loginFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let errorMessage = errorMessage ?? browserSignIn.errorMessage {
                errorText(errorMessage)
            }

            if isPLAINRefused, !isBusy {
                PlainRefusalRetry {
                    Task { await connectAccount(allowsPLAIN: true) }
                }
            }

            if isBrowserSignInOfferShowing {
                BrowserSignInOffer {
                    Task { await signInWithBrowser() }
                }
            }

            BrowserSignInClientIDSlot(state: browserSignIn)
        }
    }

    // MARK: - Register

    private var registerForm: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Server", text: $serverDomain, prompt: Text(verbatim: "example.com"))
                        .accessibilityIdentifier("register-server-field")

                    TextField("Username", text: $username)
                        .textContentType(.username)
                        .accessibilityIdentifier("register-username-field")

                    SecureField("Password", text: $password)
                        .textContentType(.newPassword)
                        .accessibilityIdentifier("register-password-field")

                    TextField("Email", text: $email, prompt: Text("Optional"))
                        .textContentType(.emailAddress)
                        .accessibilityIdentifier("register-email-field")
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Not every server allows sign-ups from apps. If yours doesn't, it may ask you to finish on its website.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        if let errorMessage {
                            errorText(errorMessage)
                        }
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()

                ProgressButton(
                    title: "Register",
                    identifier: "register-button",
                    isDisabled: isBusy || serverDomain.isEmpty || username.isEmpty || password.isEmpty,
                    isInProgress: isConnecting
                ) {
                    Task { await registerAccount() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .taskButtonRowPadding()
        }
    }

    private func errorText(_ message: String) -> some View {
        Text(message)
            .foregroundStyle(.red)
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("setup-error")
    }

    // MARK: - Computed

    private var subtitleText: String {
        switch mode {
        case .importAdium:
            "Bring over your accounts and chat history from Adium."
        case .login:
            "Sign in with your XMPP address."
        case .register:
            "Create an account on a server that allows sign-ups."
        }
    }

    /// Whether a password sign-in, a registration or a sign-in through the browser is in progress.
    private var isBusy: Bool {
        isConnecting || browserSignIn.isSigningIn
    }

    /// Whether the offer a failed password sign-in made is showing.
    private var isBrowserSignInOfferShowing: Bool {
        isBrowserSignInOffered && !isBusy
    }

    private var showsBrowserSignInButton: Bool {
        Self.showsBrowserSignInButton(
            confirmedAddress: confirmedBrowserSignInAddress,
            address: jidString,
            isOfferShowing: isBrowserSignInOfferShowing
        )
    }

    // MARK: - Rules

    nonisolated static func initialMode(hasImportableData: Bool) -> SetupMode {
        hasImportableData ? .importAdium : .login
    }

    nonisolated static func visibleModes(hasImportableData: Bool) -> [SetupMode] {
        hasImportableData ? SetupMode.allCases : [.login, .register]
    }

    /// The bottom-left "Sign In with Browser…" shows for the address whose server was confirmed to offer it, and hides
    /// while the offer after a failed sign-in shows its own button.
    nonisolated static func showsBrowserSignInButton(confirmedAddress: String?, address: String, isOfferShowing: Bool) -> Bool {
        !isOfferShowing && confirmedAddress == address
    }

    // MARK: - Actions

    /// An outcome belongs to the address that produced it, so editing the address drops the last one.
    private func addressChanged() {
        errorMessage = nil
        isPLAINRefused = false
        isBrowserSignInOffered = false
        confirmedBrowserSignInAddress = nil
        committedAddress = nil
        browserSignIn.reset()
    }

    private func connectAccount(allowsPLAIN: Bool = false) async {
        isConnecting = true
        errorMessage = nil
        isPLAINRefused = false
        isBrowserSignInOffered = false
        browserSignIn.reset()
        defer { isConnecting = false }

        do {
            _ = try await environment.accountService.createAndConnect(jidString: jidString, password: password, allowsPLAIN: allowsPLAIN)
        } catch {
            errorMessage = AccountService.signInFailureMessage(error, address: jidString)
            isPLAINRefused = AccountService.isPLAINRefusal(error)
            isBrowserSignInOffered = AccountService.isBrowserSignInOffered(error)
            if isBrowserSignInOffered {
                confirmedBrowserSignInAddress = jidString
            }
        }
    }

    private func signInWithBrowser() async {
        errorMessage = nil
        isPLAINRefused = false
        isBrowserSignInOffered = false
        await browserSignIn.signIn { clientID in
            _ = try await environment.accountService.addBrowserAccount(address: jidString, clientID: clientID)
        }
    }

    private func registerAccount() async {
        isConnecting = true
        errorMessage = nil
        browserSignIn.reset()
        defer { isConnecting = false }

        do {
            let outcome = try await environment.accountService.registerAccount(
                domain: serverDomain,
                username: username,
                password: password,
                email: email.isEmpty ? nil : email
            )
            switch outcome {
            case .registered:
                break
            case let .needsMoreFields(pending):
                pendingRegistration = PendingRegistrationSheet.Item(pending: pending)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
