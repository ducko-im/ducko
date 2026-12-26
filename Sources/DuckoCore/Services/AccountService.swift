import DuckoXMPP
import Foundation

@MainActor @Observable
public final class AccountService {
    // MARK: - Published State

    public internal(set) var accounts: [Account] = []
    public internal(set) var connectionStates: [UUID: ConnectionState] = [:]
    public private(set) var certificateWarnings: [UUID: CertificateWarning] = [:]
    /// Published on every connect attempt refused because the server offered only PLAIN to an account that does not
    /// allow it.
    public internal(set) var signInSecurityWarnings: [UUID: SignInSecurityWarning] = [:]
    /// Accounts in their first sign-in through `runFirstSignIn`, which a failure removes again.
    var accountsInFirstSignIn: Set<UUID> = []
    /// Browser accounts whose grant the provider no longer accepts, until their next browser sign-in, a dismissal, or a
    /// relaunch.
    public internal(set) var browserSignInNeeded: Set<UUID> = []
    /// Fired when an account joins `browserSignInNeeded`.
    public var onBrowserSignInNeeded: ((UUID) -> Void)?
    /// Each account's count of requested connects and disconnects. A browser sign-in compares it to tell whether
    /// someone else took the account over while it held it. Retries and redirects are not counted.
    var requestedChanges: [UUID: Int] = [:]

    public struct CertificateWarning: Sendable {
        public let accountJID: String
        public let previousFingerprint: String
        public let newFingerprint: String
    }

    let store: any PersistenceStore
    let credentialStore: any CredentialStore
    private let clientFactory: any XMPPClientFactory
    let ssoSignIn: SSOSignInService
    let ssoTokens: SSOTokenProvider
    let ssoTokenClient: SSOTokenClient
    /// Opens the unauthenticated connection a registration goes out on, to the server's address or, given one, `host`.
    /// `from` names the account in the stream header once TLS protects it.
    var openRegistrationSession: @Sendable (
        _ domain: String, _ host: String?, _ port: UInt16, _ from: String?
    ) async throws -> RegistrationSession = {
        try await RegistrationSession.open(domain: $0, host: $1, port: $2, from: $3)
    }

    /// The browser sign-in check's deadline. Tests shorten it.
    var browserSignInCheckDeadline: Duration = .seconds(10)

    /// The wait before reconnect attempt `attempt`, counted from 0 since a session's setup last completed or the user
    /// last connected the account.
    var reconnectDelay: @Sendable (_ attempt: Int) -> Duration = { attempt in
        .seconds(min(pow(2.0, Double(attempt)), 60.0) + Double.random(in: 0 ... 5))
    }

    /// Whether a connect that fails before its session starts, for a reason that can clear by itself, is retried.
    public var retriesFailedConnects = false
    /// How long a live session may leave the ping sent on a network change unanswered before it counts as lost.
    var networkProbeTimeout: Duration = .seconds(5)

    struct AccountConnectionResources {
        var attemptID = UUID()
        var client: XMPPClient?
        var streamManagement: StreamManagementModule?
        var muc: MUCModule?
        var disco: ServiceDiscoveryModule?
        var presence: PresenceModule?
        var resumeState: StreamResumeContext?
        var password: String?
        var eventTask: Task<Void, Never>?
        var reconnectTask: Task<Void, Never>?
        var reconnectAttempts = 0
        var redirectCount = 0
        /// The connect attempt a browser sign-in's candidate grant makes, while it is in flight. Nothing retries it.
        var candidateAttemptID: UUID?
        /// Set while a stored grant's first client signs in, so a rejection waits until a forced refresh decides whether
        /// it stands.
        var holdsCredentialsRejection = false
        var heldCredentialsRejection: XMPPEvent?
        /// When the scheduled retry is due, from scheduling until it starts connecting.
        var retryDue: ContinuousClock.Instant?

        /// A scheduled retry waits for a network route.
        var awaitingRoute: Bool {
            retryDue != nil && reconnectTask == nil
        }
    }

    var connectionResources: [UUID: AccountConnectionResources] = [:]
    /// The sessions closing on request, whose resources are already detached.
    private var sessionClosings: [UUID: Task<Void, Never>] = [:]
    private var isAppActive: Bool = true
    private var hasRunLaunchConnect = false
    /// Whether the network has a route, as the path source last reported. Assumed until it reports otherwise.
    var hasNetworkRoute = true
    var networkMonitorTask: Task<Void, Never>?
    private weak var omemoService: OMEMOService?
    var onEvent: ((XMPPEvent, UUID) -> Void)?
    var onRosterSessionStarted: ((UUID, UUID, XMPPClient) -> Void)?
    var onRosterSessionEnded: ((UUID, UUID) -> Void)?
    /// Awaited on every connect and reconnect before the client is built, so before the session can deliver anything.
    var onSessionStarting: (@MainActor (UUID) async -> Void)?
    /// Fired at the start of a user-initiated `disconnect(accountID:)`, before the per-account event task is
    /// cancelled. `AppEnvironment` first cancels that account's dispatch tasks, then purges its feature caches
    /// synchronously, so stale events cannot repopulate cleared state. The contact list keeps the account's contacts,
    /// shown offline, until the account is disabled or deleted. Not fired on
    /// auto-reconnecting drops, which go through `handleDisconnect` and deliver `.disconnected` normally.
    var onRequestedDisconnect: ((UUID) -> Void)?
    /// Called at the start of `disconnect(accountID:)`, while nothing has suspended. What it returns is awaited once the
    /// session has closed, with the ids of the messages the server acknowledged in it.
    var onSessionClosing: ((UUID) -> @MainActor (Set<String>) async -> Void)?
    /// Fired once an account saved as disabled has been disconnected, to drop the state a disconnect keeps showing.
    /// Skipped when a connect or a re-enable claimed the account during the teardown.
    var onAccountDisabled: ((UUID) -> Void)?
    /// Fired once `deleteAccount(_:)` has deleted the stored account, to drop the state a disconnect keeps. It does not
    /// wait for the provider to revoke a browser sign-in.
    var onAccountDeleted: ((UUID) -> Void)?

    public enum ConnectionState: Sendable {
        case disconnected
        case connecting
        case connected(FullJID)
        case error(String)
    }

    public enum AccountServiceError: Error, LocalizedError {
        case invalidJID(String)
        case duplicateJID(String)
        case accountNotFound(UUID)
        case noStoredPassword(String)
        case notConnected(UUID)
        case moduleNotAvailable(UUID)
        case unencryptedConnection
        case notBrowserAccount(String)
        case alreadyBrowserAccount(String)
        /// A configured port outside 1...65535.
        case invalidPort(Int)

        public var errorDescription: String? {
            switch self {
            case let .invalidJID(string): "Invalid JID: \(string)"
            case let .duplicateJID(jid): "An account with JID \(jid) already exists"
            case let .accountNotFound(id): "Account not found: \(id)"
            case let .noStoredPassword(jid): "No stored password for \(jid)"
            case .notConnected: notConnectedDescription
            case let .moduleNotAvailable(id): "Module not available: \(id)"
            case .unencryptedConnection: "Sending a password needs an encrypted connection"
            case let .notBrowserAccount(jid): "\(jid) does not sign in through a browser"
            case let .alreadyBrowserAccount(jid): "\(jid) already signs in through a browser"
            case let .invalidPort(port): "The port \(port) is not between 1 and 65535"
            }
        }
    }

    /// With `networkPath`, retries wait while no route exists and live sessions are checked on every network change.
    /// `browserAuthorizer` shows the provider's page for a sign-in through the browser.
    public convenience init(
        store: any PersistenceStore, credentialStore: any CredentialStore, clientFactory: any XMPPClientFactory = DefaultXMPPClientFactory(),
        networkPath: NetworkPathSource? = nil, browserAuthorizer: any BrowserAuthorizer = NoOpBrowserAuthorizer()
    ) {
        self.init(
            store: store, credentialStore: credentialStore, clientFactory: clientFactory, networkPath: networkPath,
            browserAuthorizer: browserAuthorizer, ssoHTTPClient: URLSessionSSOHTTPClient()
        )
    }

    init(
        store: any PersistenceStore, credentialStore: any CredentialStore, clientFactory: any XMPPClientFactory,
        networkPath: NetworkPathSource?, browserAuthorizer: any BrowserAuthorizer, ssoHTTPClient: any SSOHTTPClient
    ) {
        self.store = store
        self.credentialStore = credentialStore
        self.clientFactory = clientFactory
        let tokenClient = SSOTokenClient(http: ssoHTTPClient, credentialStore: credentialStore)
        self.ssoTokenClient = tokenClient
        self.ssoSignIn = SSOSignInService(
            clientFactory: clientFactory, credentialStore: credentialStore, http: ssoHTTPClient, tokenClient: tokenClient,
            browserAuthorizer: browserAuthorizer
        )
        self.ssoTokens = SSOTokenProvider(credentialStore: credentialStore, tokenClient: tokenClient)
        if let networkPath {
            startNetworkMonitoring(networkPath)
        }
    }

    // MARK: - Lifecycle

    public func loadAccounts() async throws {
        accounts = try await store.fetchAccounts()
        for account in accounts where connectionStates[account.id] == nil {
            connectionStates[account.id] = .disconnected
        }
    }

    public func connect(accountID: UUID, password: String) async throws {
        connectionResources[accountID, default: AccountConnectionResources()].password = password
        try await startConnect(accountID: accountID)
    }

    public func connect(accountID: UUID) async throws {
        guard let account = accounts.first(where: { $0.id == accountID }) else {
            throw AccountServiceError.accountNotFound(accountID)
        }
        if account.signInMethod == .browser {
            try await startConnect(accountID: accountID)
            return
        }
        let jid = account.jid.description
        guard let password = credentialStore.loadPassword(for: jid) else {
            throw AccountServiceError.noStoredPassword(jid)
        }
        try await connect(accountID: accountID, password: password)
    }

    public func savePassword(accountID: UUID) async {
        if accounts.first(where: { $0.id == accountID }) == nil {
            try? await loadAccounts()
        }
        guard let account = accounts.first(where: { $0.id == accountID }),
              let password = connectionResources[accountID]?.password
        else { return }
        credentialStore.savePassword(password, for: account.jid.description)
    }

    public func savePassword(accountID: UUID, password: String) async {
        connectionResources[accountID, default: AccountConnectionResources()].password = password
        await savePassword(accountID: accountID)
    }

    public func deletePassword(accountID: UUID) {
        guard let account = accounts.first(where: { $0.id == accountID }) else { return }
        credentialStore.deletePassword(for: account.jid.description)
    }

    public func disconnect(accountID: UUID) async {
        // Composition cancels queued dispatch and purges feature state synchronously, before connection
        // teardown suspends. Stream-loss reconnect uses handleDisconnect and preserves its distinct policy.
        onRequestedDisconnect?(accountID)
        let settleSends = onSessionClosing?(accountID)
        noteRequestedChange(for: accountID)
        certificateWarnings[accountID] = nil
        signInSecurityWarnings[accountID] = nil
        let detached = detachConnectionResources(for: accountID, terminal: true)
        // Published before the teardown suspends, so a status pick made meanwhile sees the account as disconnected.
        connectionStates[accountID] = .disconnected
        let closing = Task {
            await detached?.client?.disconnect()
            await settleSends?(detached?.streamManagement?.acknowledgedMessageIDs ?? [])
        }
        let closingID = UUID()
        sessionClosings[closingID] = closing
        await closing.value
        sessionClosings[closingID] = nil
    }

    /// Records a connect or disconnect someone asked for, before it suspends, so a browser sign-in holding the account
    /// sees it.
    func noteRequestedChange(for accountID: UUID) {
        requestedChanges[accountID, default: 0] += 1
    }

    /// Detaches owned work synchronously; awaited cleanup uses the returned snapshot only.
    /// Stream loss retains credentials and retry/resume policy in the same account record.
    private func detachConnectionResources(for accountID: UUID, terminal: Bool) -> AccountConnectionResources? {
        guard let detached = connectionResources[accountID] else { return nil }
        onRosterSessionEnded?(accountID, detached.attemptID)
        detached.eventTask?.cancel()
        detached.reconnectTask?.cancel()
        if terminal {
            connectionResources.removeValue(forKey: accountID)
        } else {
            connectionResources[accountID]?.attemptID = UUID()
            connectionResources[accountID]?.client = nil
            connectionResources[accountID]?.streamManagement = nil
            connectionResources[accountID]?.muc = nil
            connectionResources[accountID]?.disco = nil
            connectionResources[accountID]?.presence = nil
            connectionResources[accountID]?.eventTask = nil
            connectionResources[accountID]?.reconnectTask = nil
            connectionResources[accountID]?.retryDue = nil
        }
        return detached
    }

    /// Ends every account's session. Also waits for the sessions already closing, whose accounts have no resources left.
    public func disconnectAll() async {
        // Include accounts whose delayed or paused reconnect has no live client yet.
        let ids = connectionResources.compactMap { id, resources in
            resources.client != nil || resources.reconnectTask != nil || resources.retryDue != nil ? id : nil
        }
        // Concurrent, so one stalled server can't use up the time the other accounts need to end their sessions.
        await withDiscardingTaskGroup { group in
            for id in ids {
                group.addTask { [weak self] in
                    await self?.disconnect(accountID: id)
                }
            }
        }
        // One can start while another is waited for. Each is taken out here, since `disconnect` may not have come to it yet.
        while let (id, closing) = sessionClosings.first {
            await closing.value
            sessionClosings[id] = nil
        }
    }

    /// Bounded disconnect. `XMPPClient.disconnect()` ignores cancellation, so a stuck transport write is abandoned (not preempted) past the deadline.
    /// Safe at process exit; unsafe when callers must observe teardown completion.
    public func disconnectAll(within deadline: Duration) async {
        await runBounded(within: deadline) { [weak self] in
            await self?.disconnectAll()
        }
    }

    public func createAccount(
        jidString: String,
        displayName: String? = nil,
        host: String? = nil,
        port: Int? = nil,
        resource: String? = nil,
        requireTLS: Bool = true,
        connectOnLaunch: Bool = true,
        importedFrom: String? = nil,
        allowsPLAIN: Bool = false
    ) async throws -> UUID {
        try await createAccount(
            jidString: jidString, displayName: displayName, host: host, port: port, resource: resource, requireTLS: requireTLS,
            connectOnLaunch: connectOnLaunch, importedFrom: importedFrom, allowsPLAIN: allowsPLAIN, signInMethod: .password
        )
    }

    func createAccount(
        jidString: String,
        displayName: String? = nil,
        host: String? = nil,
        port: Int? = nil,
        resource: String? = nil,
        requireTLS: Bool = true,
        connectOnLaunch: Bool = true,
        importedFrom: String? = nil,
        allowsPLAIN: Bool = false,
        signInMethod: SignInMethod
    ) async throws -> UUID {
        guard let jid = BareJID.parse(jidString) else {
            throw AccountServiceError.invalidJID(jidString)
        }
        let account = Account(
            id: UUID(),
            jid: jid,
            displayName: displayName,
            isEnabled: true,
            connectOnLaunch: connectOnLaunch,
            host: host,
            port: port,
            resource: resource,
            requireTLS: requireTLS,
            allowsPLAIN: allowsPLAIN,
            signInMethod: signInMethod,
            importedFrom: importedFrom,
            createdAt: Date()
        )
        guard try await store.insertAccount(account) else {
            throw AccountServiceError.duplicateJID(jidString)
        }

        // Refuse an address another process inserted at the same time, then auto-link imported conversations whose
        // source JID matches this account. A failure removes the account again, since the caller never learns its ID.
        do {
            try await refuseDuplicate(of: account, jidString: jidString)
            let imported = try await store.fetchConversations(importSourceJID: jidString)
            for conversation in imported {
                let accountID = account.id
                try await store.updateConversation(conversation.id) {
                    $0.accountID = accountID
                    $0.importSourceJID = nil
                }
            }
        } catch {
            try? await store.unlinkConversations(for: account.id, restoreImportSourceJID: jidString)
            try? await store.deleteAccount(account.id)
            throw error
        }

        try? await loadAccounts()
        return account.id
    }

    /// Another process using the store can insert the same address at the same time, since each checks only what it
    /// sees. An add that then sees a second row for the address fails as a duplicate and its row is removed, so no
    /// address keeps two rows. Both adds can fail.
    private func refuseDuplicate(of account: Account, jidString: String) async throws {
        if try await store.fetchAccounts().contains(where: { $0.jid == account.jid && $0.id != account.id }) {
            throw AccountServiceError.duplicateJID(jidString)
        }
    }

    /// Updates the account's sign-in method in `accounts` once the store holds it, ahead of the next reload.
    func showSignInMethod(_ method: SignInMethod, for accountID: UUID) {
        if let index = accounts.firstIndex(where: { $0.id == accountID }) {
            accounts[index].signInMethod = method
        }
    }

    /// Runs `connectEnabledAccounts()` only on the first call per launch, so reopening the Contacts window doesn't
    /// reconnect accounts the user took offline. The connect runs in its own task, so cancelling the caller can't
    /// abort the launch attempt.
    public func connectEnabledAccountsOnLaunch() async {
        guard !hasRunLaunchConnect else { return }
        hasRunLaunchConnect = true
        await Task { await connectEnabledAccounts() }.value
    }

    func connectEnabledAccounts() async {
        await withTaskGroup(of: Void.self) { group in
            for account in accounts where account.isEnabled && account.connectOnLaunch {
                let state = connectionStates[account.id]
                switch state {
                case .connected, .connecting:
                    continue
                case .disconnected, .error, .none:
                    break
                }
                group.addTask { [weak self] in
                    try? await self?.connect(accountID: account.id)
                }
            }
        }
    }

    /// Deletes the account's local data. Fully disconnects first (a no-op when already disconnected) so no live
    /// client, event task, or suspended loader can repopulate state after the delete. Use
    /// `AppEnvironment.removeAccount` / `cancelAccount` for full teardown with optional transcript deletion.
    public func deleteAccount(_ id: UUID) async throws {
        // Disconnect first so the services' connected-client/generation guards see the account gone and no
        // event task keeps delivering; composition also clears feature caches through onRequestedDisconnect.
        await disconnect(accountID: id)
        // An account added while the last reload failed is stored but not yet in `accounts`, and its grant ends too.
        var account = accounts.first { $0.id == id }
        if account == nil {
            account = try? await store.fetchAccounts().first { $0.id == id }
        }
        try await store.deleteAccount(id)
        onAccountDeleted?(id)
        if let account {
            await deleteBrowserGrant(accountID: id, jid: account.jid)
        }
        deletePassword(accountID: id)
        browserSignInNeeded.remove(id)
        try await loadAccounts()
    }

    // MARK: - Server Info

    /// Fetches XEP-0157 server contact addresses via disco#info.
    public func fetchServerInfo(accountID: UUID) async throws -> ServerInfo {
        guard let client = connectionResources[accountID]?.client else {
            throw AccountServiceError.notConnected(accountID)
        }
        guard let disco = await client.module(ofType: ServiceDiscoveryModule.self), let account = accounts.first(where: { $0.id == accountID }),
              let domainJID = JID.parse(account.jid.domainPart) else {
            return ServerInfo(contactAddresses: [])
        }

        let info = try await disco.queryInfo(for: domainJID)
        var addresses: [ContactAddress] = []
        for field in info.form(ofType: XMPPNamespaces.serverInfo) ?? [] {
            guard let variable = field.variable, let type = ContactAddressType(rawValue: variable) else { continue }
            for value in field.values where !value.isEmpty {
                addresses.append(ContactAddress(type: type, address: value))
            }
        }
        return ServerInfo(contactAddresses: addresses)
    }

    // MARK: - Registration

    /// Create + connect with rollback on failure. `afterConnect` runs inside the rollback scope before the password is saved — any throw triggers cleanup.
    public func createAndConnect(
        jidString: String,
        password: String,
        host: String? = nil,
        port: Int? = nil,
        resource: String? = nil,
        requireTLS: Bool = true,
        connectOnLaunch: Bool = true,
        importedFrom: String? = nil,
        allowsPLAIN: Bool = false,
        afterConnect: ((UUID) async throws -> Void)? = nil
    ) async throws -> UUID {
        let accountID = try await createAccount(
            jidString: jidString,
            host: host,
            port: port,
            resource: resource,
            requireTLS: requireTLS,
            connectOnLaunch: connectOnLaunch,
            importedFrom: importedFrom,
            allowsPLAIN: allowsPLAIN
        )
        try await runFirstSignIn(accountID: accountID, address: jidString) {
            try await connect(accountID: accountID, password: password)
            try await afterConnect?(accountID)
            await savePassword(accountID: accountID)
        }
        return accountID
    }

    /// Whether the server rejected the username or password.
    public nonisolated static func isCredentialsRejected(_ error: any Error) -> Bool {
        guard case let .authenticationFailed(failure) = error as? XMPPClientError else { return false }
        return failure.kind == .credentialsRejected
    }

    /// Whether the server rejected the username or password, not an access token.
    public nonisolated static func isPasswordRejection(_ error: any Error) -> Bool {
        passwordRejection(error) != nil
    }

    /// What the server rejected when it rejected the username or password, not an access token, or nil otherwise.
    public nonisolated static func passwordRejection(_ error: any Error) -> PasswordRejection? {
        guard case let .authenticationFailed(failure) = error as? XMPPClientError,
              failure.kind == .credentialsRejected, !failure.rejectedBearerToken else { return nil }
        return failure.isUnknownAccount ? .unknownAccount : .wrongPassword
    }

    /// Changes the password for a connected account via XEP-0077, only over an encrypted stream.
    public func changePassword(accountID: UUID, newPassword: String) async throws {
        let regModule = try await registrationModule(for: accountID)
        try requireEncryptedStream(accountID: accountID)
        try await regModule.changePassword(newPassword: newPassword)
        // A browser account signs in with its grant, so Ducko keeps no password for it.
        guard accounts.first(where: { $0.id == accountID })?.signInMethod != .browser else { return }
        connectionResources[accountID]?.password = newPassword
        await savePassword(accountID: accountID)
    }

    /// Sends a cancel-registration IQ to the server (XEP-0077) without deleting local data.
    public func cancelRegistration(accountID: UUID) async throws {
        let regModule = try await registrationModule(for: accountID)
        try await regModule.cancelRegistration()
    }

    // MARK: - Wiring

    func setOMEMOService(_ service: OMEMOService) {
        omemoService = service
    }

    // MARK: - Client Access

    func registrationModule(for accountID: UUID) async throws -> RegistrationModule {
        guard let client = connectionResources[accountID]?.client else {
            throw AccountServiceError.notConnected(accountID)
        }
        guard let module = await client.module(ofType: RegistrationModule.self) else {
            throw AccountServiceError.moduleNotAvailable(accountID)
        }
        return module
    }

    func parseOptionalJID(_ jid: String?) -> JID? {
        jid.flatMap { JID.parse($0) }
    }

    public func client(for accountID: UUID) -> XMPPClient? {
        connectionResources[accountID]?.client
    }

    /// Returns the client only when state is `.connected`. Gates against the race where the client is set before
    /// `client.connect()` resolves — that race would otherwise leak `XMPPClientError.notConnected` instead of the
    /// service's typed `notConnected`. Race window narrows to before the caller's next await; not airtight without a
    /// re-check inside `XMPPClient.module(...)`.
    public func connectedClient(for accountID: UUID) -> XMPPClient? {
        guard case .connected = connectionStates[accountID] else { return nil }
        return connectionResources[accountID]?.client
    }

    /// The room module of the client `client(for:)` returns, connected or not yet, readable without a suspension. A
    /// resumed stream's replayed stanzas are handled before the stream counts as connected. The module already holds
    /// what the resume carried, so it tells who sent them.
    func roomModule(for accountID: UUID) -> MUCModule? {
        connectionResources[accountID]?.muc
    }

    /// The room module of the client `connectedClient(for:)` returns, readable without a suspension.
    func connectedRoomModule(for accountID: UUID) -> MUCModule? {
        guard case .connected = connectionStates[accountID] else { return nil }
        return connectionResources[accountID]?.muc
    }

    /// The stream management module of the client `connectedClient(for:)` returns, readable without a suspension.
    func connectedStreamManagement(for accountID: UUID) -> StreamManagementModule? {
        guard case .connected = connectionStates[accountID] else { return nil }
        return connectionResources[accountID]?.streamManagement
    }

    /// The service discovery module of the client `client(for:)` returns, connected or not yet, as `roomModule(for:)`
    /// explains.
    func discoveryModule(for accountID: UUID) -> ServiceDiscoveryModule? {
        connectionResources[accountID]?.disco
    }

    /// The presence module of the client `client(for:)` returns, connected or not yet, as `roomModule(for:)` explains.
    func presenceModule(for accountID: UUID) -> PresenceModule? {
        connectionResources[accountID]?.presence
    }

    public func isConnected(_ accountID: UUID) -> Bool {
        if case .connected = connectionStates[accountID] { return true }
        return false
    }

    /// True when at least one account is `.connected`. Drives `WelcomeView`'s contacts-window transition.
    public var hasAnyConnectedAccount: Bool {
        connectionStates.values.contains {
            if case .connected = $0 { return true }
            return false
        }
    }

    public var enabledAccounts: [Account] {
        accounts.filter(\.isEnabled)
    }

    /// Whether the app shows the account's chats: those of an enabled account, and those of a disabled one from a
    /// connect by hand until the user disconnects it. A deleted account's are not shown.
    public func showsChats(of accountID: UUID) -> Bool {
        guard let account = accounts.first(where: { $0.id == accountID }) else { return false }
        return account.isEnabled || connectionResources[accountID] != nil
    }

    public func tlsInfo(for accountID: UUID) -> TLSInfo? {
        connectionResources[accountID]?.client?.tlsInfo
    }

    /// Persists the new certificate fingerprint and clears the warning.
    public func trustNewCertificate(for accountID: UUID) {
        guard let warning = certificateWarnings[accountID],
              accounts.contains(where: { $0.id == accountID }) else { return }
        certificateWarnings[accountID] = nil
        Task {
            try? await store.setCertificateFingerprint(warning.newFingerprint, accountID: accountID)
            try? await loadAccounts()
        }
    }

    /// Notifies all connected clients of app active/inactive state for CSI.
    public func setAppActive(_ active: Bool) async {
        isAppActive = active
        for resources in connectionResources.values {
            if let client = resources.client { await applyCSIState(to: client) }
        }
    }

    /// Rejects the new certificate by disconnecting, which clears the warning.
    public func rejectNewCertificate(for accountID: UUID) async {
        await disconnect(accountID: accountID)
    }

    // MARK: - Connection

    /// `candidate` is a browser sign-in's grant, used for this attempt only. Returns the attempt's ID.
    @discardableResult
    func performConnect(accountID: UUID, candidate: SSOGrant? = nil) async throws -> UUID {
        guard connectionResources[accountID] != nil else { throw CancellationError() }
        let attemptID = UUID()
        connectionResources[accountID]?.attemptID = attemptID
        // A connect without a candidate clears the marker, so its attempt retries as usual.
        connectionResources[accountID]?.candidateAttemptID = candidate == nil ? nil : attemptID
        // Published before the store fetch, so a requested teardown sees the attempt while the fetch is pending.
        connectionStates[accountID] = .connecting

        let account: Account
        let secret: ResolvedSecret
        do {
            let storedAccounts = try await store.fetchAccounts()
            guard let found = storedAccounts.first(where: { $0.id == accountID }) else {
                throw AccountServiceError.accountNotFound(accountID)
            }
            try Task.checkCancellation()
            account = found
            guard connectionResources[accountID]?.attemptID == attemptID else { throw CancellationError() }
            await onSessionStarting?(accountID)
            // Before the resume state is taken, so a provider that cannot be reached leaves it for the next retry.
            secret = try await resolveSecret(for: account, candidate: candidate)
        } catch {
            // Only the current attempt settles its own `.connecting`. A connect that superseded it, or a teardown such
            // as rejecting a certificate, has already published the state.
            if connectionResources[accountID]?.attemptID == attemptID, case .connecting = connectionStates[accountID] {
                connectionStates[accountID] = Task.isCancelled ? .disconnected : .error(connectionErrorText(error, accountID: accountID))
                settleFailedConnect(error, accountID: accountID, candidate: candidate)
            }
            throw error
        }
        guard connectionResources[accountID]?.attemptID == attemptID else { throw CancellationError() }

        let resuming = connectionResources[accountID]?.resumeState
        connectionResources[accountID]?.resumeState = nil
        do {
            try await signInResuming(account: account, attemptID: attemptID, secret: secret, resuming: resuming)
        } catch {
            onRosterSessionEnded?(accountID, attemptID)
            guard connectionResources[accountID]?.attemptID == attemptID else { throw error }
            // Restore the resumable state so the next retry can attempt resumption. After a rejected resume stream
            // management has none left, and the rooms are dropped with it.
            let resumeState = Self.resumeContext(of: connectionResources[accountID])
            connectionResources[accountID]?.resumeState = resumeState
            connectionStates[accountID] = .error(connectionErrorText(error, accountID: accountID))
            settleFailedConnect(error, accountID: accountID, candidate: candidate)
            throw error
        }
        if connectionResources[accountID]?.attemptID == attemptID {
            connectionResources[accountID]?.reconnectAttempts = 0
        }
        return attemptID
    }

    /// Makes `client` the account's session unless the task was cancelled or `attemptID` superseded meanwhile, and
    /// returns whether it did.
    func attach(_ client: XMPPClient, streamManagement sm: StreamManagementModule, accountID: UUID, attemptID: UUID) async -> Bool {
        let muc = await client.module(ofType: MUCModule.self)
        let disco = await client.module(ofType: ServiceDiscoveryModule.self)
        let presence = await client.module(ofType: PresenceModule.self)
        guard !Task.isCancelled, connectionResources[accountID]?.attemptID == attemptID else { return false }
        connectionResources[accountID]?.client = client
        connectionResources[accountID]?.streamManagement = sm
        connectionResources[accountID]?.muc = muc
        connectionResources[accountID]?.disco = disco
        connectionResources[accountID]?.presence = presence
        onRosterSessionStarted?(accountID, attemptID, client)
        startEventConsumption(for: accountID, client: client)
        return true
    }

    /// What the next client takes over from these session modules, or nil when their stream cannot be resumed.
    static func resumeContext(of resources: AccountConnectionResources?) -> StreamResumeContext? {
        guard let state = resources?.streamManagement?.resumeState else { return nil }
        return StreamResumeContext(
            streamManagement: state, rooms: resources?.muc?.resumeState, accountInfo: resources?.disco?.knownAccountInfo,
            presence: resources?.presence?.resumeState
        )
    }

    func buildClient(
        account: Account, secret: SignInSecret, resuming: StreamResumeContext?,
        requireTLSOverride: Bool? = nil
    ) async -> (XMPPClient, StreamManagementModule) {
        await clientFactory.makeClient(
            account: account,
            secret: secret,
            resuming: resuming,
            requireTLSOverride: requireTLSOverride,
            omemoService: omemoService
        )
    }

    // MARK: - Event Consumption

    private func applyCSIState(to client: XMPPClient) async {
        guard let csiModule = await client.module(ofType: CSIModule.self) else { return }
        if isAppActive {
            try? await csiModule.sendActive()
        } else {
            try? await csiModule.sendInactive()
        }
    }

    /// Events count only while the attempt that started consuming them is the account's current one, so a replaced
    /// client's teardown cannot detach the attempt that replaced it.
    private func startEventConsumption(for accountID: UUID, client: XMPPClient) {
        connectionResources[accountID]?.eventTask?.cancel()
        let attemptID = connectionResources[accountID]?.attemptID

        connectionResources[accountID]?.eventTask = Task { [weak self] in
            for await event in client.events {
                guard let self, !Task.isCancelled, connectionResources[accountID]?.attemptID == attemptID else { return }
                handleEvent(event, accountID: accountID)
            }
        }
    }

    func handleEvent(_ event: XMPPEvent, accountID: UUID) {
        switch event {
        case let .connected(jid), let .streamResumed(jid):
            connectionStates[accountID] = .connected(jid)
            checkCertificateFingerprint(accountID: accountID)
            if let client = connectionResources[accountID]?.client {
                Task { await applyCSIState(to: client) }
            }
        case let .disconnected(reason):
            handleDisconnect(reason, accountID: accountID)
        case let .authenticationFailed(failure):
            if failure.kind == .credentialsRejected, connectionResources[accountID]?.holdsCredentialsRejection == true {
                connectionResources[accountID]?.heldCredentialsRejection = event
                return
            }
            connectionStates[accountID] = .error(connectionErrorText(XMPPClientError.authenticationFailed(failure), accountID: accountID))
        case .plainSignInRefused:
            connectionStates[accountID] = .error(XMPPClientError.plainSignInRefusedDescription)
            publishSignInSecurityWarning(accountID: accountID)
        case .messageReceived, .presenceReceived, .iqReceived,
             .rosterUpdated,
             .presenceUpdated, .presenceSubscriptionRequest,
             .presenceSubscriptionApproved, .presenceSubscriptionRevoked,
             .messageCarbonReceived, .messageCarbonSent,
             .archivedMessagesLoaded,
             .chatStateChanged, .messageAcknowledged, .deliveryReceiptReceived,
             .chatMarkerReceived, .messageCorrected, .messageRetracted, .messageReacted, .messageModerated, .messageError,
             .roomJoined, .roomOccupantJoined, .roomOccupantUpdated, .roomOccupantLeft,
             .roomOccupantNickChanged, .roomSubjectChanged,
             .roomInviteReceived, .roomMessageReceived, .mucPrivateMessageReceived, .roomDestroyed,
             .mucSelfPingFailed, .roomJoinRefused,
             .jingleFileTransferReceived, .jingleFileTransferCompleted,
             .jingleFileTransferFailed, .jingleFileTransferProgress,
             .jingleChecksumReceived,
             .pepItemsPublished, .pepItemsRetracted,
             .vcardAvatarHashReceived,
             .blockListLoaded, .contactBlocked, .contactUnblocked,
             .omemoDeviceListReceived, .omemoEncryptedMessageReceived, .omemoSessionEstablished, .omemoSessionAdvanced, .omemoRecipientsPartial, .omemoSetupChanged,
             .oobIQOfferReceived:
            break
        }

        onEvent?(event, accountID)
    }

    // MARK: - Disconnect Messages

    /// The message for a stream error: the server's non-blank text, else a phrase for the condition.
    public nonisolated static func streamErrorMessage(condition: XMPPStreamError?, text: String?) -> String {
        if let text, !text.allSatisfy(\.isWhitespace) { return text }
        return condition?.displayText ?? "The server closed the connection"
    }

    public nonisolated static func connectionLostMessage(_ detail: String) -> String {
        "Connection lost: \(detail)"
    }

    /// Shown while a retry waits for a network route.
    static let noNetworkMessage = "No network connection"

    /// A failed connect's text, naming the account when the server refused its password or knows no such account.
    private func connectionErrorText(_ error: any Error, accountID: UUID) -> String {
        guard let address = accounts.first(where: { $0.id == accountID })?.jid.description else { return error.localizedDescription }
        return Self.signInFailureMessage(error, address: address)
    }

    // MARK: - Private: Disconnect Handling

    private func handleDisconnect(_ reason: DisconnectReason, accountID: UUID) {
        let detached = detachConnectionResources(for: accountID, terminal: false)
        // A browser sign-in's candidate makes one attempt only, and its failure ends that sign-in.
        let reconnects = connectionResources[accountID]?.candidateAttemptID == nil
        switch reason {
        case .requested:
            connectionResources[accountID]?.resumeState = nil
            connectionResources[accountID]?.redirectCount = 0
            connectionStates[accountID] = .disconnected
        case let .streamError(condition, text):
            connectionResources[accountID]?.resumeState = Self.resumeContext(of: detached)
            connectionStates[accountID] = .error(Self.streamErrorMessage(condition: condition, text: text))
            if reconnects, Self.isRetryable(condition) {
                scheduleReconnect(accountID: accountID)
            }
        case let .connectionLost(detail):
            connectionResources[accountID]?.resumeState = Self.resumeContext(of: detached)
            connectionStates[accountID] = .error(Self.connectionLostMessage(detail))
            if reconnects {
                scheduleReconnect(accountID: accountID)
            }
        case let .redirect(host, port):
            let count = (connectionResources[accountID]?.redirectCount ?? 0) + 1
            if !reconnects {
                connectionStates[accountID] = .error(Self.streamErrorMessage(condition: .seeOtherHost, text: nil))
            } else if count > 3 {
                connectionResources[accountID]?.redirectCount = 0
                connectionStates[accountID] = .error("The server redirected too many times")
            } else {
                connectionResources[accountID]?.redirectCount = count
                redirectToHost(host: host, port: port, accountID: accountID, verifiedSCRAMMechanism: detached?.client?.verifiedSCRAMMechanism)
            }
        case let .setupFailed(error):
            // A session whose setup did not complete is never resumed.
            connectionResources[accountID]?.resumeState = nil
            connectionStates[accountID] = .error(error.localizedDescription)
            if reconnects, Self.isTransient(error) {
                scheduleReconnect(accountID: accountID)
            }
        }
    }

    // MARK: - Private: Certificate Fingerprint

    private func checkCertificateFingerprint(accountID: UUID) {
        guard let client = connectionResources[accountID]?.client,
              let currentFingerprint = client.tlsInfo?.certificateSHA256,
              let account = accounts.first(where: { $0.id == accountID })
        else { return }

        let previousFingerprint = account.certificateFingerprint

        if let previous = previousFingerprint, previous != currentFingerprint {
            // Changed fingerprint — defer persistence until user explicitly trusts
            certificateWarnings[accountID] = CertificateWarning(
                accountJID: account.jid.description,
                previousFingerprint: previous,
                newFingerprint: currentFingerprint
            )
        } else if previousFingerprint == nil {
            // First connection (TOFU) — persist silently
            Task {
                try? await store.setCertificateFingerprint(currentFingerprint, accountID: accountID)
                try? await loadAccounts()
            }
        }
    }

    // MARK: - Reconnection

    func cancelReconnect(for accountID: UUID, resetAttempts: Bool) {
        connectionResources[accountID]?.reconnectTask?.cancel()
        connectionResources[accountID]?.reconnectTask = nil
        connectionResources[accountID]?.retryDue = nil
        if resetAttempts {
            connectionResources[accountID]?.reconnectAttempts = 0
        }
    }

    /// `verifiedSCRAMMechanism` is the one the redirected client verified, whose sign-in may not have recorded it yet.
    private func redirectToHost(host: String, port: UInt16?, accountID: UUID, verifiedSCRAMMechanism: String?) {
        let attemptID = UUID()
        connectionResources[accountID]?.attemptID = attemptID
        connectionStates[accountID] = .connecting
        connectionResources[accountID]?.reconnectTask = Task { [weak self] in
            guard !Task.isCancelled, let self else { return }
            do {
                let stored = try await store.fetchAccounts()
                guard !Task.isCancelled, connectionResources[accountID]?.attemptID == attemptID else { return }
                guard var account = stored.first(where: { $0.id == accountID }) else {
                    throw AccountServiceError.accountNotFound(accountID)
                }
                if let verifiedSCRAMMechanism {
                    await forbidPLAIN(for: accountID, verifiedWith: verifiedSCRAMMechanism)
                    account.allowsPLAIN = false
                }
                await onSessionStarting?(accountID)
                let secret = try await resolveSecret(for: account, candidate: nil)
                guard !Task.isCancelled, connectionResources[accountID]?.attemptID == attemptID else { return }
                // Force TLS for redirects to prevent plaintext credential exposure via see-other-host injection.
                try await signInAttempt(
                    account: account, attemptID: attemptID, secret: secret, resuming: nil, requireTLSOverride: true
                ) { client in
                    try await client.connect(host: host, port: port ?? 5222)
                }
                guard connectionResources[accountID]?.attemptID == attemptID else { return }
                connectionResources[accountID]?.reconnectAttempts = 0
                connectionResources[accountID]?.redirectCount = 0
            } catch {
                onRosterSessionEnded?(accountID, attemptID)
                guard !Task.isCancelled, connectionResources[accountID]?.attemptID == attemptID else { return }
                connectionStates[accountID] = .error(connectionErrorText(error, accountID: accountID))
                noteGrantInvalid(error, accountID: accountID)
                // The retry dials the configured host and keeps the redirect count, so a server that goes on
                // redirecting to an unreachable host is still cut off.
                if Self.isRetryable(error) {
                    scheduleReconnect(accountID: accountID)
                }
            }
        }
    }

    /// Schedules the account's next retry after the backoff for the attempts made so far. It waits for a network route
    /// when there is none.
    func scheduleReconnect(accountID: UUID) {
        let attempt = connectionResources[accountID]?.reconnectAttempts ?? 0
        connectionResources[accountID]?.reconnectAttempts = attempt + 1
        connectionResources[accountID]?.retryDue = .now + reconnectDelay(attempt)
        startScheduledRetry(for: accountID)
    }

    /// Whether a failed reconnect can succeed later without the user changing the account, its password, or its
    /// browser sign-in.
    nonisolated static func isRetryable(_ error: any Error) -> Bool {
        if error is CancellationError || error is AccountServiceError { return false }
        if let ssoError = error as? SSOError {
            switch ssoError {
            case .providerUnreachable:
                return true
            case .serverUnsupported, .clientIDRequired, .registrationUnavailable, .authorizationDenied, .cancelled, .timedOut, .browserUnavailable,
                 .grantInvalid, .malformedResponse, .storeFailed:
                return false
            }
        }
        guard let clientError = error as? XMPPClientError else { return true }
        switch clientError {
        case let .authenticationFailed(failure):
            return failure.kind == .temporary
        case .plainSignInRefused, .tlsRequired, .untrustedCertificate, .invalidDomain:
            return false
        // The session's `.disconnected(.setupFailed)` event decides whether it is retried.
        case .sessionSetupFailed:
            return false
        case .notConnected, .alreadyConnected, .connectionFailed, .sendFailed, .tlsNegotiationFailed, .bindingFailed, .sessionFailed,
             .unexpectedStreamState, .timeout, .streamManagementBusy:
            return true
        }
    }

    /// Whether a session whose setup failed with `error` can set up later as a fresh one: the connection failed or timed
    /// out, or the server asked to wait. A refusal that would repeat is not.
    nonisolated static func isTransient(_ error: any Error) -> Bool {
        if let stanzaError = error as? XMPPStanzaError {
            return stanzaError.errorType == .wait
        }
        guard let clientError = error as? XMPPClientError else { return false }
        switch clientError {
        case .timeout, .connectionFailed, .sendFailed, .notConnected:
            return true
        case .alreadyConnected, .tlsRequired, .tlsNegotiationFailed, .untrustedCertificate, .authenticationFailed, .plainSignInRefused,
             .bindingFailed, .sessionFailed, .unexpectedStreamState, .sessionSetupFailed, .streamManagementBusy, .invalidDomain:
            return false
        }
    }

    /// Whether a session the server ended with `condition` can come back by itself. A conflict means another session
    /// took the resource over, so reconnecting would only take it back.
    private nonisolated static func isRetryable(_ condition: XMPPStreamError?) -> Bool {
        guard let condition else { return true }
        switch condition {
        case .connectionTimeout, .internalServerError, .remoteConnectionFailed, .reset, .resourceConstraint, .seeOtherHost,
             .systemShutdown, .undefinedCondition:
            return true
        case .badFormat, .badNamespacePrefix, .conflict, .hostGone, .hostUnknown, .improperAddressing, .invalidFrom,
             .invalidNamespace, .invalidXML, .notAuthorized, .notWellFormed, .policyViolation, .restrictedXML,
             .unsupportedEncoding, .unsupportedFeature, .unsupportedStanzaType, .unsupportedVersion:
            return false
        }
    }
}

extension AccountService {
    /// Whether `client` is still the account's connected client and takes stanzas. The client is asked too, since the
    /// account's state lags one that is tearing down.
    func isConnected(through client: XMPPClient, accountID: UUID) async -> Bool {
        await client.acceptsStanzas && connectedClient(for: accountID) === client
    }
}
