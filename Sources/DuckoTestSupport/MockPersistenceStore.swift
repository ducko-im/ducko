import DuckoCore
import Foundation

public actor MockPersistenceStore: PersistenceStore {
    public var accounts: [Account] = []
    public var channelSearchLimits: [UUID: [String: ChannelSearchLimit]] = [:]
    private var fetchAccountsError: Error?
    private var fetchChannelSearchLimitsError: Error?
    private var signInMethodWriteError: Error?

    private var fetchContactsError: Error?

    /// Makes `fetchContacts(for:)` throw `error` until it is set back to nil.
    public func setFetchContactsError(_ error: Error?) {
        fetchContactsError = error
    }

    public func setFetchAccountsError(_ error: Error?) {
        fetchAccountsError = error
    }

    public func setFetchChannelSearchLimitsError(_ error: Error?) {
        fetchChannelSearchLimitsError = error
    }

    public func setSignInMethodWriteError(_ error: Error?) {
        signInMethodWriteError = error
    }

    /// Makes the first `fetchAccounts` after the next successful `setSignInMethod` throw `error`, once.
    public func failFetchAccountsOnceAfterSignInMethodWrite(_ error: Error) {
        fetchAccountsErrorAfterSignInMethodWrite = (error, armed: false)
    }

    private var fetchAccountsErrorAfterSignInMethodWrite: (error: Error, armed: Bool)?
    private var signInMethodWriteGate: (entered: AsyncSemaphore, release: AsyncSemaphore)?

    /// Holds the next `setSignInMethod` until `release` is signaled, signaling `entered` once it is held.
    public func installSignInMethodWriteGate(entered: AsyncSemaphore, release: AsyncSemaphore) {
        signInMethodWriteGate = (entered, release)
    }

    private var accountSettingWriteError: Error?
    /// How many `updateAccountSetting` calls arrived, the failed ones included.
    public private(set) var accountSettingWriteCount = 0
    private var certificateFingerprintWriteGate: (entered: AsyncSemaphore, release: AsyncSemaphore)?

    /// Makes every `updateAccountSetting` throw `error` from now on, or stop throwing.
    public func setAccountSettingWriteError(_ error: Error?) {
        accountSettingWriteError = error
    }

    /// Holds the next `setCertificateFingerprint` until `release` is signaled, signaling `entered` once it is held.
    public func installCertificateFingerprintWriteGate(entered: AsyncSemaphore, release: AsyncSemaphore) {
        certificateFingerprintWriteGate = (entered, release)
    }

    private var deleteAccountError: Error?
    private var setAccountOrderError: Error?
    private var accountInsertedAlongside: Account?

    /// Makes every `deleteAccount` throw `error` from now on, or stop throwing.
    public func setDeleteAccountError(_ error: Error?) {
        deleteAccountError = error
    }

    /// Makes every `setAccountOrder` throw `error` from now on, or stop throwing.
    public func setSetAccountOrderError(_ error: Error?) {
        setAccountOrderError = error
    }

    /// Stores `account` right after the next `insertAccount` stores its own, as another process inserting the same
    /// address at the same time would.
    public func insertAlongsideNextInsert(_ account: Account) {
        accountInsertedAlongside = account
    }

    public var contacts: [Contact] = []
    public var conversations: [Conversation] = []
    public var linkPreviews: [LinkPreview] = []
    /// Test seam: when set, `fetchConversations(for:)` throws this instead of returning, so the
    /// account-aware cache's failed-fetch-leaves-the-slot-intact path is exercisable.
    public var fetchConversationsError: Error?
    /// Test seam: when installed, `fetchContacts(for:)` signals `entered` (the store read is in flight)
    /// and then awaits `release` before returning, so a test can interleave a teardown between the read
    /// and the caller's cache write. Nil → no gating.
    private var fetchContactsGateEntered: AsyncSemaphore?
    private var fetchContactsGateRelease: AsyncSemaphore?

    private var updateConversationError: Error?
    private var fetchConversationError: Error?
    private var conversationWriteGate: (entered: AsyncSemaphore, release: AsyncSemaphore)?
    private var conversationDeleteGate: (entered: AsyncSemaphore, release: AsyncSemaphore)?
    private var fetchAccountsGate: (entered: AsyncSemaphore, release: AsyncSemaphore)?
    private var fetchConversationGate: (entered: AsyncSemaphore, release: AsyncSemaphore)?
    private var fetchConversationsGate: (entered: AsyncSemaphore, release: AsyncSemaphore)?
    private var contactCaptureGate: (entered: AsyncSemaphore, release: AsyncSemaphore)?
    private var contactWriteGate: (entered: AsyncSemaphore, release: AsyncSemaphore)?
    private var rosterApplyGate: (entered: AsyncSemaphore, release: AsyncSemaphore)?
    private var rosterApplyFailures = 0
    private var contactUpdateFailures = 0
    public private(set) var rosterMutations: [RosterMutation] = []

    public enum RosterFailure: Error { case injected, missingAccount }

    public func installContactCaptureGate(entered: AsyncSemaphore, release: AsyncSemaphore) {
        contactCaptureGate = (entered, release)
    }

    public func installContactWriteGate(entered: AsyncSemaphore, release: AsyncSemaphore) {
        contactWriteGate = (entered, release)
    }

    public func installRosterApplyGate(entered: AsyncSemaphore, release: AsyncSemaphore) {
        rosterApplyGate = (entered, release)
    }

    public func failNextRosterApplications(_ count: Int = 1) {
        rosterApplyFailures = count
    }

    /// Makes the next `count` contact metadata updates throw `RosterFailure.injected`, as a failed local write would.
    public func failNextContactUpdates(_ count: Int = 1) {
        contactUpdateFailures = count
    }

    public init() {}

    /// Holds the next `fetchAccounts` until `release` is signaled, signaling `entered` once it is held.
    public func installFetchAccountsGate(entered: AsyncSemaphore, release: AsyncSemaphore) {
        fetchAccountsGate = (entered, release)
    }

    /// Holds the next `fetchConversation(jid:type:accountID:importSourceJID:)` until `release` is signaled, signaling
    /// `entered` once it is held.
    public func installFetchConversationGate(entered: AsyncSemaphore, release: AsyncSemaphore) {
        fetchConversationGate = (entered, release)
    }

    /// Holds the next `fetchConversations(for:)` until `release` is signaled, signaling `entered` once it is held.
    public func installFetchConversationsGate(entered: AsyncSemaphore, release: AsyncSemaphore) {
        fetchConversationsGate = (entered, release)
    }

    /// Holds the next conversation write until `release` is signaled, signaling `entered` once it is held.
    public func installConversationWriteGate(entered: AsyncSemaphore, release: AsyncSemaphore) {
        conversationWriteGate = (entered, release)
    }

    /// Makes every `fetchConversation` by address throw `error` until it is set back to nil.
    public func setFetchConversationError(_ error: Error?) {
        fetchConversationError = error
    }

    /// Makes every `updateConversation` throw `error`, changing nothing, until it is set back to nil.
    public func setUpdateConversationError(_ error: Error?) {
        updateConversationError = error
    }

    private func awaitConversationWriteGate() async {
        guard let gate = conversationWriteGate else { return }
        conversationWriteGate = nil
        await gate.entered.signal()
        await gate.release.wait()
    }

    /// Holds the next `deleteConversation` until `release` is signaled, signaling `entered` once it is held.
    public func installConversationDeleteGate(entered: AsyncSemaphore, release: AsyncSemaphore) {
        conversationDeleteGate = (entered, release)
    }

    public func installFetchContactsGate(entered: AsyncSemaphore, release: AsyncSemaphore) {
        fetchContactsGateEntered = entered
        fetchContactsGateRelease = release
    }

    public func clearFetchContactsGate() {
        fetchContactsGateEntered = nil
        fetchContactsGateRelease = nil
    }

    public func setFetchConversationsError(_ error: Error?) {
        fetchConversationsError = error
    }

    public func addAccount(_ account: Account) {
        accounts.append(account)
    }

    public func addConversation(_ conversation: Conversation) {
        conversations.append(conversation)
    }

    // MARK: - Accounts

    public func fetchAccounts() async throws -> [Account] {
        if let gate = fetchAccountsGate {
            fetchAccountsGate = nil
            await gate.entered.signal()
            await gate.release.wait()
        }
        if let fetchAccountsError { throw fetchAccountsError }
        if let failure = fetchAccountsErrorAfterSignInMethodWrite, failure.armed {
            fetchAccountsErrorAfterSignInMethodWrite = nil
            throw failure.error
        }
        return accounts
    }

    public func insertAccount(_ account: Account) async throws -> Bool {
        guard try await !fetchAccounts().contains(where: { $0.jid == account.jid }) else { return false }
        try await saveAccount(account)
        if let other = accountInsertedAlongside {
            accountInsertedAlongside = nil
            accounts.append(other)
        }
        return true
    }

    public func saveAccount(_ account: Account) async throws {
        if let index = accounts.firstIndex(where: { $0.id == account.id }) {
            let stored = accounts[index]
            accounts[index] = account
            accounts[index].rosterVersion = stored.rosterVersion
            accounts[index].allowsPLAIN = stored.allowsPLAIN
            accounts[index].signInMethod = stored.signInMethod
        } else {
            accounts.append(account)
        }
    }

    public func deleteAccount(_ id: UUID) async throws {
        if let deleteAccountError { throw deleteAccountError }
        accounts.removeAll { $0.id == id }
        channelSearchLimits[id] = nil
    }

    public func setAccountOrder(_ accountIDs: [UUID]) async throws {
        if let setAccountOrderError { throw setAccountOrderError }
        var listedIDs = Set<UUID>()
        let listed = accountIDs.compactMap { id in listedIDs.insert(id).inserted ? accounts.first { $0.id == id } : nil }
        accounts = listed + accounts.filter { !listedIDs.contains($0.id) }
    }

    public func updateAccountSetting(_ change: AccountSettingChange, accountID: UUID) async throws {
        accountSettingWriteCount += 1
        if let accountSettingWriteError { throw accountSettingWriteError }
        guard let index = accounts.firstIndex(where: { $0.id == accountID }) else {
            throw AccountService.AccountServiceError.accountNotFound(accountID)
        }
        switch change {
        case let .displayName(displayName):
            accounts[index].displayName = displayName
        case let .endpoint(host, port):
            accounts[index].host = host
            accounts[index].port = port
        case let .resource(resource):
            accounts[index].resource = resource
        case let .isEnabled(isEnabled):
            accounts[index].isEnabled = isEnabled
        case let .connectOnLaunch(connectOnLaunch):
            accounts[index].connectOnLaunch = connectOnLaunch
        case let .requireTLS(requireTLS):
            accounts[index].requireTLS = requireTLS
        }
    }

    public func setCertificateFingerprint(_ fingerprint: String, accountID: UUID) async throws {
        if let gate = certificateFingerprintWriteGate {
            certificateFingerprintWriteGate = nil
            await gate.entered.signal()
            await gate.release.wait()
        }
        guard let index = accounts.firstIndex(where: { $0.id == accountID }) else {
            throw AccountService.AccountServiceError.accountNotFound(accountID)
        }
        accounts[index].certificateFingerprint = fingerprint
    }

    public func setAllowsPLAIN(_ allowsPLAIN: Bool, accountID: UUID) async throws {
        guard let index = accounts.firstIndex(where: { $0.id == accountID }) else {
            throw AccountService.AccountServiceError.accountNotFound(accountID)
        }
        accounts[index].allowsPLAIN = allowsPLAIN
    }

    public func setSignInMethod(_ method: SignInMethod, accountID: UUID) async throws {
        if let gate = signInMethodWriteGate {
            signInMethodWriteGate = nil
            await gate.entered.signal()
            await gate.release.wait()
        }
        if let signInMethodWriteError { throw signInMethodWriteError }
        guard let index = accounts.firstIndex(where: { $0.id == accountID }) else {
            throw AccountService.AccountServiceError.accountNotFound(accountID)
        }
        accounts[index].signInMethod = method
        fetchAccountsErrorAfterSignInMethodWrite?.armed = true
    }

    public func fetchChannelSearchLimits(accountID: UUID) async throws -> [String: ChannelSearchLimit] {
        if let fetchChannelSearchLimitsError { throw fetchChannelSearchLimitsError }
        return channelSearchLimits[accountID] ?? [:]
    }

    public func updateChannelSearchLimits(accountID: UUID, _ change: @Sendable (inout [String: ChannelSearchLimit]) -> Void) async throws {
        guard accounts.contains(where: { $0.id == accountID }) else { return }
        var limits = channelSearchLimits[accountID] ?? [:]
        change(&limits)
        channelSearchLimits[accountID] = limits.isEmpty ? nil : limits
    }

    // MARK: - Contacts

    public func fetchContacts(for accountID: UUID) async throws -> [Contact] {
        if let fetchContactsError { throw fetchContactsError }
        if let entered = fetchContactsGateEntered, let release = fetchContactsGateRelease {
            await entered.signal()
            await release.wait()
        }
        let result = contacts.filter { $0.accountID == accountID }
        if let gate = contactCaptureGate {
            contactCaptureGate = nil
            await gate.entered.signal()
            await gate.release.wait()
        }
        return result
    }

    public func upsertContact(_ contact: Contact) async throws {
        if let index = contacts.firstIndex(where: { $0.id == contact.id }) {
            contacts[index] = contact
        } else {
            contacts.append(contact)
        }
    }

    public func deleteContact(_ id: UUID) async throws {
        contacts.removeAll { $0.id == id }
    }

    public func applyRosterMutation(_ mutation: RosterMutation) async throws -> [Contact] {
        if let gate = rosterApplyGate {
            rosterApplyGate = nil
            await gate.entered.signal()
            await gate.release.wait()
        }
        try Task.checkCancellation()
        guard let accountIndex = accounts.firstIndex(where: { $0.id == mutation.accountID }) else {
            throw RosterFailure.missingAccount
        }
        rosterMutations.append(mutation)
        if rosterApplyFailures > 0 {
            rosterApplyFailures -= 1
            throw RosterFailure.injected
        }
        let items: [RosterMutation.Item]
        switch mutation.contents {
        case let .snapshot(snapshot):
            items = snapshot
            let retained = Set(snapshot.filter { !$0.isRemoval }.map(\.jid))
            contacts.removeAll { $0.accountID == mutation.accountID && !retained.contains($0.jid) }
        case let .delta(item): items = [item]
        }
        for item in items {
            let index = contacts.firstIndex { $0.accountID == mutation.accountID && $0.jid == item.jid }
            if item.isRemoval {
                if let index { contacts.remove(at: index) }
            } else if let index {
                contacts[index] = item.merging(into: contacts[index], accountID: mutation.accountID, blockedBareJIDs: mutation.blockedBareJIDs)
            } else {
                contacts.append(item.merging(into: nil, accountID: mutation.accountID, blockedBareJIDs: mutation.blockedBareJIDs))
            }
        }
        accounts[accountIndex].rosterVersion = mutation.version
        return contacts.filter { $0.accountID == mutation.accountID }
    }

    @discardableResult
    public func updateContactIfExists(_ id: UUID, accountID: UUID, update: ContactMetadataUpdate) async throws -> Bool {
        if let gate = contactWriteGate {
            contactWriteGate = nil
            await gate.entered.signal()
            await gate.release.wait()
        }
        try Task.checkCancellation()
        if contactUpdateFailures > 0 {
            contactUpdateFailures -= 1
            throw RosterFailure.injected
        }
        guard let index = contacts.firstIndex(where: { $0.id == id && $0.accountID == accountID }) else { return false }
        update.apply(to: &contacts[index])
        return true
    }

    // MARK: - Conversations

    public func fetchConversations(for accountID: UUID) async throws -> [Conversation] {
        if let gate = fetchConversationsGate {
            fetchConversationsGate = nil
            await gate.entered.signal()
            await gate.release.wait()
        }
        if let fetchConversationsError { throw fetchConversationsError }
        return conversations.filter { $0.accountID == accountID }
    }

    public func fetchConversations(importSourceJID: String) async throws -> [Conversation] {
        conversations.filter { $0.importSourceJID == importSourceJID }
    }

    public func fetchConversation(jid: String, type: Conversation.ConversationType, accountID: UUID?, importSourceJID: String?) async throws -> Conversation? {
        if let gate = fetchConversationGate {
            fetchConversationGate = nil
            await gate.entered.signal()
            await gate.release.wait()
        }
        if let fetchConversationError { throw fetchConversationError }
        return conversations.first { $0.jid.description == jid && $0.type == type && $0.accountID == accountID && $0.importSourceJID == importSourceJID }
    }

    public func upsertConversation(_ conversation: Conversation) async throws {
        await awaitConversationWriteGate()
        if let index = conversations.firstIndex(where: { $0.id == conversation.id }) {
            conversations[index] = conversation
        } else {
            conversations.append(conversation)
        }
    }

    public func findOrInsertConversation(_ candidate: Conversation) async throws -> Conversation {
        await awaitConversationWriteGate()
        let stored = conversations.first {
            $0.accountID == candidate.accountID && $0.jid == candidate.jid && $0.type == candidate.type && $0.occupantNickname == candidate.occupantNickname
        }
        if let stored { return stored }
        conversations.append(candidate)
        return candidate
    }

    @discardableResult
    public func updateConversation(_ conversationID: UUID, _ change: @Sendable (inout Conversation) -> Void) async throws -> Conversation? {
        await awaitConversationWriteGate()
        if let updateConversationError { throw updateConversationError }
        guard let index = conversations.firstIndex(where: { $0.id == conversationID }) else { return nil }
        change(&conversations[index])
        return conversations[index]
    }

    public func fetchAllConversations() async throws -> [Conversation] {
        conversations
    }

    public func deleteConversation(_ conversationID: UUID) async throws {
        if let gate = conversationDeleteGate {
            conversationDeleteGate = nil
            await gate.entered.signal()
            await gate.release.wait()
        }
        conversations.removeAll { $0.id == conversationID }
    }

    // MARK: - Account Cleanup

    public func unlinkConversations(for accountID: UUID, restoreImportSourceJID: String) async throws {
        for index in conversations.indices where conversations[index].accountID == accountID {
            conversations[index].accountID = nil
            conversations[index].importSourceJID = restoreImportSourceJID
        }
    }

    public func deleteConversations(for accountID: UUID) async throws {
        conversations.removeAll { $0.accountID == accountID }
    }

    public func deleteContacts(for accountID: UUID) async throws {
        contacts.removeAll { $0.accountID == accountID }
    }

    // MARK: - Link Previews

    public func fetchLinkPreview(for url: String) async throws -> LinkPreview? {
        linkPreviews.first { $0.url == url }
    }

    public func upsertLinkPreview(_ preview: LinkPreview) async throws {
        if let index = linkPreviews.firstIndex(where: { $0.url == preview.url }) {
            linkPreviews[index] = preview
        } else {
            linkPreviews.append(preview)
        }
    }
}
