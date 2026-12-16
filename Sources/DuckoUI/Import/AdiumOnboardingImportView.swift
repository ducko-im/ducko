import AppKit
import DuckoCore
import SwiftUI

struct AdiumImportCache {
    let accounts: [AdiumAccount]
    let logSources: [AdiumServiceAccount]
    /// The keychain password of each account, by account id, less any the server rejected.
    private(set) var keychainPasswords: [String: String]

    mutating func forgetKeychainPassword(of accountID: String) {
        keychainPasswords[accountID] = nil
    }
}

/// Imports the accounts and chat history of an Adium folder: one switch per account, a chat-history switch, Import, and
/// optionally a Choose Folder… button. Done on the completion step calls `onFinish`.
struct AdiumOnboardingImportView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(ImportActivity.self) private var activity
    /// Holds the host from moving on: true from the first Import until Done, also at a retry step after some accounts
    /// were added.
    @Binding var importInProgress: Bool
    /// True only while an import runs.
    @Binding var isImporting: Bool
    @Binding var cache: AdiumImportCache?
    /// The normalized addresses of the accounts already in Ducko, which show as added and can't be selected.
    let existingAccountJIDs: Set<String>
    let showsChooseFolder: Bool
    let onFinish: () -> Void

    @State private var step: ImportStep = .loading
    @State private var folder = FolderState()
    @State private var importsHistory = true
    @State private var progress: AdiumImportService.ImportProgress?
    @State private var importResult: AdiumImportService.ImportProgress?
    @State private var historySkip: HistorySkip?
    @State private var totalSelectedAccountCount = 0

    private enum ImportStep {
        case loading
        case accountSetup
        case importing
        case complete
    }

    private enum HistorySkip {
        case switchedOff
        case noAccountConnected
    }

    typealias AccountResult = AdiumImportCompletionView.AccountResult

    /// What one folder's discovery and the user's choices for it supplied. Account ids are folder-local, so choosing
    /// another folder starts from a new one and nothing carries over.
    struct FolderState {
        var addedAccountJIDs: Set<String> = []
        var selectedAccountIDs: Set<String> = []
        var passwords: [String: String] = [:]
        var succeededAccountIDs: Set<String> = []
        var authErrorMessages: [String: String] = [:]
        /// The refusal message of each account whose server offers only PLAIN, by account id.
        var plainRefusals: [String: String] = [:]
        /// The accounts the user allowed to send their password to such a server.
        var plainAllowedAccountIDs: Set<String> = []
        var accountResults: [AccountResult] = []

        init() {}

        /// The state of a new discovery: the keychain's passwords filled in and every account not yet in Ducko
        /// selected.
        init(cache: AdiumImportCache?, existing: Set<String>) {
            self.addedAccountJIDs = existing
            self.passwords = cache?.keychainPasswords ?? [:]
            self.selectedAccountIDs = AdiumOnboardingImportView.initialSelection(for: cache?.accounts ?? [], existing: existing)
        }

        /// Records that the server rejected the account's password. The discovery forgets its keychain password, so the
        /// account asks for one from then on, also in a state built from that discovery again.
        mutating func rejectPassword(of accountID: String, reason: String, cache: inout AdiumImportCache?) {
            authErrorMessages[accountID] = reason
            passwords[accountID] = ""
            cache?.forgetKeychainPassword(of: accountID)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            buttonRow
                .taskButtonRowPadding()
        }
        .task {
            await discover()
        }
    }

    // MARK: - Subviews

    @ViewBuilder
    private var content: some View {
        switch step {
        case .loading:
            statusView {
                ProgressView()
                    .controlSize(.small)
                Text("Looking for Adium data…")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
        case .accountSetup:
            if accounts.isEmpty, logSources.isEmpty {
                statusView {
                    Text("No Adium data found.")
                        .foregroundStyle(.secondary)
                }
            } else {
                setupForm
            }
        case .importing:
            statusView {
                importingView
            }
        case .complete:
            ScrollView {
                completionView
                    .padding(20)
            }
        }
    }

    private func statusView(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 12) {
            content()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var setupForm: some View {
        Form {
            Section {
                ForEach(accounts) { account in
                    accountRow(account)
                }

                if logFileCount > 0 {
                    Toggle(isOn: $importsHistory) {
                        Text("Chat history (\(conversationCount.counted("conversation", "conversations")))")
                    }
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("import-history-toggle")
                }
            } header: {
                Text("Found in Adium")
            } footer: {
                if isAnotherImportRunning {
                    Text("Another import is running.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func accountRow(_ account: AdiumAccount) -> some View {
        let isAdded = Self.isAdded(account, existing: folder.addedAccountJIDs)
        let alreadySucceeded = folder.succeededAccountIDs.contains(account.id)

        return VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(
                get: { folder.selectedAccountIDs.contains(account.id) },
                set: { selected in
                    if selected {
                        folder.selectedAccountIDs.insert(account.id)
                    } else {
                        folder.selectedAccountIDs.remove(account.id)
                    }
                }
            )) {
                Text(account.uid)
                if let server = account.connectServer {
                    Text(server)
                }
            }
            .toggleStyle(.switch)
            .disabled(isAdded || alreadySucceeded)
            .accessibilityIdentifier("account-toggle-\(account.id)")

            if isAdded {
                Text("Added")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if alreadySucceeded {
                Label("Connected", systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.green)
            } else if folder.selectedAccountIDs.contains(account.id) {
                signInFields(for: account)
            }
        }
    }

    /// The password a selected account still needs, and why its last sign-in failed.
    @ViewBuilder
    private func signInFields(for account: AdiumAccount) -> some View {
        // An account with a keychain password signs in with it, shown as a label rather than a field.
        if keychainPasswords[account.id] != nil {
            Label("Password from Keychain", systemImage: "key.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            SecureField("Password", text: Binding(
                get: { folder.passwords[account.id, default: ""] },
                set: { folder.passwords[account.id] = $0 }
            ), prompt: Text("Password"))
                .textFieldStyle(.roundedBorder)
                .textContentType(.password)
                .labelsHidden()
                .accessibilityIdentifier("account-password-\(account.id)")
        }

        if let authError = folder.authErrorMessages[account.id] {
            Text(authError)
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("account-error-\(account.id)")
        }

        if let refusal = folder.plainRefusals[account.id] {
            plainRefusalView(refusal, for: account)
        }
    }

    private func plainRefusalView(_ refusal: String, for account: AdiumAccount) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(refusal)
                .font(.caption)
                .foregroundStyle(.red)
            Toggle(isOn: Binding(
                get: { folder.plainAllowedAccountIDs.contains(account.id) },
                set: { allowed in
                    if allowed {
                        folder.plainAllowedAccountIDs.insert(account.id)
                    } else {
                        folder.plainAllowedAccountIDs.remove(account.id)
                    }
                }
            )) {
                Text("Allow Sending Password")
                    .font(.caption)
            }
            .toggleStyle(.checkbox)
            .accessibilityIdentifier("import-allow-plain-\(account.id)")
            Text(plainAllowanceWarning)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var importingView: some View {
        ProgressView()
            .controlSize(.small)

        if totalSelectedAccountCount > 0 {
            let succeeded = folder.accountResults.filter(\.success).count
            Text("\(succeeded)/\(totalSelectedAccountCount) accounts connected")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        if let progress {
            AdiumImportProgressView(progress: progress)
        }
    }

    private var completionView: some View {
        VStack(spacing: 12) {
            AdiumImportCompletionView(result: importResult, accountResults: folder.accountResults)

            switch historySkip {
            case .switchedOff:
                Text("Chat history skipped")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .noAccountConnected:
                Text("Chat history was skipped because no account could connect.")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            case nil:
                EmptyView()
            }
        }
    }

    private var buttonRow: some View {
        HStack {
            if showsChooseFolder {
                Button("Choose Folder…") {
                    browseForAdiumFolder()
                }
                .disabled(isImporting || step == .complete)
                .accessibilityIdentifier("choose-adium-folder-button")
            }

            Spacer()

            if step == .complete {
                Button("Done") {
                    importInProgress = false
                    onFinish()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("import-done-button")
            } else {
                ProgressButton(
                    title: "Import",
                    identifier: "import-button",
                    isDisabled: !canImport,
                    isInProgress: isImporting
                ) {
                    Task { await performImport() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: - Computed

    private var accounts: [AdiumAccount] {
        cache?.accounts ?? []
    }

    private var logSources: [AdiumServiceAccount] {
        cache?.logSources ?? []
    }

    private var keychainPasswords: [String: String] {
        cache?.keychainPasswords ?? [:]
    }

    private var logFileCount: Int {
        logSources.reduce(0) { $0 + $1.fileCount }
    }

    private var conversationCount: Int {
        logSources.reduce(0) { $0 + $1.contactDirectories.count }
    }

    private var isAnotherImportRunning: Bool {
        activity.isRunning && !isImporting
    }

    private var canImport: Bool {
        step == .accountSetup && !activity.isRunning && Self.isImportEnabled(
            selectedIDs: folder.selectedAccountIDs,
            idsWithPassword: Set(folder.passwords.filter { !$0.value.isEmpty }.keys),
            succeededIDs: folder.succeededAccountIDs,
            importsHistory: importsHistory,
            logFileCount: logFileCount
        )
    }

    /// The selected accounts not yet added, whose password is filled in.
    private var selectedAccountsWithPasswords: [AdiumAccount] {
        accounts.filter { account in
            folder.selectedAccountIDs.contains(account.id)
                && !folder.succeededAccountIDs.contains(account.id)
                && !Self.isAdded(account, existing: folder.addedAccountJIDs)
                && !(folder.passwords[account.id]?.isEmpty ?? true)
        }
    }

    // MARK: - Rules

    /// Every pending selected account needs its password. Beyond that, an import needs an account to add, chat history
    /// to bring over, or an earlier success to finish.
    nonisolated static func isImportEnabled(
        selectedIDs: Set<String>,
        idsWithPassword: Set<String>,
        succeededIDs: Set<String>,
        importsHistory: Bool,
        logFileCount: Int
    ) -> Bool {
        let pendingIDs = selectedIDs.subtracting(succeededIDs)
        guard pendingIDs.isSubset(of: idsWithPassword) else { return false }
        return !pendingIDs.isEmpty || (importsHistory && logFileCount > 0) || !succeededIDs.isEmpty
    }

    /// Whether the account is already in Ducko, comparing normalized addresses.
    nonisolated static func isAdded(_ account: AdiumAccount, existing: Set<String>) -> Bool {
        existing.contains(JIDValidation.normalizedBareJID(account.uid) ?? account.uid)
    }

    /// Every discovered account not yet in Ducko starts selected, whether or not the keychain had its password.
    nonisolated static func initialSelection(for accounts: [AdiumAccount], existing: Set<String>) -> Set<AdiumAccount.ID> {
        Set(accounts.filter { !isAdded($0, existing: existing) }.map(\.id))
    }

    /// An empty keychain item counts as no password, so its account asks for one.
    nonisolated static func usableKeychainPassword(_ password: String?) -> String? {
        guard let password, !password.isEmpty else { return nil }
        return password
    }

    // MARK: - Actions

    private func discover() async {
        if cache == nil {
            cache = Self.discovery(at: AdiumAccountDiscovery.defaultUserURL)
        }
        folder = FolderState(cache: cache, existing: existingAccountJIDs)
        step = .accountSetup
    }

    private func browseForAdiumFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = AdiumAccountDiscovery.defaultUserURL
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        discoverAt(url)
    }

    private func discoverAt(_ userDirectoryURL: URL) {
        cache = Self.discovery(at: userDirectoryURL)
        folder = FolderState(cache: cache, existing: existingAccountJIDs)
        step = .accountSetup
    }

    private static func discovery(at userDirectoryURL: URL) -> AdiumImportCache {
        let accounts = AdiumAccountDiscovery.discoverAccounts(at: userDirectoryURL)

        var keychainPasswords: [String: String] = [:]
        for account in accounts {
            if let pw = usableKeychainPassword(AdiumKeychainReader.password(for: account)) {
                keychainPasswords[account.id] = pw
            }
        }

        let logsURL = userDirectoryURL.appendingPathComponent("Logs")
        let logSources = (try? AdiumLogDiscovery.discoverSources(at: logsURL)) ?? []

        return AdiumImportCache(accounts: accounts, logSources: logSources, keychainPasswords: keychainPasswords)
    }

    private func performImport() async {
        guard !activity.isRunning else { return }
        activity.isRunning = true
        isImporting = true
        defer {
            activity.isRunning = false
            isImporting = false
        }

        // A running import reads only these copies, so nothing changed on screen meanwhile reaches it.
        let accountsToAdd = selectedAccountsWithPasswords
        let passwords = folder.passwords
        let plainAllowedAccountIDs = folder.plainAllowedAccountIDs
        let accountsWereSelected = !folder.selectedAccountIDs.isEmpty
        let importsHistory = importsHistory
        let logSources = logSources

        importInProgress = true
        step = .importing
        progress = nil
        importResult = nil
        historySkip = nil
        folder.authErrorMessages = [:]
        folder.plainRefusals = [:]
        totalSelectedAccountCount = folder.selectedAccountIDs.count
        folder.accountResults = accounts.filter { folder.succeededAccountIDs.contains($0.id) }
            .map { AccountResult(id: $0.id, jid: $0.uid, success: true, error: nil) }

        for account in accountsToAdd {
            await add(account, password: passwords[account.id] ?? "", allowsPLAIN: plainAllowedAccountIDs.contains(account.id))
        }

        if !folder.authErrorMessages.isEmpty || !folder.plainRefusals.isEmpty {
            importInProgress = !folder.succeededAccountIDs.isEmpty
            step = .accountSetup
            return
        }

        await importHistoryIfNeeded(from: logSources, importsHistory: importsHistory, accountsWereSelected: accountsWereSelected)
        step = .complete
    }

    /// Adds and connects one account. A rejected password or a refusal to send it keeps the account at the setup step
    /// with the reason, and any other failure lists it as failed.
    private func add(_ account: AdiumAccount, password: String, allowsPLAIN: Bool) async {
        do {
            _ = try await environment.accountService.createAndConnect(
                jidString: account.uid,
                password: password,
                host: account.connectServer,
                port: account.connectServer != nil ? (account.connectPort ?? 5222) : nil,
                resource: account.resource,
                requireTLS: true,
                connectOnLaunch: account.autoConnect,
                importedFrom: "Adium",
                allowsPLAIN: allowsPLAIN
            )
            folder.succeededAccountIDs.insert(account.id)
            folder.accountResults.append(AccountResult(id: account.id, jid: account.uid, success: true, error: nil))
        } catch {
            switch OnboardingImportFailure.classify(error) {
            case .credentialsRejected:
                folder.rejectPassword(
                    of: account.id,
                    reason: AccountService.signInFailureMessage(error, address: account.uid),
                    cache: &cache
                )
            case .plainNotAllowed:
                folder.plainRefusals[account.id] = error.localizedDescription
            case let .failed(message):
                folder.accountResults.append(AccountResult(id: account.id, jid: account.uid, success: false, error: message))
            }
        }
    }

    private func importHistoryIfNeeded(
        from logSources: [AdiumServiceAccount],
        importsHistory: Bool,
        accountsWereSelected: Bool
    ) async {
        guard !logSources.isEmpty else { return }
        guard importsHistory else {
            historySkip = .switchedOff
            return
        }
        guard !accountsWereSelected || folder.accountResults.contains(where: \.success) else {
            historySkip = .noAccountConnected
            return
        }

        let importService = AdiumImportService(store: environment.store, transcripts: environment.transcripts)
        do {
            importResult = try await importService.importLogs(from: logSources) { p in
                Task { @MainActor in
                    progress = p
                }
            }
        } catch {
            importResult = .failure(error: error)
        }
    }
}
