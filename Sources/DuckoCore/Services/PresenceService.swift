import CoreGraphics
import DuckoXMPP
import Foundation
import struct os.OSAllocatedUnfairLock

@MainActor @Observable
public final class PresenceService {
    public var myPresence: PresenceStatus = .available
    public var myStatusMessage: String?
    private var pendingRequestsByAccount: [UUID: [BareJID]] = [:]

    /// One of a contact's sessions, as its latest presence described it.
    private struct ContactSession: Equatable {
        var status: PresenceStatus
        var message: String?
        var priority: Int
        var idleSince: Date?
    }

    /// The session each online contact shows.
    private var shownSessionsByAccount: [UUID: [BareJID: ContactSession]] = [:]

    /// Every online session of each contact, keyed by resource. A contact running several clients sends presence for
    /// each, so the contact is offline only once the last of them has gone. Presence from a bare JID is kept under the
    /// empty resource.
    private var contactSessionsByAccount: [UUID: [BareJID: [String: ContactSession]]] = [:]
    /// Accounts whose stream dropped and may yet resume. Their contacts' sessions are kept but not shown: a resumed
    /// stream carries on where it left off, so the server replays what was missed rather than sending every presence
    /// again.
    private var suspendedAccounts: Set<UUID> = []

    /// Called when the last of a contact's sessions goes offline.
    var onContactWentOffline: (@MainActor (BareJID, UUID) async -> Void)?

    /// Sparse per-account pins layered over the global `myPresence`/`myStatusMessage`. An account with
    /// an entry broadcasts its own status; any global change wipes the whole map (Adium's "reset everyone").
    private var presenceOverridesByAccount: [UUID: OwnPresenceOverride] = [:]
    /// Accounts whose latest presence the client refused, as when their stream was down.
    private var accountsWithUnsentPresence: Set<UUID> = []

    private struct OwnPresenceOverride {
        var status: PresenceStatus
        var message: String?
    }

    public func statusMessage(for jid: BareJID) -> String? {
        for sessions in shownSessionsByAccount.values {
            if let message = sessions[jid]?.message { return message }
        }
        return nil
    }

    /// The status the contact shows on this account. The same address can be a contact of two accounts.
    public func presence(for jid: BareJID, accountID: UUID) -> PresenceStatus? {
        shownSessionsByAccount[accountID]?[jid]?.status
    }

    /// Account-scoped status-message lookup. Mirror of `presence(for:accountID:)`.
    public func statusMessage(for jid: BareJID, accountID: UUID) -> String? {
        shownSessionsByAccount[accountID]?[jid]?.message
    }

    /// When the contact last used the device whose status they show. `nil` while they are active or offline, or when they
    /// do not share it.
    public func idleSince(for jid: BareJID, accountID: UUID) -> Date? {
        shownSessionsByAccount[accountID]?[jid]?.idleSince
    }

    /// Read from the kept sessions rather than from what is shown, so it holds while the account's stream is suspended.
    private func hasOnlineSession(_ jid: BareJID, accountID: UUID) -> Bool {
        contactSessionsByAccount[accountID]?[jid] != nil
    }

    /// The subscription requests that arrived on `accountID`, which is the account an approval or denial must go out on.
    public func pendingSubscriptionRequests(accountID: UUID) -> [BareJID] {
        pendingRequestsByAccount[accountID] ?? []
    }

    public enum PresenceStatus: String, Sendable, CaseIterable {
        case available, away, xa, dnd, offline

        /// User-selectable presences in canonical `allCases` order, excluding
        /// `offline` (a disconnected state rather than a status picked alongside
        /// a custom message). Menus that can also go offline iterate the full
        /// `allCases` instead.
        public static let selectableCases: [PresenceStatus] = allCases.filter { $0 != .offline }

        public var displayName: String {
            switch self {
            case .available: "Available"
            case .away: "Away"
            case .xa: "Extended Away"
            case .dnd: "Do Not Disturb"
            case .offline: "Offline"
            }
        }
    }

    private weak var accountService: AccountService?
    private static let autoAwayTimeout: TimeInterval = 300
    private var idleMonitorTask: Task<Void, Never>?
    /// When the user last used the Mac, while automatic Away is on.
    private var myIdleSince: Date?
    private var autoAwayActive: Bool {
        myIdleSince != nil
    }

    /// Whether the user has left the Mac, whatever their status: from the idle timeout until they use the unlocked Mac
    /// again or pick a global status. Always false while `sharesIdle` is off.
    public private(set) var isUserIdle = false

    /// Bumped by every global pick. A pick's per-account connects and teardowns start only while it is the latest, so
    /// an older pick still working through its accounts can't undo a newer one.
    private var globalPickGeneration = 0
    private let idleTimeSource: any IdleTimeSource

    public init(idleTimeSource: any IdleTimeSource = SystemIdleTimeSource()) {
        self.idleTimeSource = idleTimeSource
    }

    // MARK: - Wiring

    func setAccountService(_ service: AccountService) {
        accountService = service
    }

    public enum PresenceServiceError: Error, LocalizedError {
        case notConnected(UUID)
        case invalidJID(String)

        public var errorDescription: String? {
            switch self {
            case .notConnected: notConnectedDescription
            case let .invalidJID(string): "Invalid JID: \(string)"
            }
        }
    }

    // MARK: - Public API

    /// Broadcasts on an already-connected account. Use `applyPresence` when reconnect may be needed.
    public func setPresence(_ status: PresenceStatus, message: String?, accountID: UUID) async {
        endIdleForPick()
        myPresence = status
        myStatusMessage = message
        await sendPresence(accountID: accountID)
    }

    /// Sends directed presence to a specific JID, using the account's effective show/status so a directed
    /// presence from an overridden account matches its broadcast status.
    public func sendDirectedPresence(to jidString: String, accountID: UUID) async throws {
        guard let jid = JID.parse(jidString) else { throw PresenceServiceError.invalidJID(jidString) }
        guard let client = accountService?.connectedClient(for: accountID),
              let presenceModule = await client.module(ofType: PresenceModule.self) else { throw PresenceServiceError.notConnected(accountID) }

        try await presenceModule.sendDirectedPresence(to: jid, show: effectiveShow(for: accountID), status: effectivePresence(for: accountID).message)
    }

    /// Updates `myPresence` / `myStatusMessage` synchronously (views see the change before any await). Reads
    /// `AccountService.connectionStates` rather than `myPresence` to decide reconnect — a `Picker` binding may have
    /// already mutated `myPresence`.
    public func applyPresence(
        _ status: PresenceStatus,
        message: String?,
        accountID: UUID,
        connect: @escaping @MainActor (UUID) async throws -> Void,
        disconnect: @escaping @MainActor (UUID) async -> Void
    ) async {
        if status == .offline {
            goOffline(accountID: accountID)
            await disconnect(accountID)
        } else {
            endIdleForPick()
            let isDisconnected = isAccountDisconnected(accountID: accountID)
            myPresence = status
            myStatusMessage = message
            if isDisconnected {
                try? await connect(accountID)
            }
            await sendPresence(accountID: accountID)
        }
    }

    /// Sets the global status and broadcasts it to every online account, clearing any per-account overrides
    /// first. Going online connects every disconnected enabled account, including one taken offline on its own, since
    /// `connectOnLaunch` governs only startup. Going offline tears down every account that isn't already disconnected,
    /// including `.connecting` and reconnecting (`.error`) ones.
    public func applyGlobalPresence(
        _ status: PresenceStatus,
        message: String?,
        connect: @escaping @MainActor (UUID) async throws -> Void,
        disconnect: @escaping @MainActor (UUID) async -> Void
    ) async {
        endIdleForPick()
        presenceOverridesByAccount.removeAll()
        myPresence = status
        myStatusMessage = status == .offline ? nil : message
        globalPickGeneration += 1
        let generation = globalPickGeneration

        if status == .offline {
            // Concurrent, so one stalled server can't keep the accounts after it online.
            let live = (accountService?.accounts ?? []).filter { Self.needsTeardown(state: accountService?.connectionStates[$0.id]) }
            await withTaskGroup(of: Void.self) { group in
                for account in live {
                    group.addTask {
                        await self.performIfLatest(generation) { await disconnect(account.id) }
                    }
                }
            }
        } else {
            // The broadcast runs alongside the connects, so a stalled server can't hold back the accounts already
            // online; a newly connected account picks up the held presence in `reapplyHeldPresenceAfterReconnect`.
            // Skip accounts already connecting, so an in-flight connect isn't torn down and restarted.
            let disconnected = (accountService?.enabledAccounts ?? []).filter { isAccountDisconnected(accountID: $0.id) }
            await withTaskGroup(of: Void.self) { group in
                for account in disconnected {
                    group.addTask {
                        await self.performIfLatest(generation) { try? await connect(account.id) }
                    }
                }
                await broadcastPresenceToAllAccounts()
            }
        }
    }

    /// Runs a global pick's per-account `action` only if `generation` is still the latest pick. The check and the
    /// action's synchronous start (which publishes `.connecting` or `.disconnected`) share one main-actor turn, so a
    /// newer pick either skips this action or sees its effect.
    private func performIfLatest(_ generation: Int, _ action: @MainActor () async -> Void) async {
        guard generation == globalPickGeneration else { return }
        await action()
    }

    /// Pins `accountID` to its own status, layered over the global value. Offline is not modeled as an override:
    /// it disconnects the account (the submenu derives Offline from connection state), and any prior override is
    /// dropped so a later reconnect doesn't resurface it.
    public func applyAccountPresence(
        _ status: PresenceStatus,
        message: String?,
        accountID: UUID,
        connect: @escaping @MainActor (UUID) async throws -> Void,
        disconnect: @escaping @MainActor (UUID) async -> Void
    ) async {
        if status == .offline {
            presenceOverridesByAccount.removeValue(forKey: accountID)
            await disconnect(accountID)
        } else {
            presenceOverridesByAccount[accountID] = OwnPresenceOverride(status: status, message: message)
            if isAccountDisconnected(accountID: accountID) {
                try? await connect(accountID)
            }
            await sendPresence(accountID: accountID)
        }
    }

    /// Drops the pending subscription request from `jid` after the user has
    /// acted on it (approved, denied, or dismissed).
    public func removeSubscriptionRequest(_ jid: BareJID, accountID: UUID) {
        pendingRequestsByAccount[accountID]?.removeAll { $0 == jid }
    }

    /// Marks local presence offline only. Caller must invoke `AccountService.disconnect` so the server sees the unavailable stanza.
    public func goOffline(accountID _: UUID) {
        endIdleForPick()
        myPresence = .offline
        myStatusMessage = nil
    }

    /// Ends the idle state for a global status the user picks. The pick supersedes auto-away, so a later idle-return
    /// must not flip back to Available and broadcast that to the still-connected accounts.
    private func endIdleForPick() {
        myIdleSince = nil
        isUserIdle = false
        // A pick through an assistive app is no input to the idle clock, so the next check may undo it. Starting the
        // monitor anew puts that check off from one second to 30.
        if sharesIdle { startIdleMonitoring() }
    }

    // MARK: - Event Handling

    func handleEvent(_ event: XMPPEvent, accountID: UUID) async {
        switch event {
        case .connected:
            // A fresh stream is sent every contact's presence and every unanswered subscription request anew, so
            // neither is kept from the last one.
            dropKeptContactState(for: accountID)
            accountsWithUnsentPresence.remove(accountID)
            await reapplyHeldPresenceAfterReconnect(accountID: accountID)
        case .streamResumed:
            resumeContactSessions(for: accountID)
        case let .presenceUpdated(from, presence):
            // `RoomService` keeps the occupants.
            guard !presence.isFromRoomOccupant else { return }
            if handlePresenceUpdated(from: from, presence: presence, accountID: accountID) {
                await onContactWentOffline?(from.bareJID, accountID)
            }
        case let .presenceSubscriptionRequest(from):
            handleSubscriptionRequest(from: from, accountID: accountID)
        case let .disconnected(reason):
            // An intentional teardown drops the kept sessions, the subscription requests and the per-account override.
            // A stream blip keeps all three: a resumed stream shows its contacts again and is not sent its
            // subscription requests a second time, and a pinned status isn't silently lost.
            if case .requested = reason {
                purgeAccount(accountID)
            } else {
                suspendedAccounts.insert(accountID)
                clearShownContactState(for: accountID)
            }
        case .presenceSubscriptionApproved, .presenceSubscriptionRevoked:
            break
        case .authenticationFailed, .plainSignInRefused,
             .messageReceived, .presenceReceived, .iqReceived,
             .rosterUpdated,
             .messageCarbonReceived, .messageCarbonSent,
             .archivedMessagesLoaded,
             .chatStateChanged, .messageAcknowledged, .deliveryReceiptReceived, .chatMarkerReceived,
             .messageCorrected, .messageRetracted, .messageReacted, .messageModerated, .messageError,
             .pepItemsPublished, .pepItemsRetracted,
             .vcardAvatarHashReceived,
             .roomJoined, .roomOccupantJoined, .roomOccupantUpdated, .roomOccupantLeft,
             .roomOccupantNickChanged, .roomSubjectChanged,
             .roomInviteReceived, .roomInviteBounced, .roomMessageReceived, .mucPrivateMessageReceived, .roomDestroyed,
             .mucSelfPingFailed, .roomJoinRefused,
             .jingleFileTransferReceived, .jingleFileTransferCompleted,
             .jingleFileTransferFailed, .jingleFileTransferProgress,
             .jingleChecksumReceived, .callSessionChanged,
             .blockListLoaded, .contactBlocked, .contactUnblocked,
             .omemoDeviceListReceived, .omemoEncryptedMessageReceived, .omemoSessionEstablished, .omemoSessionAdvanced, .omemoRecipientsPartial, .omemoSetupChanged,
             .oobIQOfferReceived:
            break
        }
    }

    /// Re-broadcasts a non-default held presence after an automatic reconnect. `PresenceModule.handleConnect()`
    /// sends a blank available presence on every fresh connect, which would otherwise silently revert a chosen
    /// away/dnd/available-with-message back to plain available for peers mid-session. Skips plain
    /// default-available (already covered by `handleConnect`) and `.offline` (short-circuits in `sendPresence`).
    /// `.streamResumed` does not reapply the held presence — a resumed session skips `handleConnect()`, so presence
    /// is never reset.
    private func reapplyHeldPresenceAfterReconnect(accountID: UUID) async {
        guard shouldReapplyHeldPresence(accountID: accountID), let client = accountService?.connectedClient(for: accountID) else { return }
        // `.connected` is yielded before `PresenceModule.handleConnect()` sends its blank-available stanza, so
        // gate on the initial presence before re-broadcasting or it would just be overwritten.
        await client.awaitInitialPresenceSent()
        // Across the await the original client can disconnect and a replacement enter `.connected`; re-verify the
        // same instance and re-check the guard so a stale reapply can't clobber the new client's presence.
        guard accountService?.connectedClient(for: accountID) === client, shouldReapplyHeldPresence(accountID: accountID) else { return }
        await sendPresence(accountID: accountID)
    }

    /// Reads the account's *effective* presence so an account whose global is plain available but which carries a
    /// non-offline override still re-broadcasts (and replaces the blank-available stanza) after reconnect.
    private func shouldReapplyHeldPresence(accountID: UUID) -> Bool {
        let effective = effectivePresence(for: accountID)
        return effective.status != .offline && (effective.status != .available || effective.message != nil)
    }

    // MARK: - Idle Monitoring

    /// Whether contacts see when the user is idle: automatic Away, and since when. Only the app turns it on.
    public var sharesIdle: Bool {
        idleMonitorTask != nil
    }

    /// Turning it off while automatic Away is on makes the user Available again.
    public func setSharesIdle(_ shares: Bool) async {
        guard shares != sharesIdle else { return }
        if shares {
            startIdleMonitoring()
        } else {
            idleMonitorTask?.cancel()
            idleMonitorTask = nil
            returnFromIdle()
        }
        for account in accountService?.accounts ?? [] {
            accountService?.presenceModule(for: account.id)?.setAnnouncesIdleTime(shares)
        }
        await broadcastPresenceToAllAccounts()
    }

    /// Starts the single global monitor, in place of one that is running.
    private func startIdleMonitoring() {
        idleMonitorTask?.cancel()
        idleMonitorTask = Task { [weak self] in
            while let interval = self?.idleCheckInterval {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                await applyIdleTransition(
                    idleTime: idleTimeSource.secondsSinceLastUserInput(), timeout: Self.autoAwayTimeout, isScreenLocked: idleTimeSource.isScreenLocked
                )
            }
        }
    }

    /// Short while the user is idle, so that their return shows at once.
    private var idleCheckInterval: Duration {
        isUserIdle ? .seconds(1) : .seconds(30)
    }

    private func returnFromIdle() {
        isUserIdle = false
        guard autoAwayActive else { return }
        myIdleSince = nil
        myPresence = .available
    }

    /// Applies one idle poll. Past `timeout`, the user counts as idle in every status, but auto-away starts only from
    /// `.available`, since any other status is the user's own word on their availability. Input ends both, unless the
    /// screen is locked. Only the start and end of auto-away are broadcast, to every account.
    func applyIdleTransition(idleTime: TimeInterval, timeout: TimeInterval, isScreenLocked: Bool = false) async {
        if idleTime >= timeout {
            isUserIdle = true
            guard myPresence == .available else { return }
            myIdleSince = Date(timeIntervalSinceNow: -idleTime)
            myPresence = .away
            await broadcastPresenceToAllAccounts()
        } else if isUserIdle, !isScreenLocked {
            let wasAutoAway = autoAwayActive
            returnFromIdle()
            guard wasAutoAway else { return }
            await broadcastPresenceToAllAccounts()
        }
    }

    /// Sends every account its effective presence through `sendPresence`, which skips an `.offline` account and
    /// records a refused send as unsent, so a resumed stream still sends it.
    func broadcastPresenceToAllAccounts() async {
        guard let accountService else { return }
        for account in accountService.accounts {
            await sendPresence(accountID: account.id)
        }
    }

    private func isAccountDisconnected(accountID: UUID) -> Bool {
        Self.isDisconnected(state: accountService?.connectionStates[accountID])
    }

    /// Classifies a connection state for reconnect. `nil` (no service wired) and `.error` both count as disconnected
    /// so test harnesses without `AccountService` and error-state retries exercise the connect path.
    nonisolated static func isDisconnected(state: AccountService.ConnectionState?) -> Bool {
        guard let state else { return true }
        return switch state {
        case .disconnected, .error: true
        case .connecting, .connected: false
        }
    }

    /// Classifies a connection state for going offline: a live, in-flight, or reconnecting (`.error`) connection has
    /// something to tear down.
    nonisolated static func needsTeardown(state: AccountService.ConnectionState?) -> Bool {
        guard let state else { return false }
        return switch state {
        case .connected, .connecting, .error: true
        case .disconnected: false
        }
    }

    /// Applies one presence stanza to the contact's sessions. Returns whether it took the contact's last session offline.
    private func handlePresenceUpdated(from: JID, presence: XMPPPresence, accountID: UUID) -> Bool {
        let bareJID = from.bareJID
        let wasOnline = hasOnlineSession(bareJID, accountID: accountID)
        let status = mapPresence(presence)
        let resource: String? = switch from {
        case let .full(fullJID): fullJID.resourcePart
        case .bare: nil
        }
        if status != .offline {
            // Whitespace-only text counts as no status.
            let trimmedStatus = presence.status?.trimmingCharacters(in: .whitespacesAndNewlines)
            contactSessionsByAccount[accountID, default: [:]][bareJID, default: [:]][resource ?? ""] = ContactSession(
                status: status,
                message: trimmedStatus?.isEmpty == false ? trimmedStatus : nil,
                priority: presence.priority,
                idleSince: presence.idleSince.flatMap(Date.init(xmppTimestamp:)).map { min($0, Date()) }
            )
        } else if let resource {
            contactSessionsByAccount[accountID]?[bareJID]?.removeValue(forKey: resource)
            if contactSessionsByAccount[accountID]?[bareJID]?.isEmpty == true {
                contactSessionsByAccount[accountID]?.removeValue(forKey: bareJID)
            }
        } else {
            // Unavailable from the bare JID speaks for every session the contact had.
            contactSessionsByAccount[accountID]?.removeValue(forKey: bareJID)
        }

        // Synchronous handler (no store await to bracket), so the caches are recomputed inline — no
        // load-generation guard is needed here, unlike the suspending roster-load handlers.
        if !suspendedAccounts.contains(accountID) {
            publishPresence(of: bareJID, accountID: accountID)
        }
        return wasOnline && !hasOnlineSession(bareJID, accountID: accountID)
    }

    /// The resources of a contact's online sessions, in the order the contact shows them.
    func onlineResources(of jid: BareJID, accountID: UUID) -> [String] {
        (contactSessionsByAccount[accountID]?[jid] ?? [:]).sorted(by: Self.isShownBefore).map(\.key).filter { !$0.isEmpty }
    }

    public func onlineResources(ofJIDString jidString: String, accountID: UUID) -> [String] {
        guard let jid = BareJID.parse(jidString) else { return [] }
        return onlineResources(of: jid, accountID: accountID)
    }

    /// Sets what one contact shows from its sessions. It writes only a change, so a stanza from a session that is not the
    /// one shown redraws nothing.
    private func publishPresence(of jid: BareJID, accountID: UUID) {
        let shown = contactSessionsByAccount[accountID]?[jid]?.min(by: Self.isShownBefore)?.value
        guard shownSessionsByAccount[accountID]?[jid] != shown else { return }
        shownSessionsByAccount[accountID, default: [:]][jid] = shown
    }

    /// The session a contact shows is its highest-priority one, ties going to the most available. The resource name
    /// settles what is still equal, so the choice does not depend on dictionary order.
    private static func isShownBefore(
        _ lhs: (key: String, value: ContactSession), _ rhs: (key: String, value: ContactSession)
    ) -> Bool {
        (-lhs.value.priority, availabilityRank(of: lhs.value.status), lhs.key)
            < (-rhs.value.priority, availabilityRank(of: rhs.value.status), rhs.key)
    }

    private static func availabilityRank(of status: PresenceStatus) -> Int {
        switch status {
        case .available: 0
        case .away: 1
        case .xa: 2
        case .dnd: 3
        case .offline: 4
        }
    }

    /// Shows a resumed account's contacts again, as their kept sessions and any presence replayed since describe them.
    private func resumeContactSessions(for accountID: UUID) {
        guard suspendedAccounts.remove(accountID) != nil else { return }
        for jid in (contactSessionsByAccount[accountID] ?? [:]).keys {
            publishPresence(of: jid, accountID: accountID)
        }
    }

    /// Drops what is kept of an account's contacts while its stream may still resume: their sessions and the
    /// subscription requests they sent.
    private func dropKeptContactState(for accountID: UUID) {
        contactSessionsByAccount.removeValue(forKey: accountID)
        pendingRequestsByAccount.removeValue(forKey: accountID)
        suspendedAccounts.remove(accountID)
    }

    // MARK: - Lifecycle

    /// Drops one account's presence state, including any per-account override. Runs on a requested disconnect and
    /// on a lifecycle teardown that bypasses the `.disconnected` event handler (user-initiated
    /// `AccountService.disconnect`, account delete). A stream blip never gets here, so a pinned override survives
    /// it.
    func purgeAccount(_ accountID: UUID) {
        dropKeptContactState(for: accountID)
        clearShownContactState(for: accountID)
        presenceOverridesByAccount.removeValue(forKey: accountID)
        accountsWithUnsentPresence.remove(accountID)
    }

    // MARK: - Presence Cache

    /// Drops what one account shows of its contacts.
    private func clearShownContactState(for accountID: UUID) {
        shownSessionsByAccount.removeValue(forKey: accountID)
    }

    private func handleSubscriptionRequest(from: BareJID, accountID: UUID) {
        let requests = pendingRequestsByAccount[accountID] ?? []
        if !requests.contains(from) {
            pendingRequestsByAccount[accountID, default: []].append(from)
        }
    }

    private func mapPresence(_ presence: XMPPPresence) -> PresenceStatus {
        if presence.presenceType == .unavailable {
            return .offline
        }
        guard let show = presence.show else {
            return .available
        }
        return switch show {
        case .chat: .available
        case .away: .away
        case .xa: .xa
        case .dnd: .dnd
        }
    }

    public var currentShow: XMPPPresence.Show? {
        Self.show(for: myPresence)
    }

    /// The presence pinned for `accountID`, falling back to the global values when no override is set.
    /// Every outbound presence path reads this so an overridden account never reverts to global.
    /// `displayedPresence(for:)` builds on it for what the UI shows.
    public func effectivePresence(for accountID: UUID) -> (status: PresenceStatus, message: String?) {
        if let override = presenceOverridesByAccount[accountID] {
            return (override.status, override.message)
        }
        return (myPresence, myStatusMessage)
    }

    /// The status to show for `accountID`: its effective status while that account is connected, and `.offline`
    /// otherwise, so a header can't claim a presence the server never saw. Display-only — what an account broadcasts
    /// still comes from `effectivePresence(for:)`.
    public func displayedPresence(for accountID: UUID?) -> (status: PresenceStatus, message: String?) {
        guard let accountID, case .connected? = accountService?.connectionStates[accountID] else {
            return (.offline, nil)
        }
        return effectivePresence(for: accountID)
    }

    /// Whether automatic Away decides what `accountID` broadcasts. An account with its own status keeps it while idle.
    public func isAutoAwayApplied(to accountID: UUID) -> Bool {
        autoAwayActive && presenceOverridesByAccount[accountID] == nil
    }

    /// Every enabled account's displayed presence, in `accounts` order.
    public func displayedPresences() -> [(status: PresenceStatus, message: String?)] {
        (accountService?.enabledAccounts ?? []).map { displayedPresence(for: $0.id) }
    }

    /// The effective `Show` for an account, mirroring `currentShow` over `effectivePresence(for:)`.
    func effectiveShow(for accountID: UUID) -> XMPPPresence.Show? {
        Self.show(for: effectivePresence(for: accountID).status)
    }

    private static func show(for status: PresenceStatus) -> XMPPPresence.Show? {
        switch status {
        case .available, .offline: nil
        case .away: .away
        case .xa: .xa
        case .dnd: .dnd
        }
    }

    /// Re-broadcasts an account's effective presence. `AvatarService` routes its re-broadcasts through this so
    /// an avatar/vCard/MUC update never clobbers an overridden account back to the global status.
    func resendEffectivePresence(accountID: UUID) async {
        await sendPresence(accountID: accountID)
    }

    /// Whether the client refused the account's latest presence, as when its stream was down. A resumed stream keeps
    /// the presence the server already holds (XEP-0198 §5), so only such a presence goes out again. A fresh stream or
    /// the next presence the client takes clears it.
    func hasUnsentPresence(accountID: UUID) -> Bool {
        accountsWithUnsentPresence.contains(accountID)
    }

    /// Sends the account's effective presence, and notes it as unsent when no connected client took it. A presence the
    /// client took counts as sent even when its write then fails: stream management sends it again when the stream is
    /// resumed, and a fresh stream starts with a new initial presence.
    private func sendPresence(accountID: UUID) async {
        let effective = effectivePresence(for: accountID)
        guard effective.status != .offline else { return }
        // This send replaces any change still unsent, and only its refusal records one again, so an older send that
        // finishes late never clears a change made while it was in flight.
        accountsWithUnsentPresence.remove(accountID)
        let accepted = OSAllocatedUnfairLock(initialState: false)
        if let client = accountService?.connectedClient(for: accountID), let presenceModule = await client.module(ofType: PresenceModule.self) {
            let sharedIdleSince = isAutoAwayApplied(to: accountID) ? myIdleSince?.formatted(.iso8601) : nil
            try? await presenceModule.broadcastPresence(show: effectiveShow(for: accountID), status: effective.message, idleSince: sharedIdleSince) {
                accepted.withLock { $0 = true }
            }
        }
        if !accepted.withLock({ $0 }) {
            accountsWithUnsentPresence.insert(accountID)
        }
    }
}

// MARK: - Idle Time Source

public protocol IdleTimeSource: Sendable {
    func secondsSinceLastUserInput() -> TimeInterval
    var isScreenLocked: Bool { get }
}

public struct SystemIdleTimeSource: IdleTimeSource {
    public init() {}

    public func secondsSinceLastUserInput() -> TimeInterval {
        // Check both mouse and keyboard activity; return the shorter idle time.
        let mouse = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved)
        let keyboard = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        return min(mouse, keyboard)
    }

    public var isScreenLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        // This key is undocumented and present only while the screen is locked, as observed on macOS 27.
        return session?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
}
