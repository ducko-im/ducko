import DuckoXMPP
import Foundation

@MainActor @Observable
public final class RosterService {
    /// Per-account groups. `groups` is the rebuilt merge of every slot, so a roster load on one
    /// account never drops another's. Source of truth behind the published merge — mutate slots
    /// through `setGroups`/`clearGroups` so the cache stays current.
    private var groupsByAccount: [UUID: [ContactGroup]] = [:]
    /// Load-generation counter, bumped whenever an account's session ends. A suspended roster-load handler
    /// captures the generation before its store read and re-checks it before writing or publishing, so an ended
    /// session's handler can't write after it. Mirrors `OMEMOService.seenDeviceLoadGeneration`.
    private var groupsLoadGeneration: [UUID: UInt64] = [:]
    /// Each account's groups as the contact list showed them before the account left it, disabled or deleted. An open
    /// chat still names the contact and shows their photo from here until the roster loads again.
    private var groupsBeforeRemoval: [UUID: [ContactGroup]] = [:]
    /// Each connected account's block list (XEP-0191), as the server last announced it.
    private var blockListByAccount: [UUID: [JID]] = [:]

    /// Per-account groups merged into one section per name (Adium-style), so a
    /// multi-account setup doesn't show duplicate same-named sections. Each row
    /// keeps its account-scoped selection identity via `Contact.accountID`, and the
    /// name is a safe `ForEach`/`onlineCounts` id because names are unique post-merge.
    /// Stored (not computed) so `@Observable` tracks it and the merge runs once per mutation, not per read.
    public private(set) var groups: [ContactGroup] = []

    private var synchronization: [UUID: RosterSynchronization] = [:]
    private var loadRevisions: [UUID: UInt64] = [:]
    private var retiredTasks: [UUID: Task<Void, Never>] = [:]
    /// The contacts, by `Contact.id`, whose update is still saving. A second update would otherwise be checked against
    /// the roster before the first one lands, and overwrite it unseen.
    private var updatingContactIDs: Set<UUID> = []
    private let synchronizationSleep: @Sendable (Duration) async throws -> Void
    private let synchronizationNow: @Sendable () -> ContinuousClock.Instant
    private let store: any PersistenceStore
    private weak var accountService: AccountService?
    private weak var presenceService: PresenceService?

    public convenience init(store: any PersistenceStore) {
        self.init(store: store, synchronizationSleep: { try await Task.sleep(for: $0) }, synchronizationNow: { .now })
    }

    init(store: any PersistenceStore, synchronizationSleep: @Sendable @escaping (Duration) async throws -> Void,
         synchronizationNow: @Sendable @escaping () -> ContinuousClock.Instant) {
        self.store = store
        self.synchronizationSleep = synchronizationSleep
        self.synchronizationNow = synchronizationNow
    }

    // MARK: - Wiring

    func setAccountService(_ service: AccountService) {
        accountService = service
    }

    func setPresenceService(_ service: PresenceService) {
        presenceService = service
    }

    public enum RosterServiceError: Error, LocalizedError {
        case notConnected(UUID)
        case invalidJID(String)
        case preApprovalUnavailable(UUID)

        public var errorDescription: String? {
            switch self {
            case .notConnected: notConnectedDescription
            case let .invalidJID(string): "Invalid JID: \(string)"
            case .preApprovalUnavailable: "The server can't share your status before they ask."
            }
        }
    }

    // MARK: - Public API

    public func contact(jidString: String) -> Contact? {
        Self.contact(jidString: jidString, in: groups)
    }

    /// Account-scoped lookup. Prefer this when the account is known: `contact(jidString:)`
    /// returns the first match across all accounts, so it resolves the wrong account when
    /// the same JID is on two.
    public func contact(jidString: String, accountID: UUID) -> Contact? {
        groupsByAccount[accountID].flatMap { Self.contact(jidString: jidString, in: $0) }
    }

    /// The contact as the roster holds them, or once the account left the contact list, as the list last showed them.
    /// Read only their name and photo from it, since the rest may be out of date.
    public func knownContact(jidString: String, accountID: UUID) -> Contact? {
        contact(jidString: jidString, accountID: accountID)
            ?? groupsBeforeRemoval[accountID].flatMap { Self.contact(jidString: jidString, in: $0) }
    }

    /// Whether `knownContact` has a roster to read for the account. False for one whose roster was not loaded since
    /// launch, such as an account that was already disabled then, and for a deleted one.
    public func holdsRoster(for accountID: UUID) -> Bool {
        groupsByAccount[accountID] != nil || groupsBeforeRemoval[accountID] != nil
    }

    /// The known contact's name for an address that may name one of their devices.
    public func knownContactName(jidString: String, accountID: UUID) -> String? {
        let bareJIDString = JID.parse(jidString)?.bareJID.description ?? jidString
        return knownContact(jidString: bareJIDString, accountID: accountID)?.displayName
    }

    /// The groups the account's contacts name, sorted. Read from the contacts rather than the sections, so a group a
    /// server actually calls "Ungrouped" is listed and the section for contacts without a group is not.
    public func groupNames(for accountID: UUID) -> [String] {
        // A contact appears once per group it holds, so each is read once.
        var seen = Set<UUID>()
        var names = Set<String>()
        for contact in (groupsByAccount[accountID] ?? []).lazy.flatMap(\.contacts) where seen.insert(contact.id).inserted {
            names.formUnion(contact.groups)
        }
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private static func contact(jidString: String, in groups: [ContactGroup]) -> Contact? {
        groups.lazy.flatMap(\.contacts).first { $0.jid.description == jidString }
    }

    /// Accounts whose roster contains `jidString` (a bare JID), deduped so a contact appearing in
    /// multiple groups under one account is counted once. A duplicated JID — `count > 1` — drives
    /// the account indicator shown on roster rows and chat tabs.
    public func accountIDs(forBareJID jidString: String) -> Set<UUID> {
        var result: Set<UUID> = []
        for (accountID, groups) in groupsByAccount
            where groups.contains(where: { $0.contacts.contains { $0.jid.description == jidString } }) {
            result.insert(accountID)
        }
        return result
    }

    /// The account's contacts as the store has them, photos included, whether or not the account is enabled. Unlike
    /// `loadContacts(for:)` it publishes nothing to the contact list.
    public func storedContacts(for accountID: UUID) async throws -> [Contact] {
        try await store.fetchContacts(for: accountID)
    }

    public func loadContacts(for accountID: UUID) async throws {
        let generationBeforeAwait = groupsLoadGeneration[accountID, default: 0]
        loadRevisions[accountID, default: 0] &+= 1
        let revision = loadRevisions[accountID]
        let contacts = try await store.fetchContacts(for: accountID)
        guard generationUnchanged(generationBeforeAwait, for: accountID), loadRevisions[accountID] == revision, isListed(accountID) else { return }
        setGroups(ContactGroup.grouping(contacts), for: accountID)
    }

    /// The current content generation for `accountID`. An external caller that mutates a contact and then
    /// refreshes the roster captures this before its first `await`, re-checks it before its own store write, and
    /// reloads via `loadContacts(for:ifGenerationUnchangedSince:)`. A session that ended during the await then has
    /// its change neither written nor republished. Plain `loadContacts` captures a fresh generation of its own, so it
    /// cannot guard a reload after an await.
    public func contentGeneration(for accountID: UUID) -> UInt64 {
        groupsLoadGeneration[accountID, default: 0]
    }

    /// Reloads `accountID`'s contacts only if its content generation is unchanged since `captured`.
    public func loadContacts(for accountID: UUID, ifGenerationUnchangedSince captured: UInt64) async throws {
        guard generationUnchanged(captured, for: accountID) else { return }
        try await loadContacts(for: accountID)
    }

    public func addContact(jid: BareJID, name: String?, groups: [String], accountID: UUID) async throws -> RosterCommandOutcome {
        try await changeContact(operation: .add, jid: jid, name: name, groups: groups, accountID: accountID)
    }

    public func removeContact(_ contact: Contact, accountID: UUID) async throws -> RosterCommandOutcome {
        try await changeContact(operation: .remove, jid: contact.jid, name: nil, groups: [], accountID: accountID)
    }

    public func addContact(jidString: String, name: String?, groups: [String], accountID: UUID) async throws -> RosterCommandOutcome {
        guard let jid = BareJID.parse(jidString) else { throw RosterServiceError.invalidJID(jidString) }
        return try await addContact(jid: jid, name: name, groups: groups, accountID: accountID)
    }

    public func removeContact(jidString: String, accountID: UUID) async throws -> RosterCommandOutcome {
        guard let jid = BareJID.parse(jidString) else { throw RosterServiceError.invalidJID(jidString) }
        return try await changeContact(operation: .remove, jid: jid, name: nil, groups: [], accountID: accountID)
    }

    /// Saves a roster contact's name and groups to the server without asking for their status. `contact` is the
    /// contact as the change began. Nothing is sent when the roster no longer lists that contact at its address, or
    /// while the roster is still syncing or could not be synchronized. Nothing is sent either when the roster's name
    /// and groups, taken together, match neither `contact`'s nor the ones this update saves, or while another update of
    /// the same contact is still saving. With `clearsAlias`, the private alias is cleared once the roster matches the
    /// change.
    public func updateContact(_ contact: Contact, name: String?, groups: [String], clearsAlias: Bool, accountID: UUID) async throws -> RosterCommandOutcome {
        guard updatingContactIDs.insert(contact.id).inserted else {
            throw RosterCommandError(
                operation: .update, accountID: accountID, jid: contact.jid.description, status: .notSent,
                detail: "A change to this contact is still saving. Try again in a moment"
            )
        }
        defer { updatingContactIDs.remove(contact.id) }
        let outcome = try await changeContact(operation: .update, jid: contact.jid, expected: contact, name: name, groups: groups, accountID: accountID)
        guard clearsAlias, outcome.localStatus == .synchronized else { return outcome }
        let generationBeforeAwait = groupsLoadGeneration[accountID, default: 0]
        try await store.updateContactIfExists(contact.id, accountID: accountID, update: .alias(nil))
        // A purge during the metadata update would otherwise let the follow-up loadContacts (fresh generation) republish.
        guard generationUnchanged(generationBeforeAwait, for: accountID) else { return outcome }
        try await loadContacts(for: accountID)
        return outcome
    }

    /// Applies `change` to a contact's groups, keeping its roster name and private alias. `contact` is the contact as
    /// the change began, and the change is refused as `updateContact` refuses it.
    public func regroup(_ contact: Contact, change: RosterGroupChange) async throws -> RosterCommandOutcome {
        try await updateContact(
            contact, name: contact.name, groups: change.applied(to: contact.groups), clearsAlias: false, accountID: contact.accountID
        )
    }

    /// `expected` is the contact an update was made for.
    private func changeContact(operation: RosterCommandOutcome.Operation, jid: BareJID, expected: Contact? = nil, name: String?, groups: [String], accountID: UUID) async throws -> RosterCommandOutcome {
        func notSent(_ detail: String) -> RosterCommandError {
            RosterCommandError(operation: operation, accountID: accountID, jid: jid.description, status: .notSent, detail: detail)
        }
        guard let client = accountService?.connectedClient(for: accountID), let owner = synchronization[accountID],
              let module = await client.module(ofType: RosterModule.self), synchronization[accountID] === owner else {
            throw notSent("The account is not connected")
        }
        do {
            try Task.checkCancellation()
        } catch {
            throw notSent("The action was canceled")
        }
        if let expected {
            guard let current = contact(jidString: jid.description, accountID: accountID) else {
                throw RosterCommandError.contactRemoved(operation: operation, accountID: accountID, jid: jid.description)
            }
            guard current.id == expected.id else {
                throw RosterCommandError.contactReplaced(operation: operation, accountID: accountID, jid: jid.description)
            }
            // Another device may have edited the contact meanwhile. A changed subscription leaves the edit valid, and
            // so does a roster that already holds this update's values, since sending them overwrites nothing. Name
            // and groups count as one pair, so a roster holding one field from each side is refused.
            guard current.holds(name: expected.name, groups: expected.groups) || current.holds(name: name, groups: groups) else {
                throw notSent("The contact changed in the meantime. Check it and try again")
            }
            guard owner.isSettled else {
                throw notSent(owner.isDegraded ? RosterSynchronization.Failure.degraded.localizedDescription : "The contact list is still syncing. Try again in a moment")
            }
        }
        let acknowledgedAt: ContinuousClock.Instant
        do {
            acknowledgedAt = switch operation {
            case .add, .update: try await module.addContact(jid: jid, name: name, groups: groups)
            case .remove: try await module.removeContact(jid: jid)
            }
        } catch {
            let stanzaError = error as? XMPPStanzaError
            throw RosterCommandError(operation: operation, accountID: accountID, jid: jid.description, status: stanzaError == nil ? .unconfirmed : .rejected, detail: stanzaError?.displayText ?? error.localizedDescription)
        }
        return await owner.completeMutation(operation: operation, jid: jid, expectedContactID: expected?.id, name: name, groups: groups, module: module, acknowledgedAt: acknowledgedAt)
    }

    /// Sends a presence subscription request without touching the roster item. Use for a
    /// contact already in the roster (e.g. subscription `none`/`from`): `addContact` would
    /// send a roster set that overwrites the server-side name and groups.
    public func requestSubscription(jidString: String, accountID: UUID) async throws {
        guard let jid = BareJID.parse(jidString) else { throw RosterServiceError.invalidJID(jidString) }
        guard let client = accountService?.connectedClient(for: accountID),
              let rosterModule = await client.module(ofType: RosterModule.self) else { throw RosterServiceError.notConnected(accountID) }
        try await rosterModule.subscribe(to: jid)
    }

    public func approveSubscription(jidString: String, accountID: UUID) async throws {
        guard let jid = BareJID.parse(jidString) else { throw RosterServiceError.invalidJID(jidString) }
        guard let client = accountService?.connectedClient(for: accountID),
              let rosterModule = await client.module(ofType: RosterModule.self) else { throw RosterServiceError.notConnected(accountID) }
        try await approveSubscription(from: jid, using: rosterModule, accountID: accountID)
    }

    private func approveSubscription(from jid: BareJID, using rosterModule: RosterModule, accountID: UUID) async throws {
        try await rosterModule.approveSubscription(from: jid)
        presenceService?.removeSubscriptionRequest(jid, accountID: accountID)
    }

    /// Whether the account's server can share your status before a contact asks. False while not connected.
    public func supportsPreApproval(accountID: UUID) async -> Bool {
        guard let client = accountService?.connectedClient(for: accountID) else { return false }
        return await client.module(ofType: RosterModule.self)?.supportsPreApproval ?? false
    }

    /// Shares your status with `jidString` as `ShareStatusDecision` decides: approves their pending request, or
    /// pre-approves one they have yet to send. Sends nothing when they already see your status or are already
    /// pre-approved, and throws `preApprovalUnavailable` when the server can't pre-approve.
    public func shareStatus(jidString: String, accountID: UUID) async throws -> ShareStatusResult {
        guard let jid = BareJID.parse(jidString) else { throw RosterServiceError.invalidJID(jidString) }
        guard let client = accountService?.connectedClient(for: accountID),
              let rosterModule = await client.module(ofType: RosterModule.self) else { throw RosterServiceError.notConnected(accountID) }
        let decision = ShareStatusDecision(
            contact: contact(jidString: jid.description, accountID: accountID),
            hasInboundRequest: presenceService?.pendingSubscriptionRequests(accountID: accountID).contains(jid) == true,
            supportsPreApproval: rosterModule.supportsPreApproval
        )
        switch decision {
        case .unknown:
            throw RosterServiceError.notConnected(accountID)
        case .alreadyShared:
            return .alreadyShared
        case .approveRequest:
            try await approveSubscription(from: jid, using: rosterModule, accountID: accountID)
            return .approved
        case .alreadyPreApproved:
            return .alreadyPreApproved
        case .preApprove:
            do {
                try await rosterModule.preApprove(jid: jid)
            } catch RosterModule.RosterError.preApprovalNotSupported {
                // The stream lost pre-approval since the decision read it.
                throw RosterServiceError.preApprovalUnavailable(accountID)
            }
            return .preApprovalSent
        case .unavailable:
            throw RosterServiceError.preApprovalUnavailable(accountID)
        }
    }

    public func denySubscription(jidString: String, accountID: UUID) async throws {
        guard let jid = BareJID.parse(jidString) else { throw RosterServiceError.invalidJID(jidString) }
        guard let client = accountService?.connectedClient(for: accountID),
              let rosterModule = await client.module(ofType: RosterModule.self) else { throw RosterServiceError.notConnected(accountID) }
        try await rosterModule.denySubscription(from: jid)
        presenceService?.removeSubscriptionRequest(jid, accountID: accountID)
    }

    func updateLastSeen(jid: BareJID, date: Date, accountID: UUID) async {
        let generationBeforeAwait = groupsLoadGeneration[accountID, default: 0]
        let contacts = await (try? store.fetchContacts(for: accountID)) ?? []
        guard let contact = contacts.first(where: { $0.jid == jid }), generationUnchanged(generationBeforeAwait, for: accountID) else { return }
        _ = try? await store.updateContactIfExists(contact.id, accountID: accountID, update: .lastSeen(date))
        // A purge during the metadata update would otherwise let the follow-up loadContacts (fresh generation) republish.
        guard generationUnchanged(generationBeforeAwait, for: accountID) else { return }
        try? await loadContacts(for: accountID)
    }

    // MARK: - Blocking (XEP-0191)

    /// The account's blocked addresses, sorted. A contact reads as blocked only through the entry naming their bare JID.
    public func blockList(for accountID: UUID) -> [BlockListEntry] {
        (blockListByAccount[accountID] ?? []).map(BlockListEntry.init).sorted { $0.jidString < $1.jidString }
    }

    /// Asks the server for the account's block list again.
    @discardableResult
    public func loadBlockList(accountID: UUID) async throws -> [BlockListEntry] {
        let (client, blockingModule) = try await blockingModule(for: accountID)
        try await blockingModule.loadBlockList()
        if accountService?.connectedClient(for: accountID) === client {
            blockListByAccount[accountID] = Array(blockingModule.blockedJIDs)
        }
        return blockList(for: accountID)
    }

    /// Blocks an address, which may name one device of a contact.
    public func blockContact(jidString: String, accountID: UUID) async throws {
        guard let jid = JID.parse(jidString) else { throw RosterServiceError.invalidJID(jidString) }
        try await blockingModule(for: accountID).module.blockContact(jid: jid)
    }

    /// Unblocks exactly the entry `jidString` names: a contact's bare JID leaves entries for their devices in place.
    public func unblockContact(jidString: String, accountID: UUID) async throws {
        guard let jid = JID.parse(jidString) else { throw RosterServiceError.invalidJID(jidString) }
        try await blockingModule(for: accountID).module.unblockContact(jid: jid)
    }

    /// The addresses the account's block list names as a whole contact, not as one of their devices.
    private func blockedBareJIDs(accountID: UUID) -> Set<BareJID> {
        Set((blockListByAccount[accountID] ?? []).compactMap { jid in
            if case let .bare(bareJID) = jid { return bareJID }
            return nil
        })
    }

    private func blockingModule(for accountID: UUID) async throws -> (client: XMPPClient, module: BlockingModule) {
        guard let client = accountService?.connectedClient(for: accountID),
              let module = await client.module(ofType: BlockingModule.self) else { throw RosterServiceError.notConnected(accountID) }
        return (client, module)
    }

    // MARK: - Event Handling

    func handleEvent(_ event: XMPPEvent, accountID: UUID) async {
        switch event {
        case .rosterUpdated:
            break
        case let .blockListLoaded(jids):
            await handleBlockListLoaded(jids, accountID: accountID)
        case let .contactBlocked(jid):
            await handleBlockStateChanged(jid, isBlocked: true, accountID: accountID)
        case let .contactUnblocked(jid):
            await handleBlockStateChanged(jid, isBlocked: false, accountID: accountID)
        case .disconnected:
            break
        case .connected, .streamResumed, .authenticationFailed, .plainSignInRefused,
             .messageReceived, .presenceReceived, .iqReceived,
             .presenceUpdated, .presenceSubscriptionRequest,
             .presenceSubscriptionApproved, .presenceSubscriptionRevoked,
             .messageCarbonReceived, .messageCarbonSent,
             .archivedMessagesLoaded,
             .chatStateChanged, .messageAcknowledged, .deliveryReceiptReceived, .chatMarkerReceived,
             .messageCorrected, .messageRetracted, .messageReacted, .messageModerated, .messageError,
             .pepItemsPublished, .pepItemsRetracted,
             .vcardAvatarHashReceived,
             .roomJoined, .roomOccupantJoined, .roomOccupantUpdated, .roomOccupantLeft,
             .roomOccupantNickChanged,
             .roomSubjectChanged, .roomInviteReceived, .roomInviteBounced, .roomMessageReceived, .mucPrivateMessageReceived,
             .roomDestroyed, .mucSelfPingFailed, .roomJoinRefused,
             .jingleFileTransferReceived, .jingleFileTransferCompleted,
             .jingleFileTransferFailed, .jingleFileTransferProgress,
             .jingleChecksumReceived, .callSessionChanged,
             .omemoDeviceListReceived, .omemoEncryptedMessageReceived, .omemoSessionEstablished, .omemoSessionAdvanced, .omemoRecipientsPartial, .omemoSetupChanged,
             .oobIQOfferReceived:
            break
        }
    }

    private func handleBlockListLoaded(_ jids: [JID], accountID: UUID) async {
        blockListByAccount[accountID] = jids
        let generationBeforeAwait = groupsLoadGeneration[accountID, default: 0]
        let contacts = await (try? store.fetchContacts(for: accountID)) ?? []
        let blockedSet = blockedBareJIDs(accountID: accountID)
        for contact in contacts where contact.isBlocked != blockedSet.contains(contact.jid) {
            await storeBlockedMark(of: contact, accountID: accountID, generation: generationBeforeAwait)
        }
        // Re-check before the republish so a purge during the writes leaves the list as the ended session left it.
        guard generationUnchanged(generationBeforeAwait, for: accountID) else { return }
        try? await loadContacts(for: accountID)
    }

    private func handleBlockStateChanged(_ jid: JID, isBlocked: Bool, accountID: UUID) async {
        var blockList = blockListByAccount[accountID] ?? []
        blockList.removeAll { $0 == jid }
        if isBlocked { blockList.append(jid) }
        blockListByAccount[accountID] = blockList
        // An entry naming one device of a contact leaves the contact itself unblocked.
        guard case let .bare(bareJID) = jid else { return }
        let generationBeforeAwait = groupsLoadGeneration[accountID, default: 0]
        let contacts = await (try? store.fetchContacts(for: accountID)) ?? []
        guard let contact = contacts.first(where: { $0.jid == bareJID }) else { return }
        await storeBlockedMark(of: contact, accountID: accountID, generation: generationBeforeAwait)
        // Re-check before the republish so a purge during the metadata update leaves the list as the ended session left it.
        guard generationUnchanged(generationBeforeAwait, for: accountID) else { return }
        try? await loadContacts(for: accountID)
    }

    /// Stores whether the block list names `contact` now, and again when the list changed during the write, so the mark
    /// that stays is never older than the list. It stops once the session that `generation` belongs to has ended.
    private func storeBlockedMark(of contact: Contact, accountID: UUID, generation: UInt64) async {
        var isBlocked: Bool
        repeat {
            guard generationUnchanged(generation, for: accountID) else { return }
            isBlocked = blockedBareJIDs(accountID: accountID).contains(contact.jid)
            _ = try? await store.updateContactIfExists(contact.id, accountID: accountID, update: .blocked(isBlocked))
        } while isBlocked != blockedBareJIDs(accountID: accountID).contains(contact.jid)
    }

    // MARK: - Lifecycle

    func beginSession(accountID: UUID, sessionID: UUID, client: XMPPClient) {
        purgeAccount(accountID)
        synchronization[accountID] = RosterSynchronization(
            accountID: accountID, sessionID: sessionID, store: store, client: client, sleep: synchronizationSleep, now: synchronizationNow,
            blockedBareJIDs: { [weak self] in self?.blockedBareJIDs(accountID: accountID) ?? [] },
            publish: { [weak self] contacts in
                guard let self, synchronization[accountID]?.sessionID == sessionID else { return }
                loadRevisions[accountID, default: 0] &+= 1
                setGroups(ContactGroup.grouping(contacts), for: accountID)
                dropAnsweredSubscriptionRequests(contacts, accountID: accountID)
            }
        )
    }

    /// A contact who already receives your status has had their request answered, possibly on another device.
    private func dropAnsweredSubscriptionRequests(_ contacts: [Contact], accountID: UUID) {
        let pending = Set(presenceService?.pendingSubscriptionRequests(accountID: accountID) ?? [])
        for contact in contacts where pending.contains(contact.jid) {
            switch contact.subscription {
            case .from, .both: presenceService?.removeSubscriptionRequest(contact.jid, accountID: accountID)
            case .none, .to: break
            }
        }
    }

    func endSession(accountID: UUID, sessionID: UUID) {
        guard synchronization[accountID]?.sessionID == sessionID else { return }
        purgeAccount(accountID)
    }

    @discardableResult
    func receiveRosterEvent(_ event: XMPPEvent, accountID: UUID) -> Task<Void, Never>? {
        if case let .rosterUpdated(update) = event {
            return synchronization[accountID]?.receive(update)
        } else if case .streamResumed = event {
            synchronization[accountID]?.resume()
        } else if case .disconnected = event {
            purgeAccount(accountID)
        }
        return nil
    }

    public func synchronizeRoster(accountID: UUID, within duration: Duration = .seconds(15)) async throws -> [Contact] {
        guard let owner = synchronization[accountID] else { throw RosterServiceError.notConnected(accountID) }
        return try await owner.synchronize(within: duration)
    }

    /// The account's contacts as the server last sent them. While the roster is settled they are read from the store at
    /// once. Otherwise, such as before a session's first roster arrives, this waits for `synchronizeRoster`.
    public func settledContacts(accountID: UUID, within duration: Duration = .seconds(15)) async throws -> [Contact] {
        guard let owner = synchronization[accountID] else { throw RosterServiceError.notConnected(accountID) }
        guard owner.isSettled else { return try await owner.synchronize(within: duration) }
        return try await store.fetchContacts(for: accountID)
    }

    func purgeAccount(_ accountID: UUID) {
        let tasks = synchronization.removeValue(forKey: accountID)?.end() ?? []
        if !tasks.isEmpty {
            let id = UUID()
            retiredTasks[id] = Task { [weak self] in
                for task in tasks {
                    await task.value
                }
                self?.retiredTasks[id] = nil
            }
        }
        blockListByAccount.removeValue(forKey: accountID)
        invalidateLoads(for: accountID)
        // A disabled account connected by hand shows its contacts only while its session lasts.
        if !isListed(accountID) {
            clearGroups(for: accountID)
        }
    }

    /// Takes a disabled or deleted account's contacts off the contact list. A session of an enabled account that merely
    /// ended leaves them listed, shown offline.
    func removeFromContactList(_ accountID: UUID) {
        purgeAccount(accountID)
        clearGroups(for: accountID)
    }

    /// Forgets what the contact list last showed for a deleted account.
    func forgetAccount(_ accountID: UUID) {
        groupsBeforeRemoval.removeValue(forKey: accountID)
    }

    func takePendingTasks() -> [Task<Void, Never>] {
        for accountID in synchronization.keys {
            purgeAccount(accountID)
        }
        let tasks = Array(retiredTasks.values)
        retiredTasks.removeAll()
        return tasks
    }

    // MARK: - Group Cache

    /// Replaces one account's groups slot and republishes the merge. The single landing point for a
    /// per-account roster result so cross-account derived reads stay current.
    private func setGroups(_ groups: [ContactGroup], for accountID: UUID) {
        groupsByAccount[accountID] = groups
        groupsBeforeRemoval.removeValue(forKey: accountID)
        rebuildGroups()
    }

    /// Moves one account's groups slot aside for `knownContact` and republishes the merge.
    private func clearGroups(for accountID: UUID) {
        // A second removal of an account already removed keeps what the list showed before the first.
        guard let groups = groupsByAccount.removeValue(forKey: accountID) else { return }
        groupsBeforeRemoval[accountID] = groups
        rebuildGroups()
    }

    /// Bumps the load generation, so every handler of the ended session that is suspended in a store await bails.
    private func invalidateLoads(for accountID: UUID) {
        groupsLoadGeneration[accountID, default: 0] &+= 1
    }

    /// False for an account known to be disabled, so a store load never lists its contacts.
    private func isListed(_ accountID: UUID) -> Bool {
        accountService?.accounts.first { $0.id == accountID }?.isEnabled != false
    }

    /// True when no `purgeAccount` ran for `accountID` since `captured` was read, so the account's session did not
    /// end during an intervening `store` await.
    private func generationUnchanged(_ captured: UInt64, for accountID: UUID) -> Bool {
        groupsLoadGeneration[accountID, default: 0] == captured
    }

    private func rebuildGroups() {
        var contactsByID: [UUID: Contact] = [:]
        for group in groupsByAccount.values.joined() {
            for contact in group.contacts {
                contactsByID[contact.id] = contact
            }
        }
        groups = ContactGroup.grouping(Array(contactsByID.values))
    }
}
