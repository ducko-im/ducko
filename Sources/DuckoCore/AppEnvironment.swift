import DuckoXMPP
import Foundation

@MainActor @Observable
public final class AppEnvironment {
    public nonisolated let store: any PersistenceStore
    public nonisolated let transcripts: any TranscriptStore
    public nonisolated let credentialStore: any CredentialStore
    public nonisolated let sessionFiles: SessionFiles
    public let accountService: AccountService
    public let chatService: ChatService
    public let presenceService: PresenceService
    public let rosterService: RosterService
    public let fileTransferService: FileTransferService
    public let bookmarksService: BookmarksService
    public let readStateService: ReadStateService
    public let avatarService: AvatarService
    public let profileService: ProfileService
    public let linkPreviewService: LinkPreviewService
    public let omemoService: OMEMOService
    public let callService: CallService

    let filterPipeline: MessageFilterPipeline
    private let callAccounts: ServiceCallAccounts
    private let callRecorder: CallRecorder
    private let onExternalEvent: (@Sendable (XMPPEvent, UUID) -> Void)?
    /// One-shot tasks not tied to an account (filter registration, test seam), each keyed by a UUID and
    /// self-removing on completion. Drained by `shutdown(within:)` so they can't race teardown.
    private var pendingTasks: [UUID: Task<Void, Never>] = [:]
    /// Per-event dispatch fan-out tasks, keyed by account so a user-initiated disconnect can cancel just that
    /// account's in-flight events (`cancelDispatchTasks(for:)`) before purging its state. Each self-removes on
    /// completion; all are drained by `shutdown(within:)`.
    private var dispatchTasksByAccount: [UUID: [UUID: Task<Void, Never>]] = [:]

    public init(
        store: any PersistenceStore,
        transcripts: any TranscriptStore,
        credentialStore: (any CredentialStore)? = nil,
        omemoStore: (any OMEMOStore)? = nil,
        trustOnFirstUse: @escaping @MainActor () -> Bool = { OMEMOPreferences.shared.trustOnFirstUse },
        linkPreviewFetcher: any LinkPreviewFetcher = NoOpLinkPreviewFetcher(),
        downloadsDirectory: URL = .downloadsDirectory,
        sessionFiles: SessionFiles = SessionFiles(),
        uncachedFileDownload: @escaping FileTransferService.RemoteFileDownload = FileTransferService.fetchUncachedFile,
        clientFactory: any XMPPClientFactory = DefaultXMPPClientFactory(),
        networkPath: NetworkPathSource? = nil,
        browserAuthorizer: any BrowserAuthorizer = NoOpBrowserAuthorizer(),
        callEngine: (any CallMediaEngine)? = nil,
        onExternalEvent: (@Sendable (XMPPEvent, UUID) -> Void)? = nil
    ) {
        let resolvedCredentialStore = credentialStore ?? CredentialStoreFactory.makeDefault()

        let pipeline = MessageFilterPipeline()
        let chatService = ChatService(store: store, transcripts: transcripts, filterPipeline: pipeline)
        chatService.asksAboutUndecidedDevices = true
        let presenceService = PresenceService()
        let rosterService = RosterService(store: store)
        let accountService = AccountService(
            store: store, credentialStore: resolvedCredentialStore, clientFactory: clientFactory, networkPath: networkPath,
            browserAuthorizer: browserAuthorizer
        )
        accountService.retriesFailedConnects = true
        let bookmarksService = BookmarksService()
        bookmarksService.autoJoinEnabled = true
        let readStateService = ReadStateService()
        readStateService.syncsReadState = true
        let avatarService = AvatarService(store: store)
        let profileService = ProfileService()
        let fileTransferService = FileTransferService(
            downloadsDirectory: downloadsDirectory, sessionFiles: sessionFiles, uncachedFileDownload: uncachedFileDownload
        )
        let linkPreviewService = LinkPreviewService(fetcher: linkPreviewFetcher, store: store)
        let omemoService = OMEMOService(omemoStore: omemoStore ?? NoOpOMEMOStore(), trustOnFirstUse: trustOnFirstUse)
        let callService = CallService(engine: callEngine, preferences: .shared)

        self.store = store
        self.transcripts = transcripts
        self.credentialStore = resolvedCredentialStore
        self.sessionFiles = sessionFiles
        self.accountService = accountService
        self.chatService = chatService
        self.presenceService = presenceService
        self.rosterService = rosterService
        self.bookmarksService = bookmarksService
        self.readStateService = readStateService
        self.avatarService = avatarService
        self.profileService = profileService
        self.fileTransferService = fileTransferService
        self.linkPreviewService = linkPreviewService
        self.omemoService = omemoService
        self.callService = callService
        self.callAccounts = ServiceCallAccounts(
            accountService: accountService, chatService: chatService, presenceService: presenceService, rosterService: rosterService,
            contactFeatures: fileTransferService.contactFeatures, store: store
        )
        self.callRecorder = CallRecorder(calls: callService, chat: chatService)
        self.filterPipeline = pipeline
        self.onExternalEvent = onExternalEvent

        wireServices()
        wireEventDispatch()
        registerFilters()
    }

    private func wireServices() {
        chatService.setAccountService(accountService)
        chatService.setOMEMOService(omemoService)
        presenceService.setAccountService(accountService)
        rosterService.setAccountService(accountService)
        rosterService.setPresenceService(presenceService)
        presenceService.onContactWentOffline = { [weak rosterService, weak chatService] jid, accountID in
            chatService?.contactWentOffline(jid, accountID: accountID)
            await rosterService?.updateLastSeen(jid: jid, date: Date(), accountID: accountID)
        }
        bookmarksService.setAccountService(accountService)
        bookmarksService.setChatService(chatService)
        readStateService.setAccountService(accountService)
        readStateService.setChatService(chatService)
        avatarService.setAccountService(accountService)
        avatarService.setRosterService(rosterService)
        avatarService.setPresenceService(presenceService)
        avatarService.setProfileService(profileService)
        profileService.setAccountService(accountService)
        fileTransferService.setAccountService(accountService)
        fileTransferService.setChatService(chatService)
        fileTransferService.setPresenceService(presenceService)
        omemoService.setAccountService(accountService)
        omemoService.setChatService(chatService)
        chatService.onDevicesLeftOut = { [weak omemoService] conversation, leftOut in
            await omemoService?.noteDevicesLeftOut(leftOut, in: conversation)
        }
        accountService.setOMEMOService(omemoService)
        accountService.sharesIdle = { [weak presenceService] in presenceService?.sharesIdle ?? false }
        accountService.onRosterSessionStarted = { [weak rosterService] accountID, sessionID, client in
            rosterService?.beginSession(accountID: accountID, sessionID: sessionID, client: client)
        }
        accountService.onRosterSessionEnded = { [weak rosterService] accountID, sessionID in
            rosterService?.endSession(accountID: accountID, sessionID: sessionID)
        }
        accountService.onSessionStarting = { [weak chatService, weak callAccounts] accountID in
            await chatService?.captureCatchUpStart(accountID: accountID)
            await callAccounts?.noteRooms(accountID: accountID)
        }
        wireCalls()
        wireTeardown()
    }

    /// Without an engine no client gets call sessions, so none takes a call or advertises that it can.
    private func wireCalls() {
        callService.accounts = callAccounts
        if callService.engine != nil {
            accountService.callSessions = { [weak callService] in callService?.sessions(for: $0) }
        }
        callRecorder.wire()
    }

    /// What a requested disconnect, a disable and a delete each drop of an account's state.
    private func wireTeardown() {
        accountService.onRequestedDisconnect = { [weak self] accountID in
            guard let self else { return }
            cancelDispatchTasks(for: accountID)
            rosterService.purgeAccount(accountID)
            presenceService.purgeAccount(accountID)
            chatService.purgeAccount(accountID)
            bookmarksService.purgeAccount(accountID)
            bookmarksService.endSettlementWaits(accountID: accountID)
            readStateService.purgeAccount(accountID)
            avatarService.purgeAccount(accountID)
            fileTransferService.purgeAccount(accountID)
            callService.purgeAccount(accountID)
            omemoService.clearSetupState(accountID: accountID)
        }
        accountService.onSessionClosing = { [chatService] accountID in
            chatService.closeSends(accountID: accountID)
        }
        accountService.onAccountDisabled = { [weak rosterService] accountID in
            rosterService?.removeFromContactList(accountID)
        }
        // A delete also drops what a disconnect keeps showing of the account.
        accountService.onAccountDeleted = { [weak self] accountID in
            guard let self else { return }
            rosterService.removeFromContactList(accountID)
            rosterService.forgetAccount(accountID)
            profileService.forgetAccount(accountID)
            chatService.forgetAccount(accountID)
            callService.forgetAccount(accountID)
            // The OMEMO seen-device cache, setup dismissals and who was left out outlive a disconnect, so only a delete drops
            // them.
            omemoService.purgeSeenDeviceClassifications(accountID: accountID)
            omemoService.forgetSetupDismissals(accountID: accountID)
            omemoService.forgetLeftOutDevices(accountID: accountID)
        }
    }

    /// Fans each account event out to the consuming services on a stored, self-removing task so the
    /// per-event dispatch can be drained on shutdown. Assigned after stored-property initialization so the
    /// closure reaches the services through `self`.
    private func wireEventDispatch() {
        accountService.onEvent = { [weak self] event, accountID in
            guard let self else { return }
            rosterService.receiveRosterEvent(event, accountID: accountID)
            omemoService.receiveSetupEvent(event, accountID: accountID)
            chatService.receiveSendOutcome(event, accountID: accountID)
            chatService.receiveCatchUpEvent(event, accountID: accountID)
            readStateService.receiveReadStateEvent(event, accountID: accountID)
            avatarService.receiveAvatarEvent(event, accountID: accountID)
            callService.receiveCallEvent(event, accountID: accountID)
            let taskID = UUID()
            dispatchTasksByAccount[accountID, default: [:]][taskID] = Task { @MainActor [weak self] in
                defer { self?.dispatchTasksByAccount[accountID]?[taskID] = nil }
                guard let self else { return }
                // Shutdown and user-initiated disconnect both cancel this task. Re-check between every handler:
                // bailing before fan-out stops a cancelled dispatch from spawning child work after a `shutdown`
                // drain snapshot, and re-checking between awaits stops a task that was suspended inside one
                // handler from resuming into later handlers and repopulating per-account state a
                // `disconnect`/`deleteAccount` purge just cleared.
                if Task.isCancelled { return }
                await chatService.handleEvent(event, accountID: accountID)
                if Task.isCancelled { return }
                readStateService.handleEvent(event, accountID: accountID)
                if Task.isCancelled { return }
                await presenceService.handleEvent(event, accountID: accountID)
                if Task.isCancelled { return }
                await rosterService.handleEvent(event, accountID: accountID)
                if Task.isCancelled { return }
                fileTransferService.handleJingleEvent(event, accountID: accountID)
                if Task.isCancelled { return }
                await bookmarksService.handleEvent(event, accountID: accountID)
                if Task.isCancelled { return }
                await avatarService.handleEvent(event, accountID: accountID)
                if Task.isCancelled { return }
                await omemoService.handleEvent(event, accountID: accountID)
            }
            onExternalEvent?(event, accountID)
        }
    }

    // MARK: - Shutdown

    /// Cancels and bounded-awaits the fire-and-forget tasks spawned outside the account-teardown path: per-event
    /// dispatch, filter registration, and what each service hands over in `takePendingTasks()`. The tasks that record
    /// how sends ended and the messages still to be stored are awaited too, but never cancelled.
    /// Does not disconnect accounts — that stays with `AccountService.disconnectAll`.
    public func shutdown(within deadline: Duration) async {
        accountService.stopNetworkMonitoring()
        let tasks = takePendingTasks()
            + chatService.takePendingTasks()
            + fileTransferService.takePendingTasks()
            + rosterService.takePendingTasks()
            + readStateService.takePendingTasks()
            + avatarService.takePendingTasks()
            + callService.takePendingTasks()
        for task in tasks {
            task.cancel()
        }
        let settlements = chatService.pendingSendSettlements
        await runBounded(within: deadline) {
            for task in tasks + settlements {
                _ = await task.value
            }
            // Last, since the tasks above can still queue what they received.
            await self.chatService.finishQueuedOperations()
        }
    }

    /// Returns this environment's in-flight event/filter task handles and clears the stores, so
    /// `shutdown(within:)` operates on a captured snapshot rather than the live stores.
    private func takePendingTasks() -> [Task<Void, Never>] {
        var tasks = Array(pendingTasks.values)
        pendingTasks.removeAll()
        for perAccount in dispatchTasksByAccount.values {
            tasks.append(contentsOf: perAccount.values)
        }
        dispatchTasksByAccount.removeAll()
        return tasks
    }

    /// Cancels and drops every in-flight event-dispatch task for `accountID`. Called from
    /// `AccountService.onRequestedDisconnect` so a queued/in-flight stale event can't repopulate per-account
    /// state that the user-initiated disconnect is about to purge. A not-yet-started task bails at its
    /// top-level `Task.isCancelled` check; an already-suspended roster handler is additionally caught by the
    /// per-account load-generation guard.
    private func cancelDispatchTasks(for accountID: UUID) {
        guard let tasks = dispatchTasksByAccount.removeValue(forKey: accountID) else { return }
        for task in tasks.values {
            task.cancel()
        }
    }

    #if DEBUG
        /// Test seam: lets `shutdown` draining run against a task of controlled duration.
        func registerPendingTaskForTesting(_ task: Task<Void, Never>) {
            pendingTasks[UUID()] = task
        }
    #endif

    // MARK: - Account Teardown

    /// Removes a local account: disconnect, optionally delete transcripts, delete account data.
    /// All steps are fail-safe — errors are suppressed since this is cleanup.
    public func removeAccount(_ id: UUID, includeHistory: Bool) async {
        let accountJID = accountService.accounts.first(where: { $0.id == id })?.jid.description
        await accountService.disconnect(accountID: id)
        // A history that is kept gets what still waits.
        if !includeHistory { await chatService.finishQueuedOperations(accountID: id) }
        // Anything stored once the history is deleted would start its chat anew.
        await chatService.endQueuedOperations(accountID: id)
        if includeHistory {
            try? await chatService.deleteTranscriptsForAccount(id)
            try? await store.deleteConversations(for: id)
        } else if let accountJID {
            try? await store.unlinkConversations(for: id, restoreImportSourceJID: accountJID)
        }
        try? await store.deleteContacts(for: id)
        try? await accountService.deleteAccount(id)
    }

    /// Cancels server-side registration (XEP-0077), then removes the account locally.
    /// Throws only if server-side cancellation fails. Local cleanup is fail-safe.
    public func cancelAccount(_ id: UUID, includeHistory: Bool) async throws {
        try await accountService.cancelRegistration(accountID: id)
        await removeAccount(id, includeHistory: includeHistory)
    }

    // MARK: - Room Actions

    /// Leaves the room, stops it rejoining on connect, and turns off auto-join in its bookmark.
    public func leaveRoom(_ room: BareJID, accountID: UUID) async throws -> RoomActionOutcome {
        try await requireRoomActionsAllowed(in: room, accountID: accountID, within: Self.bookmarkSettlementWait)
        return try await leaveAndStopAutojoin(room, accountID: accountID)
    }

    /// Joins the room under `nickname`, else the stored one, else the account's local part, with `password`, else the
    /// bookmark's. The room rejoins on connect, and auto-join is turned on in an existing bookmark of it. `timeout`
    /// bounds the wait for the account's bookmarks, then the wait for the room's answer.
    public func joinRoom(
        _ room: BareJID, nickname: String?, password: String?, accountID: UUID, timeout: Duration = .seconds(5)
    ) async throws -> RoomActionOutcome {
        try await requireRoomActionsAllowed(in: room, accountID: accountID, within: timeout)
        var resolvedNickname = nickname
        if resolvedNickname == nil {
            let facts = chatService.sessionFacts(for: room, accountID: accountID)
            resolvedNickname = await chatService.ownNickname(facts: facts)
        }
        let accountLocalPart = accountService.accounts.first { $0.id == accountID }?.jid.localPart
        var resolvedPassword = password
        if resolvedPassword == nil {
            resolvedPassword = try? await bookmarksService.bookmark(for: room, accountID: accountID)?.password
        }
        try await chatService.joinRoomAwaitingEcho(
            jid: room, nickname: resolvedNickname ?? accountLocalPart ?? "", password: resolvedPassword, accountID: accountID, timeout: timeout
        )
        // A Leave, Remove, removal or refusal handled since the room answered stands, so auto-join is left alone. Checked
        // in the same step that queues the bookmark update, so one handled later queues its own update after this one. An
        // account that dropped meanwhile has no membership, and its bookmark update is tried, so its failure is reported.
        let membership = chatService.roomMembership(forRoomJIDString: room.description, accountID: accountID)
        if let membership, membership != .joined {
            return RoomActionOutcome(bookmarkError: nil)
        }
        return await autojoinOutcome(true, room: room, accountID: accountID)
    }

    /// String overload of `joinRoom(_:nickname:password:accountID:timeout:)`. Throws `.invalidJID` on parse failure.
    public func joinRoom(
        jidString: String, nickname: String?, password: String?, accountID: UUID, timeout: Duration = .seconds(5)
    ) async throws -> RoomActionOutcome {
        guard let room = BareJID.parse(jidString) else { throw ChatService.ChatServiceError.invalidJID(jidString) }
        return try await joinRoom(room, nickname: nickname, password: password, accountID: accountID, timeout: timeout)
    }

    /// Hides the room's row, or with `includeHistory` deletes its transcript and conversation, after leaving it and
    /// turning off its rejoin on connect and its bookmark's auto-join. It runs in any membership except a join still
    /// awaiting its answer.
    public func removeRoomFromList(_ room: BareJID, accountID: UUID, includeHistory: Bool) async throws -> RoomActionOutcome {
        try await requireRoomActionsAllowed(in: room, accountID: accountID, within: Self.bookmarkSettlementWait)
        let outcome = try await leaveAndStopAutojoin(room, accountID: accountID)
        try await takeOffList(room, accountID: accountID, includeHistory: includeHistory)
        return outcome
    }

    /// Destroys the room for everyone and marks it destroyed. Then it hides the room's row, or with `includeHistory`
    /// deletes its transcript and conversation, and turns off its bookmark's auto-join. It throws, with nothing changed
    /// on this Mac, when room actions may not run yet, when the server refused, or when its answer never came. Without
    /// an answer the room may be destroyed all the same. If the user is in it, its own event then marks it and keeps
    /// the history.
    public func destroyRoom(_ room: BareJID, reason: String?, accountID: UUID, includeHistory: Bool) async throws -> RoomActionOutcome {
        try await requireRoomActionsAllowed(in: room, accountID: accountID, within: Self.bookmarkSettlementWait)
        try await chatService.destroyRoom(jid: room, reason: reason, accountID: accountID)
        // Before the bookmark's update, which waits for the server: the user could join the address again meanwhile, and
        // this would then hide or delete the new room.
        var historyError: (any Error)?
        do {
            try await takeOffList(room, accountID: accountID, includeHistory: includeHistory)
        } catch {
            historyError = error
        }
        let bookmarkError = await autojoinOutcome(false, room: room, accountID: accountID).bookmarkError
        return RoomActionOutcome(bookmarkError: bookmarkError, historyError: historyError)
    }

    /// String overload of `destroyRoom(_:reason:accountID:includeHistory:)`. Throws `.invalidJID` on parse failure.
    public func destroyRoom(jidString: String, reason: String?, accountID: UUID, includeHistory: Bool) async throws -> RoomActionOutcome {
        guard let room = BareJID.parse(jidString) else { throw ChatService.ChatServiceError.invalidJID(jidString) }
        return try await destroyRoom(room, reason: reason, accountID: accountID, includeHistory: includeHistory)
    }

    /// How long Leave, Remove, and Destroy wait for the account's bookmarks to settle.
    private static let bookmarkSettlementWait = Duration.seconds(5)

    /// Room actions run only on a connected account, once the room's join has its answer and the account's bookmarks
    /// are settled for the session, so nothing loaded or answered later undoes them. They wait up to `timeout` for the
    /// bookmarks, and change nothing when they may not run.
    private func requireRoomActionsAllowed(in room: BareJID, accountID: UUID, within timeout: Duration) async throws {
        guard chatService.roomMembership(forRoomJIDString: room.description, accountID: accountID) != nil else {
            throw ChatService.ChatServiceError.notConnected(accountID)
        }
        let settled = await bookmarksService.awaitBookmarkListSettled(accountID: accountID, timeout: timeout)
        guard let membership = chatService.roomMembership(forRoomJIDString: room.description, accountID: accountID) else {
            throw ChatService.ChatServiceError.notConnected(accountID)
        }
        guard settled, membership != .joining else {
            throw ChatService.ChatServiceError.roomBusy(room)
        }
    }

    private func leaveAndStopAutojoin(_ room: BareJID, accountID: UUID) async throws -> RoomActionOutcome {
        try await chatService.leaveRoom(jid: room, accountID: accountID)
        return await autojoinOutcome(false, room: room, accountID: accountID)
    }

    private func takeOffList(_ room: BareJID, accountID: UUID, includeHistory: Bool) async throws {
        if includeHistory {
            try await chatService.deleteRoomConversation(jid: room, accountID: accountID)
        } else {
            try await chatService.setRoomListed(false, jid: room, accountID: accountID)
        }
    }

    private func autojoinOutcome(_ autojoin: Bool, room: BareJID, accountID: UUID) async -> RoomActionOutcome {
        do {
            try await bookmarksService.setAutojoin(autojoin, roomJID: room, accountID: accountID)
            return RoomActionOutcome(bookmarkError: nil)
        } catch {
            return RoomActionOutcome(bookmarkError: error)
        }
    }

    // MARK: - Filters

    private func registerFilters() {
        let taskID = UUID()
        pendingTasks[taskID] = Task { [weak self] in
            defer { self?.pendingTasks[taskID] = nil }
            guard let self else { return }
            await filterPipeline.register(StylingFilter())
            await filterPipeline.register(LinkDetectionFilter())
            await filterPipeline.register(EmojiFilter())
            await filterPipeline.register(MentionFilter())
            await filterPipeline.register(LinkPreviewFilter(previewService: linkPreviewService))
        }
    }
}
