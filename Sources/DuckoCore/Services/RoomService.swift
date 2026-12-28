import DuckoXMPP
import Foundation
import Logging

private let log = Logger(label: "im.ducko.core.rooms")

/// Composite key for the room-join notifier registry.
/// `hash(into:)` is spelled out explicitly so Periphery sees concrete reads of both fields (synthesized `Hashable` was flagged non-deterministically as assign-only).
struct RoomJoinKey: Hashable {
    let accountID: UUID
    let room: BareJID

    func hash(into hasher: inout Hasher) {
        hasher.combine(accountID)
        hasher.combine(room)
    }
}

/// Identity-bearing notifier; cleanup-by-key no-ops when the key now holds a different id.
struct RoomJoinNotifier {
    let id: UUID
    let continuation: AsyncStream<Void>.Continuation
}

/// What a lookup of a room's conversation may change about it.
enum RoomListing {
    /// Creates the conversation unlisted when there is none, and leaves an existing one as it is.
    case createUnlisted
    /// Lists the conversation with the nickname and occupant id the room confirmed, creating it when there is none.
    case list(nickname: String, occupantID: String?)
}

/// A room's membership and the join attempt that set it, so a failed attempt settles only the state it wrote.
private struct MembershipEntry {
    let membership: RoomMembership
    let attempt: UUID
}

@MainActor @Observable
final class RoomService {
    private typealias ChatServiceError = ChatService.ChatServiceError
    private var roomParticipants: [RoomJoinKey: [RoomParticipant]] = [:]
    private(set) var pendingInvites: [PendingRoomInvite] = []
    private var newlyCreatedRoomKeys: Set<RoomJoinKey> = []
    private var roomFlags: [RoomJoinKey: Set<RoomFlag>] = [:]
    private(set) var roomJoinNotifiers: [RoomJoinKey: RoomJoinNotifier] = [:]
    /// Rooms whose leave the client did not take for lack of a connection. A resumed stream is still in them.
    private var pendingLeaves: Set<RoomJoinKey> = []
    /// Rooms replaying their history after a join. XEP-0045 sends it after the user's own presence and before the
    /// subject.
    private var roomsReplayingHistory: Set<RoomJoinKey> = []
    /// From when on the history each room replays after its present join is new: the room's last stored message when the
    /// join went out, or when the room was stored if it had none. A room first stored by the join has no entry.
    private var joinHistoryStarts: [RoomJoinKey: Date] = [:]
    /// Each room's membership on its account. A room without an entry is not joined.
    private var roomMemberships: [RoomJoinKey: MembershipEntry] = [:]
    /// How many times each room's rejoin on connect was withdrawn: by a Leave, by the room putting the user out, by a
    /// refusal the room repeats for every join, or by an owner destroying the room. A join storing the room's rejoin
    /// while that count changes turns it off again, since the withdrawal came after the join. The counts are never
    /// cleared, not even per account: a join compares the count before and after its wait, and a count cleared in
    /// between could read the same again.
    private var rejoinWithdrawals: [RoomJoinKey: Int] = [:]
    /// Whether this process's joins are visits: they neither list the room nor change the nickname and occupant id it
    /// is joined again with, and they are not remembered for later connects.
    var roomJoinsAreVisits = false
    private let store: any PersistenceStore
    private weak var accountService: AccountService?
    private let ensureConversation: (BareJID, RoomListing, UUID) async throws -> Void
    private let didUpdateConversation: (Conversation) -> Void
    private var pendingTasks: [UUID: Task<Void, Never>] = [:]
    private let channelSearchNow: @Sendable () -> Date
    /// The channel search limits recorded in this process, so a store that fails to read them back cannot lift them.
    private var channelSearchLimits: [UUID: [String: ChannelSearchLimit]] = [:]

    init(
        store: any PersistenceStore,
        ensureConversation: @escaping (BareJID, RoomListing, UUID) async throws -> Void,
        didUpdateConversation: @escaping (Conversation) -> Void,
        channelSearchNow: @Sendable @escaping () -> Date = { Date() }
    ) {
        self.store = store
        self.ensureConversation = ensureConversation
        self.didUpdateConversation = didUpdateConversation
        self.channelSearchNow = channelSearchNow
    }

    func setAccountService(_ service: AccountService) {
        accountService = service
    }

    func takePendingTasks() -> [Task<Void, Never>] {
        let tasks = Array(pendingTasks.values)
        pendingTasks.removeAll()
        return tasks
    }

    func clearInvites(accountID: UUID) {
        pendingInvites.removeAll { $0.accountID == accountID }
    }

    func clearPendingLeaves(accountID: UUID) {
        pendingLeaves = pendingLeaves.filter { $0.accountID != accountID }
    }

    func clearRoomMemberships(accountID: UUID) {
        roomMemberships = roomMemberships.filter { $0.key.accountID != accountID }
    }

    func clearNewlyCreatedRooms(accountID: UUID) {
        newlyCreatedRoomKeys = newlyCreatedRoomKeys.filter { $0.accountID != accountID }
    }

    /// Joins `jid`, or with `afresh` joins it again from scratch, as after the room let the user go unnoticed.
    @discardableResult
    func joinRoom(jid: BareJID, nickname: String, password: String? = nil, accountID: UUID, afresh: Bool = false) async throws -> RoomJoinOutcome {
        guard let client = accountService?.connectedClient(for: accountID) else { throw ChatServiceError.notConnected(accountID) }
        guard let mucModule = await client.module(ofType: MUCModule.self) else { return .joining }
        guard let nickname = FullJID.normalizeResourcePart(nickname) else { throw ChatServiceError.invalidJID(nickname) }

        let key = RoomJoinKey(accountID: accountID, room: jid)
        let attempt = UUID()
        // A nickname change in a room the user is in keeps it joined. The self-ping rejoin joins afresh while the
        // module still holds the room's old confirmation.
        if afresh || mucModule.confirmedNickname(in: jid) == nil {
            roomMemberships[key] = MembershipEntry(membership: .joining, attempt: attempt)
            let stored = await storedRoom(jid, accountID: accountID)
            joinHistoryStarts[key] = stored?.lastMessageDate ?? stored?.createdAt
        }
        do {
            // Before the join, so the history the room sends right after it finds the conversation. The nickname is
            // stored once the room confirms it (`handleRoomJoined`): until then it may be refused, rewritten, or
            // another occupant's.
            try await ensureConversation(jid, .createUnlisted, accountID)
            if afresh {
                try await mucModule.rejoinRoom(jid, nickname: nickname, password: password, whileTracked: true)
                return .joining
            }
            return try await mucModule.joinRoom(jid, nickname: nickname, password: password)
        } catch {
            if roomMemberships[key]?.attempt == attempt {
                roomMemberships.removeValue(forKey: key)
            }
            throw error
        }
    }

    func joinRoomAwaitingEcho(
        jid: BareJID,
        nickname: String,
        password: String? = nil,
        accountID: UUID,
        timeout: Duration = .seconds(5)
    ) async throws {
        let (notifierID, stream) = registerRoomJoinNotifier(jid: jid, accountID: accountID)
        // `clearRoomJoinNotifier` is identity-aware and idempotent, so running
        // it here covers every exit path (joinRoom throws, echo arrives, echo
        // times out) without duplicating cleanup at each return site.
        defer { clearRoomJoinNotifier(jid: jid, accountID: accountID, id: notifierID) }

        let key = RoomJoinKey(accountID: accountID, room: jid)
        let withdrawals = rejoinWithdrawals[key]
        // A room the user is in already needs no answer; a nickname change is answered by the user's own rename.
        let outcome = try await joinRoom(jid: jid, nickname: nickname, password: password, accountID: accountID)
        if outcome != .alreadyJoined, await !awaitRoomJoinedEcho(stream: stream, timeout: timeout) {
            // The room's refusal is reported first, though a definitive one also withdrew the rejoin.
            if case let .refused(refusal)? = roomMemberships[key]?.membership {
                throw ChatServiceError.roomJoinRefused(jid, refusal)
            }
            // A Leave or the room's destruction, handled meanwhile, ended the wait. The user left on purpose, and a
            // destroyed room shows as such, so the join ends without an error.
            guard rejoinWithdrawals[key] == withdrawals else { return }
            throw ChatServiceError.timeout
        }
        // A withdrawal handled since the join started stands, so the rejoin it turned off is turned off again. This
        // repair is no withdrawal of its own.
        if !roomJoinsAreVisits {
            await setRejoinsOnConnect(true, room: jid, accountID: accountID)
            if rejoinWithdrawals[key] != withdrawals {
                await setRejoinsOnConnect(false, room: jid, accountID: accountID)
            }
        }
    }

    func joinRoomAwaitingEcho(
        jidString: String,
        nickname: String,
        password: String? = nil,
        accountID: UUID,
        timeout: Duration = .seconds(5)
    ) async throws {
        guard let jid = BareJID.parse(jidString) else {
            throw ChatServiceError.invalidJID(jidString)
        }
        try await joinRoomAwaitingEcho(jid: jid, nickname: nickname, password: password, accountID: accountID, timeout: timeout)
    }

    func registerRoomJoinNotifier(jid: BareJID, accountID: UUID) -> (id: UUID, stream: AsyncStream<Void>) {
        let key = RoomJoinKey(accountID: accountID, room: jid)
        let id = UUID()
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        // Replace any prior registration for the same key. The prior
        // continuation is finished without yield so its consumer's
        // for-await loop exits and reports failure.
        if let prior = roomJoinNotifiers.removeValue(forKey: key) {
            prior.continuation.finish()
        }
        roomJoinNotifiers[key] = RoomJoinNotifier(id: id, continuation: continuation)
        return (id, stream)
    }

    func clearRoomJoinNotifier(jid: BareJID, accountID: UUID, id: UUID) {
        let key = RoomJoinKey(accountID: accountID, room: jid)
        guard roomJoinNotifiers[key]?.id == id else { return }
        roomJoinNotifiers.removeValue(forKey: key)?.continuation.finish()
    }

    func awaitRoomJoinedEcho(stream: AsyncStream<Void>, timeout: Duration) async -> Bool {
        await withTaskGroup(of: Bool.self, returning: Bool.self) { group in
            group.addTask {
                for await _ in stream {
                    return true
                }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            let firstResult = await group.next() ?? false
            group.cancelAll()
            return firstResult
        }
    }

    func leaveRoom(jid: BareJID, accountID: UUID, forget: Bool = true) async throws {
        // Before the connection check, so leaving while offline still keeps the room from being joined again.
        if forget {
            await withdrawRejoin(room: jid, accountID: accountID)
        }
        guard let client = accountService?.connectedClient(for: accountID) else {
            pendingLeaves.insert(RoomJoinKey(accountID: accountID, room: jid))
            throw ChatServiceError.notConnected(accountID)
        }
        guard let mucModule = await client.module(ofType: MUCModule.self) else { throw ChatServiceError.notConnected(accountID) }
        do {
            try await mucModule.leaveRoom(jid)
        } catch {
            // The client can go down ahead of the account's state. The module still tracks a room whose leave was
            // refused, so a resumed stream would still be in it.
            if mucModule.nickname(in: jid) != nil {
                pendingLeaves.insert(RoomJoinKey(accountID: accountID, room: jid))
            }
            throw error
        }
        clearRoomState(for: jid, accountID: accountID)
    }

    /// A room whose leave fails again stays pending.
    private func completePendingLeaves(accountID: UUID) async {
        for key in pendingLeaves where key.accountID == accountID {
            do {
                try await leaveRoom(jid: key.room, accountID: accountID, forget: false)
                pendingLeaves.remove(key)
            } catch {
                log.warning("Failed to complete a pending room leave")
                log.debug("The room that could not be left is \(key.room): \(error)")
            }
        }
    }

    /// Rejoins the rooms the user is in. Rooms in `skipped` are left alone: the ones a resumed stream is still in, and
    /// the ones with an auto-join bookmark, whose nickname and password apply. Each room is read again right before
    /// its join, since the user may have left or removed it while an earlier join waited.
    func rejoinRooms(accountID: UUID, excluding skipped: Set<BareJID>) async {
        let conversations = await (try? store.fetchConversations(for: accountID)) ?? []
        for conversation in conversations where conversation.rejoinsOnConnect && !skipped.contains(conversation.jid) {
            guard let current = await storedRoom(conversation.jid, accountID: accountID), current.rejoinsOnConnect,
                  let nickname = current.roomNickname else { continue }
            do {
                try await joinRoom(jid: conversation.jid, nickname: nickname, accountID: accountID)
            } catch {
                log.warning("Failed to rejoin a room")
                log.debug("The room that could not be rejoined is \(conversation.jid): \(error)")
            }
        }
    }

    func storedDestruction(of room: BareJID, accountID: UUID) async throws -> RoomDestruction? {
        try await fetchStoredRoom(room, accountID: accountID)?.roomDestruction
    }

    private func storedRoom(_ room: BareJID, accountID: UUID) async -> Conversation? {
        try? await fetchStoredRoom(room, accountID: accountID)
    }

    private func fetchStoredRoom(_ room: BareJID, accountID: UUID) async throws -> Conversation? {
        try await store.fetchConversation(jid: room.description, type: .groupchat, accountID: accountID, importSourceJID: nil)
    }

    /// Turns the room's rejoin on connect off and counts the withdrawal, so a join storing the rejoin meanwhile turns
    /// it off again. Counted before the stored room is read, so a room not stored yet counts too.
    private func withdrawRejoin(room: BareJID, accountID: UUID) async {
        rejoinWithdrawals[RoomJoinKey(accountID: accountID, room: room), default: 0] += 1
        await setRejoinsOnConnect(false, room: room, accountID: accountID)
    }

    /// Reads the stored room, not the cached one: the cache is only filled where conversations are listed.
    private func setRejoinsOnConnect(_ rejoins: Bool, room: BareJID, accountID: UUID) async {
        guard let conversation = await storedRoom(room, accountID: accountID) else { return }
        await setRejoinsOnConnect(rejoins, for: conversation)
    }

    private func setRejoinsOnConnect(_ rejoins: Bool, for conversation: Conversation) async {
        guard conversation.rejoinsOnConnect != rejoins,
              let updated = try? await store.updateConversation(conversation.id, { $0.rejoinsOnConnect = rejoins }) else { return }
        didUpdateConversation(updated)
    }

    func joinRoom(jidString: String, nickname: String, password: String? = nil, accountID: UUID) async throws {
        guard let jid = BareJID.parse(jidString) else {
            throw ChatServiceError.invalidJID(jidString)
        }
        try await joinRoom(jid: jid, nickname: nickname, password: password, accountID: accountID)
    }

    func leaveRoom(jidString: String, accountID: UUID, forget: Bool = true) async throws {
        guard let jid = BareJID.parse(jidString) else {
            throw ChatServiceError.invalidJID(jidString)
        }
        try await leaveRoom(jid: jid, accountID: accountID, forget: forget)
    }

    func roomMemberJIDs(roomJIDString: String, accountID: UUID) async throws -> [BareJID] {
        guard let client = accountService?.connectedClient(for: accountID) else { throw ChatServiceError.notConnected(accountID) }
        guard let mucModule = await client.module(ofType: MUCModule.self), let roomJID = BareJID.parse(roomJIDString) else { return [] }

        let affiliations: [RoomAffiliation] = [.owner, .admin, .member]
        do {
            return try await withThrowingTaskGroup(of: [BareJID].self) { group in
                for affiliation in affiliations {
                    let xmppAffiliation = MUCAffiliation(rawValue: affiliation.rawValue) ?? .none
                    group.addTask {
                        try await mucModule.getAffiliationList(xmppAffiliation, in: roomJID).map(\.jid)
                    }
                }
                var result = Set<BareJID>()
                for try await jids in group {
                    result.formUnion(jids)
                }
                return Array(result)
            }
        } catch {
            log.warning("A room's member list could not be read")
            log.debug("The member list of \(roomJID) could not be read: \(error)")
            throw ChatServiceError.roomMemberListUnavailable(roomJID: roomJID)
        }
    }

    func participantGroups(forRoomJIDString jidString: String, accountID: UUID) -> [RoomParticipantGroup] {
        let participants = participants(forRoomJIDString: jidString, accountID: accountID)
        let grouped = Dictionary(grouping: participants, by: \.affiliation)
        return grouped
            .map { RoomParticipantGroup(affiliation: $0.key, participants: $0.value.sorted { $0.nickname.localizedStandardCompare($1.nickname) == .orderedAscending }) }
            .sorted { $0.affiliation.sortPriority < $1.affiliation.sortPriority }
    }

    func participantCount(forRoomJIDString jidString: String, accountID: UUID) -> Int {
        participants(forRoomJIDString: jidString, accountID: accountID).count
    }

    func participants(forRoomJIDString jidString: String, accountID: UUID) -> [RoomParticipant] {
        guard let key = roomKey(jidString, accountID: accountID) else { return [] }
        return roomParticipants[key] ?? []
    }

    func roomFlags(forRoomJIDString jidString: String, accountID: UUID) -> Set<RoomFlag> {
        guard let key = roomKey(jidString, accountID: accountID) else { return [] }
        return roomFlags[key] ?? []
    }

    func isRoomNewlyCreated(jidString: String, accountID: UUID) -> Bool {
        guard let key = roomKey(jidString, accountID: accountID) else { return false }
        return newlyCreatedRoomKeys.contains(key)
    }

    var newlyCreatedRooms: [(roomJID: String, accountID: UUID)] {
        newlyCreatedRoomKeys.map { (roomJID: $0.room.description, accountID: $0.accountID) }
    }

    func membership(forRoomJIDString jidString: String, accountID: UUID) -> RoomMembership {
        guard let key = roomKey(jidString, accountID: accountID) else { return .notJoined }
        return roomMemberships[key]?.membership ?? .notJoined
    }

    func knownRoomDomains(accountID: UUID) -> Set<String> {
        Set(roomParticipants.keys.filter { $0.accountID == accountID }.map(\.room.domainPart))
    }

    /// Canonicalizes input so mixed-case room names and persisted JIDs address the same state.
    private func roomKey(_ jidString: String, accountID: UUID) -> RoomJoinKey? {
        BareJID.parse(jidString).map { RoomJoinKey(accountID: accountID, room: $0) }
    }

    func discoverMUCService(accountID: UUID) async -> String? {
        guard let client = accountService?.connectedClient(for: accountID), let disco = await client.module(ofType: ServiceDiscoveryModule.self) else { return nil }

        let account = accountService?.accounts.first { $0.id == accountID }
        guard let domain = account?.jid.domainPart,
              let domainJID = BareJID.parse(domain), let items = try? await disco.queryItems(for: .bare(domainJID)) else { return nil }

        for item in items {
            guard let info = try? await disco.queryInfo(for: item.jid) else { continue }
            if info.identities.contains(where: { $0.category == "conference" && $0.type == "text" }) {
                return item.jid.description
            }
        }
        return nil
    }

    func discoverRooms(on service: String, accountID: UUID) async throws -> [DiscoveredRoom] {
        guard let client = accountService?.connectedClient(for: accountID) else { throw ChatServiceError.notConnected(accountID) }
        guard let mucModule = await client.module(ofType: MUCModule.self) else { return [] }

        let rooms = try await mucModule.discoverRooms(on: service)
        return rooms.map { DiscoveredRoom(jidString: $0.jid.description, name: $0.name) }
    }

    func searchChannels(
        keyword: String,
        accountID: UUID,
        after: String? = nil
    ) async throws -> ChannelSearchResult {
        guard let client = accountService?.connectedClient(for: accountID) else { throw ChatServiceError.notConnected(accountID) }
        guard let searchModule = await client.module(ofType: ChannelSearchModule.self) else { return ChannelSearchResult(channels: [], hasMore: false, lastCursor: nil) }

        guard let service = try await searchModule.discoverSearchService() else {
            throw ChannelSearchModule.ChannelSearchError.noSearchServiceFound
        }
        let stored = await (try? store.fetchChannelSearchLimits(accountID: accountID)) ?? [:]
        let limits = stored.merging(channelSearchLimits[accountID] ?? [:], uniquingKeysWith: ChannelSearchLimit.later)
        var gate = ChannelSearchGate(limits: limits)
        let startedAt = channelSearchNow()
        if let wait = gate.remainingWait(service: service, at: startedAt) {
            throw ChannelSearchRateLimit(retryAfter: wait)
        }

        let query = ChannelSearchModule.SearchQuery(keyword: keyword, after: after)
        let result: ChannelSearchModule.SearchResult
        do {
            result = try await searchModule.search(query)
        } catch let ChannelSearchModule.ChannelSearchError.rateLimited(retryAfter) {
            let wait = gate.recordRateLimit(retryAfter: retryAfter.map { .seconds($0) }, service: service, at: channelSearchNow())
            if let limit = gate.limits[service] {
                // Another search may have recorded a longer wait since this one read the limits.
                await updateChannelSearchLimits(accountID: accountID) { $0[service] = $0[service].map { .later($0, limit) } ?? limit }
            }
            throw ChannelSearchRateLimit(retryAfter: wait)
        }
        if gate.limits[service] != nil {
            await updateChannelSearchLimits(accountID: accountID) { ChannelSearchGate.liftLimit(of: service, searchedAt: startedAt, in: &$0) }
        }

        let channels = result.items.map {
            SearchedChannel(
                jidString: $0.address.description,
                name: $0.name,
                userCount: $0.userCount,
                isOpen: $0.isOpen,
                description: $0.description
            )
        }

        let hasMore = !result.items.isEmpty && result.lastID != nil
        return ChannelSearchResult(channels: channels, hasMore: hasMore, lastCursor: result.lastID)
    }

    /// Applies `change` to the limits kept in memory and to the stored ones, each as it stands now.
    private func updateChannelSearchLimits(accountID: UUID, _ change: @Sendable (inout [String: ChannelSearchLimit]) -> Void) async {
        change(&channelSearchLimits[accountID, default: [:]])
        try? await store.updateChannelSearchLimits(accountID: accountID, change)
    }

    func setRoomSubject(jidString: String, subject: String, accountID: UUID) async throws {
        guard let jid = BareJID.parse(jidString) else {
            throw ChatServiceError.invalidJID(jidString)
        }
        guard let client = accountService?.connectedClient(for: accountID),
              let mucModule = await client.module(ofType: MUCModule.self) else { throw ChatServiceError.notConnected(accountID) }
        try await mucModule.setSubject(in: jid, subject: subject)
    }

    func inviteUser(jidString: String, toRoomJIDString roomJIDString: String, reason: String?, password: String? = nil, accountID: UUID) async throws {
        guard let jid = BareJID.parse(jidString) else {
            throw ChatServiceError.invalidJID(jidString)
        }
        guard let roomJID = BareJID.parse(roomJIDString) else {
            throw ChatServiceError.invalidJID(roomJIDString)
        }
        guard let client = accountService?.connectedClient(for: accountID),
              let mucModule = await client.module(ofType: MUCModule.self) else { throw ChatServiceError.notConnected(accountID) }
        try await mucModule.inviteUser(jid, to: roomJID, reason: reason, password: password)
    }

    func kickOccupant(nickname: String, fromRoomJIDString roomJIDString: String, reason: String?, accountID: UUID) async throws {
        guard let roomJID = BareJID.parse(roomJIDString) else {
            throw ChatServiceError.invalidJID(roomJIDString)
        }
        guard let client = accountService?.connectedClient(for: accountID),
              let mucModule = await client.module(ofType: MUCModule.self) else { throw ChatServiceError.notConnected(accountID) }
        try await mucModule.kickOccupant(nickname: nickname, from: roomJID, reason: reason)
    }

    func banUser(jidString: String, fromRoomJIDString roomJIDString: String, reason: String?, accountID: UUID) async throws {
        guard let jid = BareJID.parse(jidString) else {
            throw ChatServiceError.invalidJID(jidString)
        }
        guard let roomJID = BareJID.parse(roomJIDString) else {
            throw ChatServiceError.invalidJID(roomJIDString)
        }
        guard let client = accountService?.connectedClient(for: accountID),
              let mucModule = await client.module(ofType: MUCModule.self) else { throw ChatServiceError.notConnected(accountID) }
        try await mucModule.banUser(jid: jid, from: roomJID, reason: reason)
    }

    func grantVoice(nickname: String, inRoomJIDString roomJIDString: String, accountID: UUID) async throws {
        guard let roomJID = BareJID.parse(roomJIDString) else {
            throw ChatServiceError.invalidJID(roomJIDString)
        }
        guard let client = accountService?.connectedClient(for: accountID),
              let mucModule = await client.module(ofType: MUCModule.self) else { throw ChatServiceError.notConnected(accountID) }
        try await mucModule.grantVoice(nickname: nickname, in: roomJID)
    }

    func revokeVoice(nickname: String, inRoomJIDString roomJIDString: String, accountID: UUID) async throws {
        guard let roomJID = BareJID.parse(roomJIDString) else {
            throw ChatServiceError.invalidJID(roomJIDString)
        }
        guard let client = accountService?.connectedClient(for: accountID),
              let mucModule = await client.module(ofType: MUCModule.self) else { throw ChatServiceError.notConnected(accountID) }
        try await mucModule.revokeVoice(nickname: nickname, in: roomJID)
    }

    func changeRoomNickname(jidString: String, newNickname: String, accountID: UUID) async throws {
        guard let roomJID = BareJID.parse(jidString) else {
            throw ChatServiceError.invalidJID(jidString)
        }
        guard let client = accountService?.connectedClient(for: accountID),
              let mucModule = await client.module(ofType: MUCModule.self) else { throw ChatServiceError.notConnected(accountID) }
        do {
            try await mucModule.changeNickname(in: roomJID, to: newNickname, refusalWait: .seconds(5))
        } catch let stanzaError as XMPPStanzaError where stanzaError.condition == .conflict {
            throw ChatServiceError.nicknameInUse(roomJID)
        }
    }

    func getRoomConfig(jidString: String, accountID: UUID) async throws -> DataFormInfo {
        guard let roomJID = BareJID.parse(jidString) else {
            throw ChatServiceError.invalidJID(jidString)
        }
        guard let client = accountService?.connectedClient(for: accountID) else { throw ChatServiceError.notConnected(accountID) }
        guard let mucModule = await client.module(ofType: MUCModule.self) else { return DataFormInfo() }
        return try await DataFormInfo(from: mucModule.getRoomConfig(roomJID))
    }

    func submitRoomConfig(jidString: String, fields: [RoomConfigField], accountID: UUID) async throws {
        guard let roomJID = BareJID.parse(jidString) else {
            throw ChatServiceError.invalidJID(jidString)
        }
        guard let client = accountService?.connectedClient(for: accountID),
              let mucModule = await client.module(ofType: MUCModule.self) else { throw ChatServiceError.notConnected(accountID) }
        let dataFormFields = fields.map { $0.toDataFormField() }
        try await mucModule.submitRoomConfig(roomJID, fields: dataFormFields)
        // The room unlocks on any configuration the server accepts, its defaults included.
        newlyCreatedRoomKeys.remove(RoomJoinKey(accountID: accountID, room: roomJID))
    }

    func getAffiliationList(
        affiliation: RoomAffiliation,
        inRoomJIDString roomJIDString: String,
        accountID: UUID
    ) async throws -> [RoomAffiliationItem] {
        guard let roomJID = BareJID.parse(roomJIDString) else {
            throw ChatServiceError.invalidJID(roomJIDString)
        }
        guard let client = accountService?.connectedClient(for: accountID) else { throw ChatServiceError.notConnected(accountID) }
        guard let mucModule = await client.module(ofType: MUCModule.self) else { return [] }
        let mucAff = MUCAffiliation(rawValue: affiliation.rawValue) ?? .none
        let items = try await mucModule.getAffiliationList(mucAff, in: roomJID)
        return items.map { RoomAffiliationItem(jidString: $0.jid.description, affiliation: RoomAffiliation(rawValue: $0.affiliation.rawValue) ?? .none, nickname: $0.nickname, reason: $0.reason) }
    }

    func setAffiliation(
        jidString: String,
        inRoomJIDString roomJIDString: String,
        to affiliation: RoomAffiliation,
        reason: String? = nil,
        accountID: UUID
    ) async throws {
        guard let jid = BareJID.parse(jidString) else {
            throw ChatServiceError.invalidJID(jidString)
        }
        guard let roomJID = BareJID.parse(roomJIDString) else {
            throw ChatServiceError.invalidJID(roomJIDString)
        }
        guard let client = accountService?.connectedClient(for: accountID),
              let mucModule = await client.module(ofType: MUCModule.self) else { throw ChatServiceError.notConnected(accountID) }
        let mucAff = MUCAffiliation(rawValue: affiliation.rawValue) ?? .none
        try await mucModule.setAffiliation(jid: jid, in: roomJID, to: mucAff, reason: reason)
    }

    /// Destroys the room for everyone and marks it destroyed.
    func destroyRoom(jid: BareJID, reason: String? = nil, accountID: UUID) async throws {
        guard let client = accountService?.connectedClient(for: accountID),
              let mucModule = await client.module(ofType: MUCModule.self) else { throw ChatServiceError.notConnected(accountID) }
        try await mucModule.destroyRoom(jid, reason: reason)
        // An owner who is not in the room gets no event of it, and one who is can lose the connection before it comes.
        await noteRoomDestroyed(room: jid, destruction: RoomDestruction(reason: reason, replacement: nil), accountID: accountID)
    }

    func acceptInvite(_ invite: PendingRoomInvite, nickname: String, accountID: UUID) async throws {
        try await joinRoomAwaitingEcho(
            jidString: invite.roomJIDString, nickname: nickname,
            password: invite.password, accountID: accountID
        )
        pendingInvites.removeAll { $0.id == invite.id }
    }

    func declineInvite(_ invite: PendingRoomInvite, reason: String? = nil, accountID: UUID) async throws {
        // XEP-0249 direct invites have no decline mechanism — only send decline for mediated invites
        if !invite.isDirect,
           let roomJID = BareJID.parse(invite.roomJIDString),
           let fromString = invite.fromJIDString,
           let inviterJID = JID.parse(fromString),
           let client = accountService?.connectedClient(for: accountID),
           let mucModule = await client.module(ofType: MUCModule.self) {
            try await mucModule.declineInvite(room: roomJID, inviter: inviterJID, reason: reason)
        }
        pendingInvites.removeAll { $0.id == invite.id }
    }

    func handleMUCSelfPingFailed(room: BareJID, reason: MUCSelfPingFailure, accountID: UUID) async {
        switch reason {
        case .notJoined:
            log.warning("MUC self-ping: no longer joined, rejoining the room")
            log.debug("The room being rejoined is \(room)")
            let nickname = await storedRoom(room, accountID: accountID)?.roomNickname ?? room.localPart ?? "user"
            // A Leave handled since the ping failed untracked the room, and that leave stands.
            guard accountService?.connectedRoomModule(for: accountID)?.isInRoom(room) == true else { return }
            do {
                try await joinRoom(jid: room, nickname: nickname, accountID: accountID, afresh: true)
            } catch MUCModule.MUCError.roomLeft {
                // The room was left, or joined anew, while the rejoin waited, and that stands.
                return
            } catch {
                log.warning("MUC self-ping rejoin failed")
                log.debug("The room that could not be rejoined is \(room): \(error)")
            }
        case .nickChanged:
            break
        }
    }

    /// Shows a resumed account's rooms again and completes the leaves requested during the drop. It must stay
    /// synchronous, because the services after `ChatService` get `.streamResumed` only once this returns. A suspension
    /// here would let a later `.disconnected` be handled first, and the stale resume would then show contacts and
    /// bookmarks while disconnected.
    func handleStreamResumed(accountID: UUID) {
        restoreRooms(accountID: accountID)
        guard pendingLeaves.contains(where: { $0.accountID == accountID }) else { return }
        let taskID = UUID()
        pendingTasks[taskID] = Task { [weak self] in
            defer { self?.pendingTasks[taskID] = nil }
            await self?.completePendingLeaves(accountID: accountID)
        }
    }

    /// Replaces the account's participants and flags with the room module's. The module carries its rooms across a
    /// resumed stream and applies every replayed change before it announces it. Its state is therefore the complete
    /// one, whether a replayed occupant event is handled before or after this replacement.
    private func restoreRooms(accountID: UUID) {
        guard let mucModule = accountService?.connectedRoomModule(for: accountID) else { return }
        roomParticipants = roomParticipants.filter { $0.key.accountID != accountID }
        roomFlags = roomFlags.filter { $0.key.accountID != accountID }
        for (room, occupancy) in mucModule.roomOccupancies {
            let key = RoomJoinKey(accountID: accountID, room: room)
            setOccupancy(occupancy, for: key)
            // The module tracks a pending join as well as a confirmed one.
            let membership: RoomMembership = mucModule.confirmedNickname(in: room) == nil ? .joining : .joined
            roomMemberships[key] = MembershipEntry(membership: membership, attempt: UUID())
        }
    }

    private func setOccupancy(_ occupancy: RoomOccupancy, for key: RoomJoinKey) {
        roomParticipants[key] = occupancy.occupants.map { mapOccupant($0) }
        roomFlags[key] = occupancy.flags.isEmpty ? nil : occupancy.flags
    }

    func handleRoomJoined(room: BareJID, occupancy: RoomOccupancy, isNewlyCreated: Bool, accountID: UUID) async {
        let key = RoomJoinKey(accountID: accountID, room: room)
        roomMemberships[key] = MembershipEntry(membership: .joined, attempt: UUID())
        roomsReplayingHistory.insert(key)
        setOccupancy(occupancy, for: key)
        if isNewlyCreated {
            newlyCreatedRoomKeys.insert(key)
        }

        let notifierID = roomJoinNotifiers[key]?.id
        try? await ensureConversation(room, .list(nickname: occupancy.nickname, occupantID: occupancy.ownOccupantID), accountID)
        await clearRoomDestruction(room: room, accountID: accountID)
        guard !Task.isCancelled else {
            if let notifierID { clearRoomJoinNotifier(jid: room, accountID: accountID, id: notifierID) }
            return
        }
        guard let notifierID else { return }
        completeRoomJoin(key, notifierID: notifierID)
    }

    /// Clears the stored mark of a destroyed room that the user joined again, unless the join is a visit. A destroy
    /// handled while the stored room was looked up came after the join, so its mark stays.
    private func clearRoomDestruction(room: BareJID, accountID: UUID) async {
        guard !roomJoinsAreVisits,
              let conversation = await storedRoom(room, accountID: accountID), conversation.roomDestruction != nil,
              roomMemberships[RoomJoinKey(accountID: accountID, room: room)]?.membership == .joined,
              let updated = try? await store.updateConversation(conversation.id, { $0.roomDestruction = nil }) else { return }
        didUpdateConversation(updated)
    }

    /// Signals the join waiting on `key` when it is still the one registered as `notifierID`. The notifier leaves the
    /// registry before its stream yields and finishes. The yield signals success to `awaitRoomJoinedEcho`, and
    /// finishing lets the consume task exit. The later `clearRoomJoinNotifier` call then finds the slot gone and does
    /// nothing.
    private func completeRoomJoin(_ key: RoomJoinKey, notifierID: UUID) {
        guard roomJoinNotifiers[key]?.id == notifierID, let notifier = roomJoinNotifiers.removeValue(forKey: key) else { return }
        notifier.continuation.yield()
        notifier.continuation.finish()
    }

    /// Adds an occupant who joined, or replaces the entry of one whose presence changed.
    func upsertRoomOccupant(room: BareJID, occupant: RoomOccupant, accountID: UUID) {
        let key = RoomJoinKey(accountID: accountID, room: room)
        let participant = mapOccupant(occupant)
        var list = roomParticipants[key] ?? []
        list.removeAll { $0.nickname == participant.nickname }
        list.append(participant)
        roomParticipants[key] = list
    }

    func handleRoomOccupantLeft(room: BareJID, occupant: RoomOccupant, reason: OccupantLeaveReason?, isSelf: Bool, accountID: UUID) async {
        let key = RoomJoinKey(accountID: accountID, room: room)
        guard isSelf else {
            roomParticipants[key]?.removeAll { $0.nickname == occupant.nickname }
            return
        }
        // The key stays, so the room's domain is still known as a room service.
        roomParticipants[key] = []

        let removal: RoomRemoval
        switch reason {
        case let .kicked(actor, text):
            removal = RoomRemoval(kind: .kicked, actor: actor, reason: text)
        case let .banned(actor, text):
            removal = RoomRemoval(kind: .banned, actor: actor, reason: text)
        case let .affiliationChanged(actor, text):
            removal = RoomRemoval(kind: .membershipRevoked, actor: actor, reason: text)
        case .serviceShutdown, nil:
            // Only being thrown out ends the user's stay. A service that shuts down comes back.
            roomMemberships.removeValue(forKey: key)
            return
        }
        roomMemberships[key] = MembershipEntry(membership: .removed(removal), attempt: UUID())
        await withdrawRejoin(room: room, accountID: accountID)
    }

    /// Records the room's refusal of a join that asked for `nickname`, and finishes the join waiting on it. A room that
    /// will refuse every later join the same way is no longer joined on connect.
    func handleRoomJoinRefused(room: BareJID, nickname: String?, error: XMPPStanzaError, accountID: UUID) async {
        let key = RoomJoinKey(accountID: accountID, room: room)
        let refusal = RoomJoinRefusal(error, attemptedNickname: nickname)
        roomMemberships[key] = MembershipEntry(membership: .refused(refusal), attempt: UUID())
        roomParticipants[key] = []
        roomJoinNotifiers.removeValue(forKey: key)?.continuation.finish()
        if refusal.isDefinitive {
            await withdrawRejoin(room: room, accountID: accountID)
        }
    }

    /// Clears the room's live state, and marks the stored room destroyed and no longer joined on connect. Both go in one
    /// write, so a marked room is never one that `rejoinRooms` joins. A room that is not stored stays that way. A join
    /// confirmed while the stored room was looked up came after the destruction, so the room is then left unmarked.
    func noteRoomDestroyed(room: BareJID, destruction: RoomDestruction, accountID: UUID) async {
        let key = RoomJoinKey(accountID: accountID, room: room)
        clearRoomState(for: room, accountID: accountID)
        rejoinWithdrawals[key, default: 0] += 1
        guard let conversation = await storedRoom(room, accountID: accountID), roomMemberships[key]?.membership != .joined,
              let updated = try? await store.updateConversation(conversation.id, {
                  $0.roomDestruction = destruction
                  $0.rejoinsOnConnect = false
              }) else { return }
        didUpdateConversation(updated)
    }

    func handleRoomSubjectChanged(room: BareJID, accountID: UUID) {
        roomsReplayingHistory.remove(RoomJoinKey(accountID: accountID, room: room))
    }

    func isReplayingHistory(in room: BareJID, accountID: UUID) -> Bool {
        roomsReplayingHistory.contains(RoomJoinKey(accountID: accountID, room: room))
    }

    func joinHistoryStart(in room: BareJID, accountID: UUID) -> Date? {
        joinHistoryStarts[RoomJoinKey(accountID: accountID, room: room)]
    }

    func handleRoomInviteReceived(_ invite: RoomInvite, accountID: UUID) {
        let pending = PendingRoomInvite(
            accountID: accountID,
            roomJIDString: invite.room.description,
            fromJIDString: invite.from.description,
            inviterNickname: invite.inviterNickname,
            reason: invite.reason,
            password: invite.password,
            isDirect: invite.isDirect
        )
        // Deduplicate by account+room+from so the same invite arriving on two accounts stays two rows.
        guard !pendingInvites.contains(where: { $0.id == pending.id }) else {
            return
        }
        pendingInvites.append(pending)
    }

    func handleRoomOccupantNickChanged(room: BareJID, oldNickname: String, occupant: RoomOccupant, isSelf: Bool, accountID: UUID) {
        let key = RoomJoinKey(accountID: accountID, room: room)
        var list = roomParticipants[key] ?? []
        let participant = mapOccupant(occupant)
        list.removeAll { $0.nickname == oldNickname || $0.nickname == participant.nickname }
        list.append(participant)
        roomParticipants[key] = list

        if isSelf {
            let notifierID = roomJoinNotifiers[key]?.id
            let taskID = UUID()
            pendingTasks[taskID] = Task { [weak self] in
                defer { self?.pendingTasks[taskID] = nil }
                guard let self else { return }
                // The stored room, not the cached one: the cache is only filled where conversations are listed. A visit
                // leaves the nickname the room is joined again with as it is.
                if !roomJoinsAreVisits, let stored = await storedRoom(room, accountID: accountID) {
                    let nickname = occupant.nickname
                    // Conditional update, not upsert: the user could have deleted
                    // this room while we awaited — never resurrect it.
                    if let updated = try? await store.updateConversation(stored.id, { $0.roomNickname = nickname }) {
                        // Mirror the store guard in the cache: `updateCachedConversation`
                        // no-ops when the slot is already gone, so a wholesale republish
                        // can't re-insert a concurrently deleted room into `openConversations`.
                        didUpdateConversation(updated)
                    }
                }
                // A join to the room under another nickname is a nickname change, which the user's own rename answers.
                if let notifierID {
                    completeRoomJoin(key, notifierID: notifierID)
                }
            }
        }
    }

    /// Clears the room's live state and finishes its pending join waiter without success.
    func clearRoomState(for jid: BareJID, accountID: UUID) {
        let key = RoomJoinKey(accountID: accountID, room: jid)
        roomParticipants.removeValue(forKey: key)
        roomFlags.removeValue(forKey: key)
        newlyCreatedRoomKeys.remove(key)
        roomsReplayingHistory.remove(key)
        joinHistoryStarts.removeValue(forKey: key)
        roomMemberships.removeValue(forKey: key)
        roomJoinNotifiers.removeValue(forKey: key)?.continuation.finish()
    }

    /// Keeps the account's removals and refusals, so a blip does not lose why the user is out of a room. Also keeps the
    /// marks of rooms it created and has not configured yet, which a resumed session finds still locked.
    func clearRoomState(forAccount accountID: UUID) {
        roomParticipants = roomParticipants.filter { $0.key.accountID != accountID }
        roomFlags = roomFlags.filter { $0.key.accountID != accountID }
        roomsReplayingHistory = roomsReplayingHistory.filter { $0.accountID != accountID }
        joinHistoryStarts = joinHistoryStarts.filter { $0.key.accountID != accountID }
        roomMemberships = roomMemberships.filter { key, entry in
            guard key.accountID == accountID else { return true }
            switch entry.membership {
            case .removed, .refused: return true
            // A destroyed room is read from its stored mark, never from here.
            case .joining, .joined, .notJoined, .destroyed: return false
            }
        }
        for key in roomJoinNotifiers.keys where key.accountID == accountID {
            roomJoinNotifiers.removeValue(forKey: key)?.continuation.finish()
        }
    }

    private func mapOccupant(_ occupant: RoomOccupant) -> RoomParticipant {
        let affiliation = RoomAffiliation(rawValue: occupant.affiliation.rawValue) ?? .none
        let role = RoomRole(rawValue: occupant.role.rawValue) ?? .none
        return RoomParticipant(
            nickname: occupant.nickname,
            jidString: occupant.jid?.description,
            affiliation: affiliation,
            role: role
        )
    }
}
