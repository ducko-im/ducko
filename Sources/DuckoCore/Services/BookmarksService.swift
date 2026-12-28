import DuckoXMPP
import Foundation
import Logging

enum BookmarksError: Error, LocalizedError {
    case invalidJID(String)
    case notConnected(UUID)
    case privateStorageUnsupported
    case featuresUnknown

    var errorDescription: String? {
        switch self {
        case let .invalidJID(jid):
            return "Invalid JID: \(jid)"
        case .notConnected:
            return notConnectedDescription
        case .privateStorageUnsupported:
            return "The server cannot keep bookmarks private, so the bookmark was not saved"
        case .featuresUnknown:
            return featuresUnknownDescription
        }
    }
}

@MainActor @Observable
public final class BookmarksService {
    private var bookmarksByAccount: [UUID: [RoomBookmark]] = [:]
    /// Accounts whose kept bookmarks are the whole list, as fetched. Without a fetch, an account keeps only the
    /// bookmarks that notifications named.
    private var fetchedBookmarkLists: Set<UUID> = []
    /// Accounts whose stream dropped and may yet resume. Their bookmarks are kept but not shown: a resumed stream
    /// carries on where it left off, so the server replays the pushes that were missed rather than the whole list.
    private var suspendedAccounts: Set<UUID> = []
    /// Accounts whose sign-in pass (bookmark fetch, auto-joins, rejoins) ran to its end on the session they are in.
    private(set) var completedSignInPass: Set<UUID> = []
    /// Per-account rooms whose bookmark this device removed, by canonical room address, until the server refuses the
    /// removal or a read-back decides a retraction's notification for the room. A removal here keeps the room joined, so
    /// its notification is not taken for a removal made on another device, which leaves the room.
    private var removedBookmarksByAccount: [UUID: Set<String>] = [:]
    /// Accounts whose bookmark list is settled: the session's fetch succeeded or failed, and the auto-join rooms it
    /// named are being joined. A drop unsettles it. A resume that reruns an interrupted sign-in pass settles it again
    /// once the fetch is done. Otherwise it settles once the auto-joins the drop lost and the undecided read-backs have
    /// run. Room actions wait for it, so neither the fetch nor those joins undo them.
    private(set) var settledBookmarkAccounts: Set<UUID> = []
    /// Per-account room actions waiting for the bookmark list to settle, resumed with whether it did.
    private var settlementWaiters: [UUID: [UUID: CheckedContinuation<Bool, Never>]] = [:]
    /// Per-account rooms this device queued a bookmark write for in the session, published or not. Each has a queue
    /// that runs its writes and read-backs one at a time, so an older write cannot reach the server after a newer one.
    /// An entry stays until the account is purged. While it stays, a notification for the room, of a publish or a
    /// retraction, takes no action of its own, and the server's copy is read back on the queue instead.
    private var bookmarkQueues: [UUID: [String: BookmarkQueue]] = [:]
    /// Per-account rooms whose server copy may differ from the kept bookmark: a write to it or a read-back of it failed,
    /// or a read-back or a bookmark edit was overtaken by a later operation and not kept as the server answered. Their
    /// bookmark is read from the server rather than the kept list, and the next write publishes even when that copy
    /// already reads the value.
    private var unconfirmedBookmarkRooms: [UUID: Set<String>] = [:]
    /// Per-account rooms with a bookmark queue whose notification no operation has decided, each with whether a
    /// retraction's notification is among them. A notification stays undecided when its read-back could not finish,
    /// for lack of a connection or a failed fetch, or when a later operation overtook it. The room's next read-back
    /// takes the entry on once it runs, and a write that confirms the server's copy drops it. Once the stream resumes,
    /// each room still here has a read-back queued.
    private var pendingReadBacks: [UUID: [String: Bool]] = [:]
    /// Per-account auto-join rooms whose join was lost to the connection going down, to be joined once it resumes.
    private var pendingAutojoins: [UUID: Set<String>] = [:]

    public var bookmarks: [RoomBookmark] {
        bookmarksByAccount.filter { !suspendedAccounts.contains($0.key) }.values.flatMap(\.self)
    }

    /// The bookmarks shown for `accountID`: none while its stream is suspended, as in `bookmarks`.
    public func bookmarks(accountID: UUID) -> [RoomBookmark] {
        suspendedAccounts.contains(accountID) ? [] : bookmarksByAccount[accountID] ?? []
    }

    public var autoJoinEnabled: Bool = false

    private weak var accountService: AccountService?
    private weak var chatService: ChatService?
    private let log = Logger(label: "im.ducko.core.bookmarksservice")

    public init() {}

    // MARK: - Wiring

    func setAccountService(_ service: AccountService) {
        accountService = service
    }

    func setChatService(_ service: ChatService) {
        chatService = service
    }

    // MARK: - Lifecycle

    /// Drops everything kept for one account's bookmarks. Room actions waiting for the list to settle keep waiting. A
    /// stream blip never gets here, so the list is kept for a resume.
    func purgeAccount(_ accountID: UUID) {
        bookmarksByAccount.removeValue(forKey: accountID)
        fetchedBookmarkLists.remove(accountID)
        suspendedAccounts.remove(accountID)
        completedSignInPass.remove(accountID)
        removedBookmarksByAccount.removeValue(forKey: accountID)
        settledBookmarkAccounts.remove(accountID)
        bookmarkQueues.removeValue(forKey: accountID)
        unconfirmedBookmarkRooms.removeValue(forKey: accountID)
        pendingReadBacks.removeValue(forKey: accountID)
        pendingAutojoins.removeValue(forKey: accountID)
    }

    #if DEBUG
        /// Test seam: seeds per-account bookmarks without a live PEP fetch.
        func setBookmarksForTesting(_ bookmarks: [RoomBookmark], accountID: UUID) {
            bookmarksByAccount[accountID] = bookmarks
            fetchedBookmarkLists.insert(accountID)
        }

        /// Test seam: how many operations the room's queue holds, the running one included.
        func queuedBookmarkOperationsForTesting(_ room: BareJID, accountID: UUID) -> Int {
            bookmarkQueues[accountID]?[room.description]?.pending ?? 0
        }
    #endif

    // MARK: - Public API

    /// Whether the account's bookmark list is settled: fetched or failed on this session, and not unsettled by a drop
    /// since.
    public func isBookmarkListSettled(accountID: UUID) -> Bool {
        settledBookmarkAccounts.contains(accountID)
    }

    /// Waits up to `timeout` for the account's bookmark list to settle for the session, and returns whether it did.
    /// A requested disconnect ends the wait (`endSettlementWaits(accountID:)`).
    func awaitBookmarkListSettled(accountID: UUID, timeout: Duration) async -> Bool {
        guard !settledBookmarkAccounts.contains(accountID) else { return true }
        let id = UUID()
        let deadline = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.resumeSettlementWaiter(id, accountID: accountID, settled: false)
        }
        defer { deadline.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                settlementWaiters[accountID, default: [:]][id] = continuation
            }
        } onCancel: {
            Task { @MainActor in self.resumeSettlementWaiter(id, accountID: accountID, settled: false) }
        }
    }

    /// Fetches the bookmarks and joins their auto-join rooms. Returns whether the fetch succeeded on a connection that
    /// still stands. A server that holds no bookmarks counts as a success.
    @discardableResult
    public func loadBookmarks(accountID: UUID) async -> Bool {
        guard let client = accountService?.connectedClient(for: accountID), let pepModule = await client.module(ofType: PEPModule.self) else { return false }

        do {
            let fetched = try await fetchServerBookmarks(pepModule: pepModule)
            // The same client must still be connected after the fetch: a requested disconnect or a purge during the
            // await cleared the account, and storing the list would resurrect its bookmarks.
            guard accountService?.connectedClient(for: accountID) === client else { return false }
            // Another device's first bookmark creates the node, and its notification can be handled ahead of this answer.
            // A node that did not exist therefore leaves what is kept.
            if let fetched {
                bookmarksByAccount[accountID] = fetched.map(mapToRoomBookmark)
            }
            fetchedBookmarkLists.insert(accountID)
            await autojoinRooms((bookmarksByAccount[accountID] ?? []).map(\.jidString), accountID: accountID)
            return true
        } catch {
            log.warning("Failed to load bookmarks")
            log.debug("Failed to load bookmarks: \(error.localizedDescription)")
            return false
        }
    }

    /// Turns auto-join on or off in the account's bookmark for `roomJID`, on the room's queue, so after this device's
    /// earlier operations on that bookmark. Nothing is published without a bookmark, or when the kept one is set that
    /// way already and the server is known to hold it. The caller has joined or left the room itself, so the write only
    /// keeps what it published, and joins or leaves nothing.
    func setAutojoin(_ autojoin: Bool, roomJID: BareJID, accountID: UUID) async throws {
        try await enqueueBookmarkOperation(roomJID.description, accountID: accountID) { [self] queueID in
            try await writeAutojoin(autojoin, roomJID: roomJID, accountID: accountID, queueID: queueID)
        }.value
    }

    /// Runs on the room's queue `queueID`. For an unconfirmed room the bookmark is the server's copy, read once, so the
    /// write publishes the fields another device gave it, and publishes for a room the kept list lacks. A publish the
    /// server answered confirms the server's copy, and so does an unconfirmed room the server has no copy of, whose kept
    /// bookmark is dropped. Confirming settles the room's undecided notifications (`pendingReadBacks`) and leaves this
    /// device's removal alone. A failed publish leaves the server's copy unknown. What the server answered is kept
    /// only while `queueID` is the room's queue: a purge since dropped what was known of the room.
    private func writeAutojoin(_ autojoin: Bool, roomJID: BareJID, accountID: UUID, queueID: UUID) async throws {
        let jidString = roomJID.description
        let serverUnknown = unconfirmedBookmarkRooms[accountID]?.contains(jidString) == true
        guard let existing = try await bookmark(for: roomJID, accountID: accountID) else {
            if serverUnknown, isCurrentQueue(queueID, of: jidString, accountID: accountID) {
                bookmarksByAccount[accountID]?.removeAll { $0.jidString == jidString }
                confirmServerCopy(of: jidString, accountID: accountID)
            }
            return
        }
        guard existing.autojoin != autojoin || serverUnknown else { return }
        do {
            let published = try await publishBookmark(existing.with(autojoin: autojoin), accountID: accountID, mergingCurrentExtensions: false)
            guard isCurrentQueue(queueID, of: jidString, accountID: accountID) else { return }
            confirmServerCopy(of: jidString, accountID: accountID)
            _ = upsertBookmark(published, accountID: accountID)
        } catch {
            markUnconfirmed(jidString, accountID: accountID, ifQueue: queueID)
            throw error
        }
    }

    /// Ends the room actions' waits for the account's bookmark list, on a requested disconnect.
    func endSettlementWaits(accountID: UUID) {
        resumeSettlementWaiters(accountID: accountID, settled: false)
    }

    /// The account's bookmark for `roomJID`: the kept one when the list was fetched and the room is not unconfirmed,
    /// else the server's copy.
    func bookmark(for roomJID: BareJID, accountID: UUID) async throws -> RoomBookmark? {
        guard let client = accountService?.connectedClient(for: accountID), let pepModule = await client.module(ofType: PEPModule.self) else {
            throw BookmarksError.notConnected(accountID)
        }
        return try await currentBookmark(of: roomJID, accountID: accountID, pepModule: pepModule)
    }

    /// Publishes `bookmark` under the room's canonical address on the room's queue, then keeps it under that address and
    /// joins or leaves the room as its auto-join turned. That confirms the server's copy, which settles the room's
    /// undecided notifications (`pendingReadBacks`), while this device's removal stands. When a later operation is
    /// queued behind it, that one decides instead: the bookmark is kept with the auto-join kept before, and the server's
    /// copy counts as unknown, so the later write publishes and a later read-back sees the change. A failed publish also
    /// leaves the server's copy unknown, and a publish whose queue a purge dropped keeps nothing.
    public func addBookmark(_ bookmark: RoomBookmark, accountID: UUID) async throws {
        guard let jid = BareJID.parse(bookmark.jidString) else { throw BookmarksError.invalidJID(bookmark.jidString) }
        let jidString = jid.description
        let bookmark = bookmark.with(jidString: jidString)
        try await enqueueBookmarkOperation(jidString, accountID: accountID) { [self] queueID in
            let published: RoomBookmark
            do {
                published = try await publishBookmark(bookmark, accountID: accountID, mergingCurrentExtensions: true)
            } catch {
                markUnconfirmed(jidString, accountID: accountID, ifQueue: queueID)
                throw error
            }
            guard isCurrentQueue(queueID, of: jidString, accountID: accountID) else { return }
            guard !isOvertaken(jidString, accountID: accountID) else {
                let keptAutojoin = bookmarksByAccount[accountID]?.first { $0.jidString == jidString }?.autojoin ?? false
                _ = upsertBookmark(published.with(autojoin: keptAutojoin), accountID: accountID)
                markUnconfirmed(jidString, accountID: accountID, ifQueue: queueID)
                return
            }
            confirmServerCopy(of: jidString, accountID: accountID)
            await storeBookmarks([published], accountID: accountID, confirmed: true)
        }.value
    }

    /// Publishes `bookmark` and returns it as published. With `mergingCurrentExtensions`, for a bookmark built by the
    /// caller, it first takes the extensions other clients gave the account's current copy; without, `bookmark` is that
    /// copy and carries them already.
    private func publishBookmark(_ bookmark: RoomBookmark, accountID: UUID, mergingCurrentExtensions: Bool) async throws -> RoomBookmark {
        guard let client = accountService?.connectedClient(for: accountID), let pepModule = await client.module(ofType: PEPModule.self), let discoModule = await client.module(ofType: ServiceDiscoveryModule.self) else {
            throw BookmarksError.notConnected(accountID)
        }

        guard let jid = BareJID.parse(bookmark.jidString) else {
            throw BookmarksError.invalidJID(bookmark.jidString)
        }
        // Bookmarks carry room passwords, so they are stored only where the server keeps them private.
        let accountInfo = await discoModule.accountInfo()
        guard await accountService?.isConnected(through: client, accountID: accountID) == true else { throw BookmarksError.notConnected(accountID) }
        guard let accountInfo else { throw BookmarksError.featuresUnknown }
        guard accountInfo.supportsPrivatePEPStorage else { throw BookmarksError.privateStorageUnsupported }
        var bookmark = bookmark
        if mergingCurrentExtensions {
            bookmark.extensions = try await currentBookmark(of: jid, accountID: accountID, pepModule: pepModule)?.extensions
        }
        let xmppBookmark = Bookmark(
            jid: jid,
            name: bookmark.name,
            autojoin: bookmark.autojoin,
            nickname: bookmark.nickname,
            password: bookmark.password,
            extensions: bookmark.extensions
        )
        try await pepModule.publishItem(
            node: XMPPNamespaces.bookmarks2,
            itemID: jid.description,
            payload: xmppBookmark.toXMLElement(),
            options: Bookmark.publishOptions
        )
        return bookmark
    }

    /// Retracts the account's bookmark for `jidString`, under the room's canonical address, on the room's queue. Its
    /// notification, read back after the retraction on the same queue, keeps the room joined. Without a connection it
    /// throws. A refusal ends this device's removal, leaves the kept bookmark in place, and is thrown.
    /// item-not-found means another device removed the bookmark first, so the server's copy also counts as unknown,
    /// and a later write reads it rather than publishing the kept one again. Any other failure leaves the server's copy
    /// unknown too. The kept bookmark is dropped only while the room's queue is the one the retraction ran on.
    public func removeBookmark(jidString: String, accountID: UUID) async throws {
        let queueKey = BareJID.parse(jidString)?.description ?? jidString
        try await enqueueBookmarkOperation(queueKey, accountID: accountID) { [self] queueID in
            guard let client = accountService?.connectedClient(for: accountID), let pepModule = await client.module(ofType: PEPModule.self) else {
                throw BookmarksError.notConnected(accountID)
            }

            removedBookmarksByAccount[accountID, default: []].insert(queueKey)
            do {
                try await pepModule.retractItem(node: XMPPNamespaces.bookmarks2, itemID: queueKey, notify: true)
            } catch let error as XMPPStanzaError {
                removedBookmarksByAccount[accountID]?.remove(queueKey)
                if error.condition == .itemNotFound {
                    markUnconfirmed(queueKey, accountID: accountID, ifQueue: queueID)
                }
                throw error
            } catch {
                // After a timeout or a lost connection the server may have removed it, and its notification may yet come.
                markUnconfirmed(queueKey, accountID: accountID, ifQueue: queueID)
                throw error
            }
            guard isCurrentQueue(queueID, of: queueKey, accountID: accountID) else { return }
            bookmarksByAccount[accountID]?.removeAll { $0.jidString == queueKey }
        }.value
    }

    // MARK: - Event Handling

    func handleEvent(_ event: XMPPEvent, accountID: UUID) async {
        switch event {
        case .connected:
            // A fresh stream fetches the bookmarks anew, so the list kept from the last one is dropped.
            purgeAccount(accountID)
            // Wait until initial presence + caps are on the wire before the bookmarks2 PEP fetch so the
            // server has seen this resource's caps first (XEP-0163 §4.3.3). Gating here rather than inside
            // `loadBookmarks` leaves the manual REPL `/bookmarks` refresh ungated.
            let client = accountService?.connectedClient(for: accountID)
            await client?.awaitInitialPresenceSent()
            await runSignInPass(accountID: accountID, client: client)
        case .streamResumed:
            await handleStreamResumed(accountID: accountID)
        case let .pepItemsPublished(from, node, items)
            where node == XMPPNamespaces.bookmarks2:
            await handleBookmarksPublished(from: from, items: items, accountID: accountID)
        case let .pepItemsRetracted(from, node, itemIDs)
            where node == XMPPNamespaces.bookmarks2:
            await handleBookmarksRetracted(from: from, itemIDs: itemIDs, accountID: accountID)
        case let .disconnected(reason):
            handleDisconnected(reason, accountID: accountID)
        case .authenticationFailed, .plainSignInRefused,
             .messageReceived, .presenceReceived, .iqReceived,
             .rosterUpdated,
             .presenceUpdated, .presenceSubscriptionRequest,
             .presenceSubscriptionApproved, .presenceSubscriptionRevoked,
             .messageCarbonReceived, .messageCarbonSent,
             .archivedMessagesLoaded,
             .chatStateChanged, .messageAcknowledged, .deliveryReceiptReceived, .chatMarkerReceived,
             .messageCorrected, .messageRetracted, .messageReacted, .messageModerated, .messageError,
             .roomJoined, .roomOccupantJoined, .roomOccupantUpdated, .roomOccupantLeft,
             .roomOccupantNickChanged, .roomSubjectChanged,
             .roomInviteReceived, .roomInviteBounced, .roomMessageReceived, .mucPrivateMessageReceived, .roomDestroyed,
             .mucSelfPingFailed, .roomJoinRefused,
             .jingleFileTransferReceived, .jingleFileTransferCompleted,
             .jingleFileTransferFailed, .jingleFileTransferProgress,
             .jingleChecksumReceived, .callSessionChanged,
             .pepItemsPublished, .pepItemsRetracted,
             .vcardAvatarHashReceived,
             .blockListLoaded, .contactBlocked, .contactUnblocked,
             .omemoDeviceListReceived, .omemoEncryptedMessageReceived, .omemoSessionEstablished, .omemoSessionAdvanced, .omemoRecipientsPartial, .omemoSetupChanged,
             .oobIQOfferReceived:
            break
        }
    }

    private func handleStreamResumed(accountID: UUID) async {
        suspendedAccounts.remove(accountID)
        let client = accountService?.connectedClient(for: accountID)
        // A drop interrupted the sign-in pass, so it is finished on the resumed stream.
        if !completedSignInPass.contains(accountID) {
            await runSignInPass(accountID: accountID, client: client)
        }
        await joinPendingAutojoins(accountID: accountID)
        await readBackPendingBookmarks(accountID: accountID)
        if let client, accountService?.connectedClient(for: accountID) === client {
            settleBookmarkList(accountID: accountID)
        }
    }

    private func handleDisconnected(_ reason: DisconnectReason, accountID: UUID) {
        if case .requested = reason {
            purgeAccount(accountID)
            endSettlementWaits(accountID: accountID)
        } else {
            suspendedAccounts.insert(accountID)
            // What the resume replays or fetches again could undo a room action taken meanwhile, so the actions
            // wait for it.
            settledBookmarkAccounts.remove(accountID)
        }
    }

    /// Fetches the bookmarks, then joins the auto-join rooms and the remembered ones. The pass counts as complete
    /// only while `client`, the one it started with, is still connected at its end, since a client that is tearing down
    /// has refused what the pass sent.
    private func runSignInPass(accountID: UUID, client: XMPPClient?) async {
        if await !loadBookmarks(accountID: accountID) {
            // Without a fetched list, the one kept through a drop still names the auto-join rooms. A fresh session
            // has kept none.
            await autojoinRooms((bookmarksByAccount[accountID] ?? []).map(\.jidString), accountID: accountID)
        }
        if let client, accountService?.connectedClient(for: accountID) === client {
            settleBookmarkList(accountID: accountID)
        }
        await rejoinRooms(accountID: accountID)
        guard let client, await accountService?.isConnected(through: client, accountID: accountID) == true else { return }
        completedSignInPass.insert(accountID)
    }

    private func handleBookmarksPublished(from: BareJID, items: [PEPItem], accountID: UUID) async {
        // Only process our own bookmarks
        guard let account = accountService?.accounts.first(where: { $0.id == accountID }),
              from == account.jid else { return }

        let parsed = items.compactMap { Bookmark.parse(itemID: $0.id, payload: $0.payload) }
        await storeBookmarks(parsed.map(mapToRoomBookmark), accountID: accountID, confirmed: false)
    }

    /// Stores `bookmarks` in place of the ones for the same rooms, then joins the rooms whose bookmark turned auto-join
    /// on and leaves those whose bookmark turned it off. An unconfirmed one, from a notification, for a room with a
    /// bookmark queue is neither stored nor acted on: it may be an earlier write of this device arriving
    /// late, or be overtaken by one still on its way. The server's copy is read back in its place on the room's queue.
    private func storeBookmarks(_ bookmarks: [RoomBookmark], accountID: UUID, confirmed: Bool) async {
        var joining: [String] = []
        var leaving: [String] = []
        var readBacks: [Task<Void, any Error>] = []
        for bookmark in bookmarks {
            let jidString = bookmark.jidString
            if !confirmed, bookmarkQueues[accountID]?[jidString] != nil {
                readBacks.append(readBackBookmark(jidString, accountID: accountID, retracted: false))
                continue
            }
            let wasAutojoin = upsertBookmark(bookmark, accountID: accountID)?.autojoin
            if bookmark.autojoin, wasAutojoin != true {
                joining.append(bookmark.jidString)
            } else if !bookmark.autojoin, wasAutojoin == true {
                leaving.append(bookmark.jidString)
            }
        }

        await autojoinRooms(joining, accountID: accountID)
        for jidString in leaving {
            try? await chatService?.leaveRoom(jidString: jidString, accountID: accountID)
        }
        for readBack in readBacks {
            _ = await readBack.result
        }
    }

    private func handleBookmarksRetracted(from: BareJID, itemIDs: [String], accountID: UUID) async {
        guard let account = accountService?.accounts.first(where: { $0.id == accountID }),
              from == account.jid else { return }

        var readBacks: [Task<Void, any Error>] = []
        for itemID in itemIDs {
            let jidString = BareJID.parse(itemID)?.description ?? itemID
            // A room with a bookmark queue has its server copy read back after the operations queued before it, since
            // the bookmark may have been published again since: by an older write's late result, or another device.
            if bookmarkQueues[accountID]?[jidString] != nil {
                readBacks.append(readBackBookmark(jidString, accountID: accountID, retracted: true))
            } else {
                await applyRetraction(of: jidString, accountID: accountID)
            }
        }
        for readBack in readBacks {
            _ = await readBack.result
        }
    }

    /// Drops the account's bookmark for the room, and leaves the room unless this device removed the bookmark itself.
    private func applyRetraction(of jidString: String, accountID: UUID) async {
        bookmarksByAccount[accountID]?.removeAll { $0.jidString == jidString }
        guard removedBookmarksByAccount[accountID]?.remove(jidString) == nil else { return }
        try? await chatService?.leaveRoom(jidString: jidString, accountID: accountID)
    }

    /// Joins the rooms whose kept bookmark still asks for auto-join as each join starts, since a lost auto-join's
    /// bookmark may have changed by the time it is retried. The joins run together, so a slow room holds up none of
    /// the others.
    private func autojoinRooms(_ jidStrings: [String], accountID: UUID) async {
        guard autoJoinEnabled else { return }
        let tracked = trackedRooms(accountID: accountID)
        await withTaskGroup(of: Void.self) { group in
            for jid in jidStrings.compactMap(BareJID.parse) where !tracked.contains(jid) {
                group.addTask { await self.autojoin(jid, accountID: accountID) }
            }
        }
    }

    /// Joins `jid` as its kept auto-join bookmark asks, unless the room is marked destroyed. A join lost to the
    /// connection going down is joined once it resumes, or at once when another client has taken over and finished its
    /// sign-in pass.
    private func autojoin(_ jid: BareJID, accountID: UUID) async {
        let client = accountService?.connectedClient(for: accountID)
        do {
            // Asked before the bookmark is read, so the bookmark is still the kept one as the join starts.
            guard try await chatService?.storedDestruction(of: jid, accountID: accountID) == nil,
                  let bookmark = keptAutojoinBookmark(jid.description, accountID: accountID) else { return }
            let nickname = bookmark.nickname ?? accountService?.accounts.first { $0.id == accountID }?.jid.localPart ?? ""
            guard !nickname.isEmpty else { return }
            try await chatService?.joinRoom(jid: jid, nickname: nickname, password: bookmark.password, accountID: accountID)
        } catch {
            guard Self.isLostToConnection(error), !trackedRooms(accountID: accountID).contains(jid) else {
                log.warning("Failed to auto-join a bookmarked room")
                log.debug("The bookmarked room that could not be joined is \(jid): \(error)")
                return
            }
            // The account's state lags a client that is tearing down, so the same client waits for the resume. A pass
            // still running on a new client joins the room itself.
            if let current = accountService?.connectedClient(for: accountID), current !== client, completedSignInPass.contains(accountID) {
                await autojoinRooms([jid.description], accountID: accountID)
            } else {
                pendingAutojoins[accountID, default: []].insert(jid.description)
            }
        }
    }

    /// Joins the auto-join rooms whose join the connection going down lost, as their kept bookmarks still ask.
    private func joinPendingAutojoins(accountID: UUID) async {
        guard let rooms = pendingAutojoins.removeValue(forKey: accountID) else { return }
        await autojoinRooms(Array(rooms), accountID: accountID)
    }

    /// Runs `operation` on the room's queue, once the operations queued before it are done, and keeps the room's entry
    /// for the session. The operation is handed the queue's id, which tells whether a purge dropped the queue while it
    /// ran. An operation whose queue a purge dropped while it waited does not run, and throws `notConnected`.
    private func enqueueBookmarkOperation<T: Sendable>(
        _ jidString: String, accountID: UUID, _ operation: @escaping @MainActor (_ queueID: UUID) async throws -> T
    ) -> Task<T, any Error> {
        var queue = bookmarkQueues[accountID]?[jidString] ?? BookmarkQueue()
        let previous = queue.tail
        let queueID = queue.id
        let task = Task { @MainActor in
            await previous?.value
            defer { self.finishBookmarkOperation(jidString, accountID: accountID, queueID: queueID) }
            guard self.isCurrentQueue(queueID, of: jidString, accountID: accountID) else { throw BookmarksError.notConnected(accountID) }
            return try await operation(queueID)
        }
        queue.tail = Task { _ = await task.result }
        queue.pending += 1
        bookmarkQueues[accountID, default: [:]][jidString] = queue
        return task
    }

    /// Ends one operation on the room's queue. The entry stays, and lets go of its last task once none is left.
    private func finishBookmarkOperation(_ jidString: String, accountID: UUID, queueID: UUID) {
        guard var queue = bookmarkQueues[accountID]?[jidString], queue.id == queueID else { return }
        queue.pending -= 1
        if queue.pending == 0 {
            queue.tail = nil
        }
        bookmarkQueues[accountID]?[jidString] = queue
    }

    /// Whether an operation is queued behind the running one on the room's queue. Called from within a queued
    /// operation, which counts itself until it ends.
    private func isOvertaken(_ jidString: String, accountID: UUID) -> Bool {
        (bookmarkQueues[accountID]?[jidString]?.pending ?? 0) > 1
    }

    /// Whether `queueID` is still the room's queue: a purge drops it, and with it what was known of the room.
    private func isCurrentQueue(_ queueID: UUID, of jidString: String, accountID: UUID) -> Bool {
        bookmarkQueues[accountID]?[jidString]?.id == queueID
    }

    /// Counts the room's server copy as unknown, while `queueID` is still the room's queue.
    private func markUnconfirmed(_ jidString: String, accountID: UUID, ifQueue queueID: UUID) {
        guard isCurrentQueue(queueID, of: jidString, accountID: accountID) else { return }
        unconfirmedBookmarkRooms[accountID, default: []].insert(jidString)
    }

    /// Counts the room's server copy as known, and drops the room's undecided notifications, which it settles.
    private func confirmServerCopy(of jidString: String, accountID: UUID) {
        unconfirmedBookmarkRooms[accountID]?.remove(jidString)
        pendingReadBacks[accountID]?.removeValue(forKey: jidString)
    }

    /// Reads the room's bookmark back from the server on the room's queue, for a notification of a publish or, with
    /// `retracted`, a retraction. Once it runs, it first takes on the room's undecided notification
    /// (`pendingReadBacks`), a retraction's kind winning over a publish's. A write queued ahead of it that confirmed the
    /// server's copy has dropped that notification by then.
    ///
    /// A read-back that cannot finish, for lack of a connection or a failed fetch, or that has a later operation queued
    /// behind it, decides nothing: it neither stores nor acts nor ends this device's removal, hands its kind on in
    /// `pendingReadBacks` to the operation that decides next, and counts the server's copy as unknown until then.
    ///
    /// The read-back that decides stores the server's copy as confirmed, so its auto-join joins or leaves the room.
    /// When the server holds no copy, the kept bookmark is dropped and the room is left, unless this device removed the
    /// bookmark. For a publish's notification alone, it leaves only when a bookmark was kept, and otherwise the
    /// retraction's own notification decides. Deciding a retraction's notification ends this device's removal,
    /// whatever the server holds. Nothing is kept once a purge dropped the room's queue.
    private func readBackBookmark(_ jidString: String, accountID: UUID, retracted: Bool) -> Task<Void, any Error> {
        enqueueBookmarkOperation(jidString, accountID: accountID) { [self] queueID in
            guard let jid = BareJID.parse(jidString) else { return }
            let retracted = pendingReadBacks[accountID]?.removeValue(forKey: jidString) == true || retracted
            let server: RoomBookmark?
            do {
                guard let client = accountService?.connectedClient(for: accountID), let pepModule = await client.module(ofType: PEPModule.self) else {
                    throw BookmarksError.notConnected(accountID)
                }
                server = try await fetchServerBookmark(of: jid, pepModule: pepModule)
                guard accountService?.connectedClient(for: accountID) === client else { throw BookmarksError.notConnected(accountID) }
            } catch {
                deferReadBack(jidString, retracted: retracted, accountID: accountID, queueID: queueID)
                log.warning("Failed to read back a bookmark")
                log.debug("Failed to read back a bookmark: \(error.localizedDescription)")
                return
            }
            guard isCurrentQueue(queueID, of: jidString, accountID: accountID) else { return }
            guard !isOvertaken(jidString, accountID: accountID) else {
                deferReadBack(jidString, retracted: retracted, accountID: accountID, queueID: queueID)
                return
            }
            let removedHere = if retracted {
                removedBookmarksByAccount[accountID]?.remove(jidString) != nil
            } else {
                removedBookmarksByAccount[accountID]?.contains(jidString) == true
            }
            unconfirmedBookmarkRooms[accountID]?.remove(jidString)
            guard let server else {
                let wasKept = bookmarksByAccount[accountID]?.contains { $0.jidString == jidString } == true
                bookmarksByAccount[accountID]?.removeAll { $0.jidString == jidString }
                guard wasKept || retracted, !removedHere else { return }
                try? await chatService?.leaveRoom(jidString: jidString, accountID: accountID)
                return
            }
            await storeBookmarks([server], accountID: accountID, confirmed: true)
        }
    }

    /// Leaves the room's notification of kind `retracted` to the operation that decides next, and counts the server's
    /// copy as unknown until then, while `queueID` is still the room's queue.
    private func deferReadBack(_ jidString: String, retracted: Bool, accountID: UUID, queueID: UUID) {
        guard isCurrentQueue(queueID, of: jidString, accountID: accountID) else { return }
        unconfirmedBookmarkRooms[accountID, default: []].insert(jidString)
        pendingReadBacks[accountID, default: [:]][jidString] = retracted
    }

    /// Reads back, once the stream resumes, the rooms with a notification that no operation has decided: its read-back
    /// failed or was overtaken, and neither a later read-back nor a write that confirms the server's copy settled it.
    /// The notifications stay in `pendingReadBacks` until each read-back runs and takes its room's on, so a write that
    /// a room action queued ahead of the read-back and that confirms the server's copy still settles it.
    private func readBackPendingBookmarks(accountID: UUID) async {
        guard let rooms = pendingReadBacks[accountID]?.keys else { return }
        let readBacks = rooms.map { readBackBookmark($0, accountID: accountID, retracted: false) }
        for readBack in readBacks {
            _ = await readBack.result
        }
    }

    /// Marks the account's bookmark list settled for the session and lets the room actions waiting for it go ahead.
    private func settleBookmarkList(accountID: UUID) {
        settledBookmarkAccounts.insert(accountID)
        resumeSettlementWaiters(accountID: accountID, settled: true)
    }

    private func resumeSettlementWaiters(accountID: UUID, settled: Bool) {
        let waiters = settlementWaiters.removeValue(forKey: accountID) ?? [:]
        for continuation in waiters.values {
            continuation.resume(returning: settled)
        }
    }

    private func resumeSettlementWaiter(_ id: UUID, accountID: UUID, settled: Bool) {
        settlementWaiters[accountID]?.removeValue(forKey: id)?.resume(returning: settled)
    }

    /// The account's kept bookmark for the room, while it asks for auto-join.
    private func keptAutojoinBookmark(_ jidString: String, accountID: UUID) -> RoomBookmark? {
        bookmarksByAccount[accountID]?.first { $0.jidString == jidString && $0.autojoin }
    }

    private static func isLostToConnection(_ error: any Error) -> Bool {
        switch error {
        case ChatService.ChatServiceError.notConnected, XMPPClientError.notConnected: true
        default: false
        }
    }

    /// Rejoins the remembered rooms that no auto-join bookmark covers and that the room module does not already track,
    /// where auto-join is on. It reads the account's bookmark list, so call it once that list is settled, fetched or
    /// kept.
    private func rejoinRooms(accountID: UUID) async {
        guard autoJoinEnabled else { return }
        let autoJoined = (bookmarksByAccount[accountID] ?? []).filter(\.autojoin).compactMap { BareJID.parse($0.jidString) }
        await chatService?.rejoinRooms(accountID: accountID, excluding: trackedRooms(accountID: accountID).union(autoJoined))
    }

    /// The rooms the room module already tracks, which a join must leave alone. A resumed stream carries its rooms
    /// over, and a fresh session starts with none.
    private func trackedRooms(accountID: UUID) -> Set<BareJID> {
        Set((accountService?.connectedRoomModule(for: accountID)?.roomOccupancies ?? [:]).keys)
    }

    /// The bookmark the account already has for `jid`. Without a fetched list, or for an unconfirmed room, the server's
    /// copy of that bookmark is asked for. item-not-found means there is no copy. Any other fetch error is thrown, so an
    /// edit fails rather than dropping other clients' extensions.
    private func currentBookmark(of jid: BareJID, accountID: UUID, pepModule: PEPModule) async throws -> RoomBookmark? {
        if fetchedBookmarkLists.contains(accountID), unconfirmedBookmarkRooms[accountID]?.contains(jid.description) != true {
            return bookmarksByAccount[accountID]?.first { $0.jidString == jid.description }
        }
        return try await fetchServerBookmark(of: jid, pepModule: pepModule)
    }

    /// The server's copy of the account's bookmark for `jid`, or nil when item-not-found says it has none.
    private func fetchServerBookmark(of jid: BareJID, pepModule: PEPModule) async throws -> RoomBookmark? {
        try await fetchServerBookmarks(itemID: jid.description, pepModule: pepModule)?.first { $0.jid == jid }.map(mapToRoomBookmark)
    }

    /// The bookmarks the server holds for the account, or only the one stored as `itemID`. `nil` for item-not-found, which
    /// says that it holds none, as before the account's first bookmark creates the node.
    private func fetchServerBookmarks(itemID: String? = nil, pepModule: PEPModule) async throws -> [Bookmark]? {
        do {
            return try await pepModule.retrieveItems(node: XMPPNamespaces.bookmarks2, itemID: itemID)
                .compactMap { Bookmark.parse(itemID: $0.id, payload: $0.payload) }
        } catch let stanzaError as XMPPStanzaError where stanzaError.condition == .itemNotFound {
            return nil
        }
    }

    /// Stores `bookmark` in place of the account's bookmark for the same room, and returns the one it replaced.
    private func upsertBookmark(_ bookmark: RoomBookmark, accountID: UUID) -> RoomBookmark? {
        if let index = bookmarksByAccount[accountID]?.firstIndex(where: { $0.jidString == bookmark.jidString }) {
            let replaced = bookmarksByAccount[accountID]?[index]
            bookmarksByAccount[accountID]?[index] = bookmark
            return replaced
        } else {
            bookmarksByAccount[accountID, default: []].append(bookmark)
            return nil
        }
    }

    private func mapToRoomBookmark(_ bookmark: Bookmark) -> RoomBookmark {
        var roomBookmark = RoomBookmark(
            jidString: bookmark.jid.description,
            name: bookmark.name,
            autojoin: bookmark.autojoin,
            nickname: bookmark.nickname,
            password: bookmark.password
        )
        roomBookmark.extensions = bookmark.extensions
        return roomBookmark
    }
}

/// One room's bookmark writes, read-backs and queued notifications, run one after another.
private struct BookmarkQueue {
    /// Tells this queue apart from one a purge and a later operation put in its place.
    let id = UUID()
    /// The last operation queued, until none is left.
    var tail: Task<Void, Never>?
    /// The operations queued and not yet ended, the running one included.
    var pending = 0
}

private extension RoomBookmark {
    func with(jidString: String? = nil, autojoin: Bool? = nil) -> RoomBookmark {
        var changed = RoomBookmark(
            jidString: jidString ?? self.jidString, name: name, autojoin: autojoin ?? self.autojoin, nickname: nickname, password: password
        )
        changed.extensions = extensions
        return changed
    }
}
