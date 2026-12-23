import Foundation

public protocol PersistenceStore: Sendable {
    // MARK: - Accounts

    func fetchAccounts() async throws -> [Account]
    func saveAccount(_ account: Account) async throws
    /// Saves a new account unless one with its address is stored, checking and saving in one step. Returns whether it
    /// saved the account.
    func insertAccount(_ account: Account) async throws -> Bool
    func deleteAccount(_ id: UUID) async throws
    /// Writes only the order `fetchAccounts` returns, which `saveAccount` leaves as stored. Accounts the list leaves out
    /// follow the listed ones in their current order. IDs of no stored account are ignored. Keeps the stored order when
    /// the write fails.
    func setAccountOrder(_ accountIDs: [UUID]) async throws
    /// Writes only the setting `change` names. Throws when the account does not exist, and keeps the stored setting when
    /// the write fails.
    func updateAccountSetting(_ change: AccountSettingChange, accountID: UUID) async throws
    /// Writes only the server certificate fingerprint the account trusts. Throws when the account does not exist, and
    /// keeps the stored fingerprint when the write fails.
    func setCertificateFingerprint(_ fingerprint: String, accountID: UUID) async throws
    /// Writes only whether the account sends its password to a server offering only PLAIN, which `saveAccount` leaves
    /// as stored. Throws when the account does not exist, and keeps the stored setting when the write fails.
    func setAllowsPLAIN(_ allowsPLAIN: Bool, accountID: UUID) async throws
    /// Writes only how the account signs in, which `saveAccount` leaves as stored. Throws when the account does not
    /// exist, and keeps the stored method when the write fails.
    func setSignInMethod(_ method: SignInMethod, accountID: UUID) async throws
    /// The channel search services' rate limits the account waits out, by service address.
    func fetchChannelSearchLimits(accountID: UUID) async throws -> [String: ChannelSearchLimit]
    /// Changes only the account's channel search rate limits, which `saveAccount` leaves as stored. `change` gets them as
    /// stored at the write, so it keeps a limit another search recorded since the caller read them.
    func updateChannelSearchLimits(accountID: UUID, _ change: @Sendable (inout [String: ChannelSearchLimit]) -> Void) async throws

    // MARK: - Contacts

    func fetchContacts(for accountID: UUID) async throws -> [Contact]
    func upsertContact(_ contact: Contact) async throws
    func deleteContact(_ id: UUID) async throws
    func applyRosterMutation(_ mutation: RosterMutation) async throws -> [Contact]
    @discardableResult
    func updateContactIfExists(_ id: UUID, accountID: UUID, update: ContactMetadataUpdate) async throws -> Bool

    // MARK: - Conversations

    func fetchConversations(for accountID: UUID) async throws -> [Conversation]
    func fetchConversation(jid: String, type: Conversation.ConversationType, accountID: UUID?, importSourceJID: String?) async throws -> Conversation?
    func fetchConversations(importSourceJID: String) async throws -> [Conversation]
    func upsertConversation(_ conversation: Conversation) async throws
    /// Returns the stored conversation with `candidate`'s account, address, type and occupant nickname, or stores
    /// `candidate` and returns it, looking and storing in one step.
    func findOrInsertConversation(_ candidate: Conversation) async throws -> Conversation
    /// Changes an existing conversation's row and returns the conversation as stored afterwards, or `nil` when no
    /// row with that ID exists. `change` is applied to the row as it is stored, not to a copy the caller read
    /// earlier, so it writes only what it sets and cannot undo what another writer stored meanwhile. Unlike
    /// `upsertConversation`, this never inserts, so stale in-flight async work can't resurrect a conversation deleted
    /// while it was awaiting.
    @discardableResult
    func updateConversation(_ conversationID: UUID, _ change: @Sendable (inout Conversation) -> Void) async throws -> Conversation?
    func fetchAllConversations() async throws -> [Conversation]
    func deleteConversation(_ conversationID: UUID) async throws

    // MARK: - Account Cleanup

    func unlinkConversations(for accountID: UUID, restoreImportSourceJID: String) async throws
    func deleteConversations(for accountID: UUID) async throws
    func deleteContacts(for accountID: UUID) async throws

    // MARK: - Link Previews

    func fetchLinkPreview(for url: String) async throws -> LinkPreview?
    func upsertLinkPreview(_ preview: LinkPreview) async throws
}
