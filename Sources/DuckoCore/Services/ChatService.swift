// Split candidate.
// swiftlint:disable file_length
import DuckoXMPP
import Foundation
import Logging

private let log = Logger(label: "im.ducko.core.chat")

@MainActor @Observable
public final class ChatService { // swiftlint:disable:this type_body_length
    public private(set) var openConversations: [Conversation] = []
    /// The open conversations without those of an account whose chats `AccountService.showsChats(of:)` hides. A disabled
    /// account's stay in `openConversations`, so their settings, such as muting, are known while it is connected by hand,
    /// and their unread messages count again once it is enabled.
    public var shownConversations: [Conversation] {
        guard let accountService else { return openConversations }
        let hidden = Set(accountService.accounts.map(\.id).filter { !accountService.showsChats(of: $0) })
        guard !hidden.isEmpty else { return openConversations }
        return openConversations.filter { $0.accountID.map(hidden.contains) != true }
    }

    /// Per-account conversation cache. `openConversations` is the rebuilt union of every slot,
    /// so a fetch/refresh on one account never drops another account's conversations. Stays the
    /// source of truth behind the published union — mutate slots and call `rebuildOpenConversations()`.
    private(set) var conversationsByAccount: [UUID: [Conversation]] = [:]
    public private(set) var activeConversationID: UUID?
    public private(set) var messages: [ChatMessage] = []
    /// Incoming typing state keyed by account, then peer — the same peer JID on two accounts
    /// must light up only the account that received the `composing`.
    public private(set) var typingStates: [UUID: [BareJID: ChatState]] = [:]
    public var pendingInvites: [PendingRoomInvite] {
        roomService.pendingInvites
    }

    /// Per-conversation revision tick. The chat view observes via `.onChange` to refresh after amendments
    /// (corrections, retractions, markers) — these don't bump `lastMessageDate`.
    public private(set) var messagesRevisions: [UUID: Int] = [:]
    public var onIncomingMessage: ((ChatMessage, Conversation) -> Void)?
    /// A join that created a room, which stays locked until its configuration is submitted. Called once per creating
    /// join, unless a leave or the end of the session cleared the mark before the join was stored.
    public var onRoomCreated: ((_ roomJID: String, _ accountID: UUID) -> Void)?
    /// A correction or retraction that came encrypted and was applied, as the event a plaintext one comes in, and its
    /// account.
    public var onDecryptedAmendment: ((XMPPEvent, UUID) -> Void)?
    public var onHeadlineMessage: (@Sendable (XMPPMessage) -> Void)?
    /// A stored message whose session ended without proof that the server has it, and its conversation. A requested
    /// disconnect waits for it, so it must not disconnect the account itself.
    public var onSendUnconfirmed: (@MainActor (ChatMessage, Conversation) async -> Void)?

    let store: any PersistenceStore
    let transcripts: any TranscriptStore
    private let filterPipeline: MessageFilterPipeline
    weak var accountService: AccountService?
    private(set) weak var omemoService: OMEMOService?
    /// The `paused` each chat gets once the user stops typing, per account.
    var typingDebounce: [UUID: [ChatStateRecipient: Task<Void, Never>]] = [:]
    /// The chat state last sent to each chat, per account, so typing sends `composing` once, not on every keystroke.
    var sentChatStates: [UUID: [ChatStateRecipient: ChatState]] = [:]
    /// The contacts and occupants, per account, whose last message came without a chat state and who get none, across sessions.
    var chatStateSilentPeers: [UUID: Set<ChatStateRecipient>] = [:]
    /// Fire-and-forget MAM sync tasks that outlive the
    /// call that spawned them. Drained by `AppEnvironment.shutdown(within:)` so they can't race transcript
    /// teardown; each task removes its own handle on completion via `defer`.
    private var pendingTasks: [UUID: Task<Void, Never>] = [:]
    /// Per account, the messages on their way in its present session, or in one that can still be resumed, by stanza id.
    var outstandingSends: [UUID: [String: OutstandingSend]] = [:]
    /// By message id, `.sending` for each outstanding send, and `.sent` for each message acknowledged since the app
    /// started, whose stored proof a view may not have read yet.
    var liveSendStates: [UUID: LiveSendState] = [:]
    /// Per account, the tasks that record how its sends ended. They are never cancelled, since a dropped write would
    /// lose an acknowledgement. Each removes itself once done.
    var sendSettlements: [UUID: [UUID: Task<Void, Never>]] = [:]
    /// Where each account's catch-up starts reading the archives, noted on connect, moved back before sends that may be
    /// lost, and kept until a catch-up completes.
    var catchUpStarts: [UUID: CatchUpStart] = [:]
    /// Per account, the rooms whose catch-up waits for their join to confirm the user's own occupant id.
    var deferredRoomCatchUps: [UUID: Set<UUID>] = [:]
    /// The rooms whose archive a catch-up reads right now, so a room's waiting read and the next session's catch-up
    /// never read it at once.
    var roomCatchUpsInProgress: Set<UUID> = []
    /// Per-account map of the peer's most-recently-seen full-JID resource for live 1:1 chats
    /// (RFC 6121 §5.1 resource locking). Account-scoped — the same bare peer JID can exist under
    /// multiple accounts. Internal routing state, not observed UI state, so kept `private`.
    private var lockedResourcesByAccount: [UUID: [BareJID: String]] = [:]
    /// Arrival sequence (from `nextLockSequence`) of the inbound that currently owns each peer's lock.
    /// Guards against an arrival-older message overwriting a newer lock when the per-event handler Tasks
    /// resume on the MainActor out of order.
    private var lockSequenceByPeer: [UUID: [BareJID: UInt64]] = [:]
    private var nextInboundLockSequence: UInt64 = 0
    /// Chats whose encryption a contact's message is switching on, or back from a request for unencrypted messages,
    /// right now.
    var encryptionSwitchesInFlight: Set<UUID> = []
    /// Conversations whose contact's request for unencrypted messages is being recorded right now.
    var plaintextRequestsInFlight: Set<UUID> = []
    /// The messages whose corrections are being sent right now.
    var correctionsInFlight: Set<UUID> = []
    /// The message each conversation's last displayed marker named, so looking at an unchanged chat again does not
    /// send the contact the same marker again.
    private var lastDisplayedMarkerSent: [UUID: UUID] = [:]
    /// Registry of pending room-join waiters keyed by `(accountID, room)`.
    var roomJoinNotifiers: [RoomJoinKey: RoomJoinNotifier] {
        roomService.roomJoinNotifiers
    }

    @ObservationIgnored lazy var roomService = RoomService(
        store: store,
        ensureConversation: { [weak self] room, listing, accountID in
            guard let self else { throw CancellationError() }
            _ = try await findOrCreateGroupConversation(for: room, listing: listing, accountID: accountID)
        },
        didUpdateConversation: { [weak self] conversation in self?.updateCachedConversation(conversation) }
    )

    @ObservationIgnored package lazy var featureSource: any DiscoveredFeatureSource = ClientFeatureSource { [weak self] in self?.accountService }

    public init(store: any PersistenceStore, transcripts: any TranscriptStore, filterPipeline: MessageFilterPipeline) {
        self.store = store
        self.transcripts = transcripts
        self.filterPipeline = filterPipeline
    }

    // MARK: - Wiring

    func setAccountService(_ service: AccountService) {
        accountService = service
        roomService.setAccountService(service)
    }

    func setOMEMOService(_ service: OMEMOService) {
        omemoService = service
    }

    // MARK: - Shutdown

    /// Returns the in-flight fire-and-forget task handles and clears the stores, so
    /// `AppEnvironment.shutdown(within:)` can cancel and bounded-await a captured snapshot.
    /// Synchronous: it neither cancels nor awaits — that is the caller's job.
    func takePendingTasks() -> [Task<Void, Never>] {
        var tasks = Array(pendingTasks.values) + roomService.takePendingTasks()
        pendingTasks.removeAll()
        for perJID in typingDebounce.values {
            tasks.append(contentsOf: perJID.values)
        }
        typingDebounce.removeAll()
        return tasks
    }

    #if DEBUG
        /// Test seam: lets `shutdown` draining run against a task of controlled duration.
        func registerPendingTaskForTesting(_ task: Task<Void, Never>) {
            pendingTasks[UUID()] = task
        }
    #endif

    // MARK: - Resource Locking (RFC 6121 §5.1)

    /// Resolves the recipient for a 1:1 send: the locked full JID when a resource is locked for `jid`,
    /// otherwise the bare JID. Single decision point for full-vs-bare so the fallback rule lives in one place.
    func recipientJID(for jid: BareJID, accountID: UUID) -> JID {
        guard let resource = lockedResourcesByAccount[accountID]?[jid],
              let fullJID = FullJID(bareJID: jid, resourcePart: resource) else {
            return .bare(jid)
        }
        return .full(fullJID)
    }

    /// The resource the contact last wrote from, while it is still online.
    func lockedResource(for jid: BareJID, accountID: UUID) -> String? {
        lockedResourcesByAccount[accountID]?[jid]
    }

    /// Releases the lock for `jid`, so subsequent sends fall back to the bare JID.
    private func clearLock(for jid: BareJID, accountID: UUID) {
        lockedResourcesByAccount[accountID]?.removeValue(forKey: jid)
    }

    /// Drops every lock for `accountID`. Peer-resource locks are meaningless once our own session ends.
    private func clearLocks(accountID: UUID) {
        lockedResourcesByAccount.removeValue(forKey: accountID)
        lockSequenceByPeer.removeValue(forKey: accountID)
    }

    /// Returns a monotonic arrival tick. Captured synchronously at an inbound handler's entry (before any
    /// await) so `learnResourceLock` can reject out-of-order learns when interleaved per-event Tasks resume
    /// on the MainActor in a different order than the messages arrived.
    func nextLockSequence() -> UInt64 {
        defer { nextInboundLockSequence &+= 1 }
        return nextInboundLockSequence
    }

    /// Learns the peer's resource from an accepted live 1:1 inbound message (plaintext or OMEMO).
    /// A full `from` locks (re-locking when the resource differs; `FullJID` guarantees a non-empty resource);
    /// a bare `from` releases the lock (RFC 6121 §5.1: a message from the bare JID releases it). `sequence` is
    /// the inbound's arrival tick — an arrival-older learn (lower sequence) is dropped so it can't overwrite a
    /// newer lock.
    func learnResourceLock(from: JID, accountID: UUID, sequence: UInt64) {
        // A groupchat/MUC sender (room@conference/nick) must never move the 1:1 lock. Callers route room messages
        // elsewhere, and this guard, the groupchat-conversation check `shouldSkipRawMessage` uses, keeps it so for any
        // caller.
        let bareJID = from.bareJID
        if openConversations.contains(where: { $0.jid == bareJID && $0.type == .groupchat && $0.accountID == accountID }) { return }
        if let owning = lockSequenceByPeer[accountID]?[bareJID], sequence < owning { return }
        lockSequenceByPeer[accountID, default: [:]][bareJID] = sequence
        switch from {
        case let .full(fullJID):
            lockedResourcesByAccount[accountID, default: [:]][bareJID] = fullJID.resourcePart
        case .bare:
            clearLock(for: bareJID, accountID: accountID)
        }
    }

    /// RFC 6121 §5.1: releases the lock when the *locked* resource goes unavailable. Available presence does
    /// not move the lock; an unavailable presence from a non-locked resource is ignored.
    private func handlePresenceForResourceLock(from: JID, presence: XMPPPresence, accountID: UUID) {
        guard presence.presenceType == .unavailable, case let .full(fullJID) = from else { return }
        if lockedResourcesByAccount[accountID]?[fullJID.bareJID] == fullJID.resourcePart {
            clearLock(for: fullJID.bareJID, accountID: accountID)
        }
    }

    // MARK: - Public API

    public func loadConversations(for accountID: UUID) async throws {
        try await setConversations(store.fetchConversations(for: accountID), for: accountID)
    }

    /// Replaces one account's cached conversations and republishes the union. The single place
    /// a wholesale per-account fetch result lands so cross-account derived reads stay current.
    func setConversations(_ conversations: [Conversation], for accountID: UUID) {
        conversationsByAccount[accountID] = conversations
        rebuildOpenConversations()
    }

    /// Replaces a single conversation in its owning account's slot and republishes. Mutating only
    /// the union would be transient — the next rebuild from another slot resurrects the stale value.
    private func updateCachedConversation(_ conversation: Conversation) {
        guard let accountID = conversation.accountID,
              let index = conversationsByAccount[accountID]?.firstIndex(where: { $0.id == conversation.id }) else { return }
        conversationsByAccount[accountID]?[index] = conversation
        rebuildOpenConversations()
    }

    /// Drops a single conversation from its owning account's slot and republishes. The no-op
    /// guard keeps the union rebuild off the hot path when the id isn't cached (e.g. a destroyed
    /// room that was never open).
    private func removeCachedConversation(id: UUID, accountID: UUID) {
        guard conversationsByAccount[accountID]?.contains(where: { $0.id == id }) == true else { return }
        conversationsByAccount[accountID]?.removeAll { $0.id == id }
        rebuildOpenConversations()
    }

    /// Rebuilds the published `openConversations` as the union of every cached account slot, sorted
    /// most-recent-first to match the per-account `store.fetchConversations` order (a bare
    /// `Dictionary.values` union has no defined order, which would reshuffle the rooms list on every
    /// rebuild). `openConversations` stays a stored property so `@Observable` change-tracking and the
    /// ID-based single-element lookups keep working.
    private func rebuildOpenConversations() {
        openConversations = conversationsByAccount.values.flatMap(\.self)
            .sorted { lhs, rhs in
                let lhsDate = lhs.lastMessageDate ?? .distantPast
                let rhsDate = rhs.lastMessageDate ?? .distantPast
                if lhsDate != rhsDate { return lhsDate > rhsDate }
                // Deterministic tie-breakers so equal/nil dates (e.g. fresh, message-less
                // conversations) don't inherit the undefined `Dictionary.values` order and reshuffle.
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
    }

    public func sendMessage(to jid: BareJID, body: String, accountID: UUID, attachments: [Attachment] = []) async throws {
        try await sendMessage(
            body, toContactIn: findOrCreateConversation(for: jid, accountID: accountID), replyingTo: nil,
            accountID: accountID, attachments: attachments
        )
    }

    /// Sends `body` to the contact of the 1:1 `conversation`, as a reply to `quoted` when given.
    func sendMessage(
        _ body: String, toContactIn conversation: Conversation, replyingTo quoted: ChatMessage?, accountID: UUID,
        attachments: [Attachment] = [], messageID: UUID = UUID()
    ) async throws {
        guard let client = accountService?.connectedClient(for: accountID) else { throw ChatServiceError.notConnected(accountID) }
        guard let chatModule = await client.module(ofType: ChatModule.self) else { return }
        let jid = conversation.jid

        let filtered = await filterBody(body, direction: .outgoing, accountID: accountID, fallback: jid)
        let stanzaID = client.generateID()
        let trustedDeviceIDs = try await trustedDeviceIDsForSend(
            jid: jid, accountID: accountID, conversation: conversation
        )
        let reply = try quoted.map {
            try messageReply(quoting: $0, by: contactAuthor(of: $0, with: jid, accountID: accountID), inPlaintext: trustedDeviceIDs == nil)
        }
        let wireBody = reply?.body(replying: filtered.body) ?? filtered.body

        let message = ChatMessage(
            id: messageID, conversationID: conversation.id, stanzaID: stanzaID,
            fromJID: jid.description, body: wireBody, htmlBody: filtered.htmlBody,
            timestamp: Date(), isOutgoing: true, isDelivered: false, isEdited: false,
            type: "chat", replyToID: reply?.id, replyToJID: reply?.author.description, replyFallbackRange: reply?.fallbackRange,
            isEncrypted: trustedDeviceIDs != nil, attachments: attachments
        )
        try await storeAndSend(message, in: conversation, over: client, accountID: accountID) {
            try await dispatchSend(SendDispatchContext(
                jid: jid, body: wireBody, stanzaID: stanzaID,
                trustedDeviceIDs: trustedDeviceIDs, accountID: accountID,
                chatModule: chatModule, additionalElements: attachments.map(Self.oobElement) + (reply?.elements ?? [])
            ))
        }
    }

    /// Resolves encryption for a 1:1 send and converts fail-closed resolutions into typed throws.
    /// Returns trusted device IDs or nil for user-opted-out plaintext.
    func trustedDeviceIDsForSend(
        jid: BareJID, accountID: UUID, conversation: Conversation
    ) async throws -> [UInt32]? {
        try refuseWhilePlaintextRequested(in: conversation)
        let resolution = await resolveEncryption(
            jid: jid, accountID: accountID,
            conversationEncryptionEnabled: conversation.encryptionEnabled
        )
        switch resolution {
        case let .proceed(ids): return ids
        case .userDisabled: return nil
        case .noLocalDevicesForPeer: throw ChatServiceError.omemoNoLocalDevices(conversationJID: jid)
        case .noTrustedDevicesForPeer: throw ChatServiceError.omemoNoTrustedDevices(conversationJID: jid)
        case .deviceListUnavailable: throw ChatServiceError.omemoDeviceListUnavailable(conversationJID: jid)
        case .serviceUnavailable: throw ChatServiceError.omemoServiceUnavailable(conversationJID: jid)
        }
    }

    private struct SendDispatchContext {
        let jid: BareJID
        let body: String
        let stanzaID: String
        let trustedDeviceIDs: [UInt32]?
        let accountID: UUID
        let chatModule: ChatModule
        let additionalElements: [DuckoXMPP.XMLElement]
    }

    /// Sends a 1:1 stanza, encrypted when `trustedDeviceIDs` is non-nil. `trustedDeviceIDsForSend` returns nil only for
    /// an intentional `.userDisabled`, so an unwired service fails the send rather than downgrading it to plaintext.
    private func dispatchSend(_ context: SendDispatchContext) async throws {
        let recipient = recipientJID(for: context.jid, accountID: context.accountID)
        let attachesChatState = sendsChatStates(to: .contact(context.jid), accountID: context.accountID)
        guard let trustedDeviceIDs = context.trustedDeviceIDs else {
            try await context.chatModule.sendMessage(
                to: recipient, body: context.body, id: context.stanzaID,
                requestReceipt: true, markable: true,
                includeChatState: attachesChatState,
                additionalElements: context.additionalElements
            )
            didSendContentMessage(to: .contact(context.jid), carryingChatState: attachesChatState, accountID: context.accountID)
            return
        }
        try await sendEncrypted(
            Self.envelopeContent(
                body: context.body, context.additionalElements, requestsReceipt: true, isMarkable: true, carriesChatState: attachesChatState
            ),
            to: (context.jid, trustedDeviceIDs), id: context.stanzaID, over: context.chatModule, accountID: context.accountID
        )
        didSendContentMessage(to: .contact(context.jid), carryingChatState: attachesChatState, accountID: context.accountID)
    }

    /// XEP-0066: the element that lets other clients render the message as a file attachment.
    nonisolated static func oobElement(for attachment: Attachment) -> DuckoXMPP.XMLElement {
        var oobX = DuckoXMPP.XMLElement(name: "x", namespace: XMPPNamespaces.oob)
        oobX.setChildText(named: "url", to: attachment.url)
        return oobX
    }

    public func selectConversation(_ id: UUID?, accountID: UUID? = nil) async {
        let previousID = activeConversationID
        activeConversationID = id
        guard let id else {
            messages = []
            return
        }
        let loaded = await loadMessages(for: id)
        // A later selection, or the chat going out of view, took over during the load. It owns `messages` now, and
        // this one must not mark a chat read that nobody is looking at any more.
        guard activeConversationID == id else { return }
        messages = loaded
        // Only bump when the active conversation actually changed: re-selecting
        // the same conversation is a no-op for observers, and the unconditional
        // bump triggered a redundant `windowState.refreshMessages()` round-trip.
        if previousID != id {
            bumpRevision(for: id)
        }
        try? await store.markConversationRead(id)
        if let accountID {
            await republishConversations(for: accountID)
            await sendDisplayedMarkerForLatest(conversationID: id, accountID: accountID)
        }
    }

    public func openConversation(for jid: BareJID, accountID: UUID) async throws -> Conversation {
        let conversation = try await findOrCreateConversation(for: jid, accountID: accountID)
        try await setConversations(store.fetchConversations(for: accountID), for: accountID)
        return conversation
    }

    public func openConversation(jidString: String, accountID: UUID) async throws -> Conversation {
        guard let jid = BareJID.parse(jidString) else {
            throw ChatServiceError.invalidJID(jidString)
        }
        return try await openConversation(for: jid, accountID: accountID)
    }

    /// The user's own switch. Switching it off also keeps a contact's encrypted message from switching it back on, and
    /// answers a contact's request for unencrypted messages. Switching it on drops that request.
    public func setEncryptionEnabled(_ enabled: Bool, for conversationID: UUID, accountID: UUID) async throws {
        try await mutateConversation(conversationID, accountID: accountID) {
            $0.encryptionEnabled = enabled
            $0.encryptionOptedOut = !enabled
            if enabled {
                $0.plaintextRequest = nil
            } else {
                $0.plaintextRequest?.isConfirmed = true
            }
        }
    }

    /// Changes a stored conversation and publishes the result. `mutate` runs on the row as it is stored, so a change
    /// made here never writes back fields that a message arriving at the same moment has just updated.
    func mutateConversation(
        _ conversationID: UUID,
        accountID: UUID,
        _ mutate: @Sendable (inout Conversation) -> Void
    ) async throws {
        try await store.updateConversation(conversationID, mutate)
        try await setConversations(store.fetchConversations(for: accountID), for: accountID)
    }

    /// Switches a 1:1 chat's encryption on because the contact sent an encrypted message, so the reply is not sent in
    /// the clear. Leaves a note in the timeline saying so, and does nothing once the user has switched it off or while
    /// the contact's request for unencrypted messages is held.
    func enableEncryptionForContact(in conversation: Conversation, accountID: UUID) async {
        let conversationID = conversation.id
        // Catch-up loads the account's conversations only once its whole archive is read, so a chat it found or made
        // may not be loaded yet. The passed copy then stands in.
        let conversation = current(conversation)
        // Each event runs in its own task, so the messages of a burst can all get here before the first one's switch is
        // stored. Only the first goes on: the rest would each leave a note of their own.
        guard conversation.isDirectChat, !conversation.encryptionEnabled, !conversation.encryptionOptedOut, conversation.plaintextRequest == nil,
              encryptionSwitchesInFlight.insert(conversationID).inserted else { return }
        defer { encryptionSwitchesInFlight.remove(conversationID) }
        do {
            // Decided again on the row as it is stored: the copy above can be older than a switch-off the user made a
            // moment ago, and that one holds.
            let stored = try await store.updateConversation(conversationID) {
                guard !$0.encryptionEnabled, !$0.encryptionOptedOut, $0.plaintextRequest == nil else { return }
                $0.encryptionEnabled = true
            }
            try await setConversations(store.fetchConversations(for: accountID), for: accountID)
            guard let stored, stored.encryptionEnabled, !stored.encryptionOptedOut else { return }
        } catch {
            log.warning("Could not switch encryption on after an encrypted message")
            log.debug("Could not switch encryption on after an encrypted message: \(error)")
            return
        }
        do {
            try await transcripts.appendNote(TimelineNote(conversationID: conversationID, kind: .encryptionEnabledByContact))
        } catch {
            log.warning("Could not note that encryption was switched on")
            log.debug("Could not note that encryption was switched on: \(error)")
        }
        bumpRevision(for: conversationID)
    }

    // MARK: - Typing

    /// A contact who goes offline while typing sends no further chat state, so their typing indicator would stay on
    /// until this account disconnects. Called only once the contact's last session has gone. Chat-state events carry
    /// only the bare JID, so clearing when an earlier session leaves could hide a session that is still typing and
    /// will not send `composing` again.
    func contactWentOffline(_ jid: BareJID, accountID: UUID) {
        typingStates[accountID]?[jid] = nil
    }

    public func isPartnerTyping(jidString: String, accountID: UUID?) -> Bool {
        guard let accountID, let jid = BareJID.parse(jidString) else { return false }
        return typingStates[accountID]?[jid] == .composing
    }

    /// Unread messages in the account's 1:1 chat with `jidString`. A private chat with a room occupant is its own
    /// conversation and does not count.
    public func unreadCount(jidString: String, accountID: UUID?) -> Int {
        directChat(jidString: jidString, accountID: accountID)?.unreadCount ?? 0
    }

    /// Whether the account's 1:1 chat with `jidString` is muted. A contact the user never chatted with is not.
    public func isMuted(jidString: String, accountID: UUID?) -> Bool {
        directChat(jidString: jidString, accountID: accountID)?.isMuted ?? false
    }

    private func directChat(jidString: String, accountID: UUID?) -> Conversation? {
        guard let accountID, let jid = BareJID.parse(jidString) else { return nil }
        return openConversations.directChat(with: jid, accountID: accountID)
    }

    // MARK: - Markers

    public func sendDisplayedMarker(
        to jid: BareJID,
        messageStanzaID: String,
        accountID: UUID,
        messageType: DuckoXMPP.XMPPMessage.MessageType = .chat
    ) async throws {
        guard ChatPreferences.shared.enableDisplayedMarkers else { return }
        guard let client = accountService?.connectedClient(for: accountID) else { throw ChatServiceError.notConnected(accountID) }
        guard let module = await client.module(ofType: ReceiptsModule.self) else { return }
        // Resolve the locked full JID only for 1:1 chat markers; groupchat markers stay addressed to the room.
        let recipient: JID = messageType == .chat ? recipientJID(for: jid, accountID: accountID) : .bare(jid)
        try await module.sendDisplayedMarker(to: recipient, messageID: messageStanzaID, messageType: messageType)
    }

    // MARK: - Private: Displayed Markers

    private func sendDisplayedMarkerForLatest(conversationID: UUID, accountID: UUID) async {
        guard let conversation = openConversations.first(where: { $0.id == conversationID }) else { return }

        // `messages` holds whichever conversation was selected last, which is another one by now when a later
        // selection overtook this one.
        let received = messages.filter { $0.conversationID == conversationID && !$0.isOutgoing }
        switch conversation.type {
        case .chat:
            guard let message = received.last(where: { $0.stanzaID != nil }) else { return }
            await sendDisplayedMarkerIfNeeded(for: message, in: conversation, accountID: accountID)
        case .groupchat:
            guard let message = received.last(where: { $0.serverID != nil }) else { return }
            await sendDisplayedMarkerIfNeeded(for: message, in: conversation, accountID: accountID)
        }
    }

    private func sendDisplayedMarkerIfNeeded(for message: ChatMessage, in conversation: Conversation, accountID: UUID) async {
        let markedID: String
        let messageType: XMPPMessage.MessageType
        switch conversation.type {
        case .chat:
            guard let stanzaID = message.stanzaID else { return }
            (markedID, messageType) = (stanzaID, .chat)
        case .groupchat:
            guard let serverID = message.serverID,
                  let client = accountService?.connectedClient(for: accountID),
                  let mucModule = await client.module(ofType: MUCModule.self),
                  mucModule.nickname(in: conversation.jid) != nil else { return }
            (markedID, messageType) = (serverID, .groupchat)
        }
        // A marker says the chat is being looked at, which is decided here, once, after every wait that takes real time.
        // Remembered by the message itself, not by the id the marker names: another client can use that id again for
        // a later message. And remembered before the send, so a second look during it does not send the marker twice.
        guard ChatPreferences.shared.enableDisplayedMarkers, activeConversationID == conversation.id,
              lastDisplayedMarkerSent[conversation.id] != message.id else { return }
        lastDisplayedMarkerSent[conversation.id] = message.id
        do {
            try await sendDisplayedMarker(to: conversation.jid, messageStanzaID: markedID, accountID: accountID, messageType: messageType)
        } catch {
            if lastDisplayedMarkerSent[conversation.id] == message.id {
                lastDisplayedMarkerSent[conversation.id] = nil
            }
        }
    }

    // MARK: - MUC

    public func joinRoom(jid: BareJID, nickname: String, password: String? = nil, accountID: UUID) async throws {
        try await roomService.joinRoom(jid: jid, nickname: nickname, password: password, accountID: accountID)
    }

    /// Joins `jid` and awaits the room's answer. That is the `.roomJoined` self-presence echo, or the user's own
    /// `.roomOccupantNickChanged` for a room the user is in under another nickname. A room the user is in under that
    /// nickname returns at once. Notifier registers BEFORE join is sent so the answer cannot race ahead.
    /// Throws `.roomJoinRefused` when the room refuses the join and `.timeout` if no answer arrives within `timeout`. It
    /// rethrows `joinRoom` errors after cleanup. A Leave handled during the wait ends it without an error. Unless
    /// `roomJoinsAreVisits`, the room is joined again on later connects, unless a withdrawal handled since the join
    /// started turned that off.
    public func joinRoomAwaitingEcho(
        jid: BareJID,
        nickname: String,
        password: String? = nil,
        accountID: UUID,
        timeout: Duration = .seconds(5)
    ) async throws {
        try await roomService.joinRoomAwaitingEcho(jid: jid, nickname: nickname, password: password, accountID: accountID, timeout: timeout)
    }

    /// String overload of `joinRoomAwaitingEcho(jid:…)`. Throws `.invalidJID` on parse failure.
    public func joinRoomAwaitingEcho(
        jidString: String,
        nickname: String,
        password: String? = nil,
        accountID: UUID,
        timeout: Duration = .seconds(5)
    ) async throws {
        try await roomService.joinRoomAwaitingEcho(jidString: jidString, nickname: nickname, password: password, accountID: accountID, timeout: timeout)
    }

    /// Atomically registers a one-shot notifier for the room's next answer to a join matching `(accountID, jid)`: a
    /// `.roomJoined`, or the user's own `.roomOccupantNickChanged`. Synchronous + MainActor so registration lands BEFORE any
    /// await — the answer cannot race ahead.
    func registerRoomJoinNotifier(jid: BareJID, accountID: UUID) -> (id: UUID, stream: AsyncStream<Void>) {
        roomService.registerRoomJoinNotifier(jid: jid, accountID: accountID)
    }

    /// Identity-aware cleanup; no-ops when the slot now holds a different id. Idempotent.
    func clearRoomJoinNotifier(jid: BareJID, accountID: UUID, id: UUID) {
        roomService.clearRoomJoinNotifier(jid: jid, accountID: accountID, id: id)
    }

    /// Returns `true` only on stream yield; timeout / no-yield → `false`.
    func awaitRoomJoinedEcho(stream: AsyncStream<Void>, timeout: Duration) async -> Bool {
        await roomService.awaitRoomJoinedEcho(stream: stream, timeout: timeout)
    }

    /// With `forget`, the room is not joined again on later connects. Without it, whether the room is rejoined stays
    /// as it was.
    public func leaveRoom(jid: BareJID, accountID: UUID, forget: Bool = true) async throws {
        try await roomService.leaveRoom(jid: jid, accountID: accountID, forget: forget)
    }

    func rejoinRooms(accountID: UUID, excluding skipped: Set<BareJID>) async {
        await roomService.rejoinRooms(accountID: accountID, excluding: skipped)
    }

    public func sendGroupMessage(to room: BareJID, body: String, accountID: UUID, attachments: [Attachment] = []) async throws {
        try await sendGroupMessage(
            body, inRoom: findOrCreateGroupConversation(for: room, listing: .createUnlisted, accountID: accountID), replyingTo: nil,
            accountID: accountID, attachments: attachments
        )
    }

    /// Sends `body` to the room `conversation`, as a reply to `quoted` when given.
    func sendGroupMessage(
        _ body: String, inRoom conversation: Conversation, replyingTo quoted: ChatMessage?, accountID: UUID,
        attachments: [Attachment] = [], messageID: UUID = UUID()
    ) async throws {
        guard let client = accountService?.connectedClient(for: accountID) else { throw ChatServiceError.notConnected(accountID) }
        guard let mucModule = await client.module(ofType: MUCModule.self) else { return }
        let room = conversation.jid

        var reply: MessageReply?
        if let quoted {
            reply = try await messageReply(
                quoting: quoted, by: roomAuthor(of: quoted, in: room, accountID: accountID), inPlaintext: !conversation.encryptionEnabled
            )
        }
        let filtered = await filterBody(body, direction: .outgoing, accountID: accountID, fallback: room)
        let wireBody = reply?.body(replying: filtered.body) ?? filtered.body

        let stanzaID = client.generateID()
        // Resolve encryption before persisting so a "no trusted devices" throw leaves nothing persisted
        // (mirrors 1:1).
        let prepared = try await prepareGroupMessage(
            room: room, body: wireBody, conversation: conversation,
            additionalElements: attachments.map(Self.oobElement) + (reply?.elements ?? [])
        )
        // The room may have put the user out while the message was prepared, or while its file uploaded.
        try requireJoined(room, accountID: accountID)

        let message = ChatMessage(
            id: messageID,
            conversationID: conversation.id,
            stanzaID: stanzaID,
            fromJID: room.description,
            body: wireBody,
            htmlBody: filtered.htmlBody,
            timestamp: Date(),
            isOutgoing: true,
            isDelivered: false,
            isEdited: false,
            type: "groupchat",
            replyToID: reply?.id,
            replyToJID: reply?.author.description,
            replyFallbackRange: reply?.fallbackRange,
            isEncrypted: prepared.isEncrypted,
            attachments: attachments
        )
        try await storeAndSend(message, in: conversation, over: client, accountID: accountID) {
            try await sendPreparedGroupMessage(prepared, room: room, stanzaID: stanzaID, mucModule: mucModule)
        }
        didSendContentMessage(to: .room(room), carryingChatState: false, accountID: accountID)
    }

    public func joinRoom(jidString: String, nickname: String, password: String? = nil, accountID: UUID) async throws {
        try await roomService.joinRoom(jidString: jidString, nickname: nickname, password: password, accountID: accountID)
    }

    public func leaveRoom(jidString: String, accountID: UUID, forget: Bool = true) async throws {
        try await roomService.leaveRoom(jidString: jidString, accountID: accountID, forget: forget)
    }

    public func sendGroupMessage(toJIDString jidString: String, body: String, accountID: UUID) async throws {
        guard let jid = BareJID.parse(jidString) else {
            throw ChatServiceError.invalidJID(jidString)
        }
        try await sendGroupMessage(to: jid, body: body, accountID: accountID)
    }

    public func openMUCPMConversation(roomJIDString: String, nickname: String, accountID: UUID) async throws -> Conversation {
        guard let roomJID = BareJID.parse(roomJIDString) else {
            throw ChatServiceError.invalidJID(roomJIDString)
        }
        guard let nickname = FullJID.normalizeResourcePart(nickname) else { throw ChatServiceError.invalidJID(nickname) }
        let conversation = try await findOrCreateMUCPMConversation(for: roomJID, nickname: nickname, accountID: accountID)
        try await setConversations(store.fetchConversations(for: accountID), for: accountID)
        return conversation
    }

    private func roomMemberJIDs(roomJIDString: String, accountID: UUID) async throws -> [BareJID] {
        try await roomService.roomMemberJIDs(roomJIDString: roomJIDString, accountID: accountID)
    }

    // MARK: - MUC Bridge

    public func participantGroups(forRoomJIDString jidString: String, accountID: UUID) -> [RoomParticipantGroup] {
        roomService.participantGroups(forRoomJIDString: jidString, accountID: accountID)
    }

    public func participantCount(forRoomJIDString jidString: String, accountID: UUID) -> Int {
        roomService.participantCount(forRoomJIDString: jidString, accountID: accountID)
    }

    public func participants(forRoomJIDString jidString: String, accountID: UUID) -> [RoomParticipant] {
        roomService.participants(forRoomJIDString: jidString, accountID: accountID)
    }

    /// Active room flags for the room under `accountID`, or an empty set when none are known.
    public func roomFlags(forRoomJIDString jidString: String, accountID: UUID) -> Set<RoomFlag> {
        roomService.roomFlags(forRoomJIDString: jidString, accountID: accountID)
    }

    /// Whether the user is in the room, joining it, or out of it and why, while its account is connected. Nil while the
    /// account is not connected, when no membership is known.
    public func roomMembership(forRoomJIDString jidString: String, accountID: UUID) -> RoomMembership? {
        guard case .connected = accountService?.connectionStates[accountID] else { return nil }
        return roomService.membership(forRoomJIDString: jidString, accountID: accountID)
    }

    /// Whether this process's room joins are visits, as one-shot CLI commands make them: a visit neither lists the room
    /// nor changes how it is joined again, and is not remembered for later connects.
    public var roomJoinsAreVisits: Bool {
        get { roomService.roomJoinsAreVisits }
        set { roomService.roomJoinsAreVisits = newValue }
    }

    /// Domain parts of every room `accountID` currently occupies. Used by
    /// `DuckoCLI.handleSendCommand` to distinguish "unjoined-room" hints from
    /// 1:1 sends.
    public func knownRoomDomains(accountID: UUID) -> Set<String> {
        roomService.knownRoomDomains(accountID: accountID)
    }

    public func discoverMUCService(accountID: UUID) async -> String? {
        await roomService.discoverMUCService(accountID: accountID)
    }

    public func discoverRooms(on service: String, accountID: UUID) async throws -> [DiscoveredRoom] {
        try await roomService.discoverRooms(on: service, accountID: accountID)
    }

    /// Searches for public channels via XEP-0433 Extended Channel Search.
    public func searchChannels(
        keyword: String,
        accountID: UUID,
        after: String? = nil
    ) async throws -> ChannelSearchResult {
        try await roomService.searchChannels(keyword: keyword, accountID: accountID, after: after)
    }

    public func setRoomSubject(jidString: String, subject: String, accountID: UUID) async throws {
        try await roomService.setRoomSubject(jidString: jidString, subject: subject, accountID: accountID)
    }

    public func inviteUser(jidString: String, toRoomJIDString roomJIDString: String, reason: String?, password: String? = nil, accountID: UUID) async throws {
        try await roomService.inviteUser(jidString: jidString, toRoomJIDString: roomJIDString, reason: reason, password: password, accountID: accountID)
    }

    public func kickOccupant(nickname: String, fromRoomJIDString roomJIDString: String, reason: String?, accountID: UUID) async throws {
        try await roomService.kickOccupant(nickname: nickname, fromRoomJIDString: roomJIDString, reason: reason, accountID: accountID)
    }

    public func banUser(jidString: String, fromRoomJIDString roomJIDString: String, reason: String?, accountID: UUID) async throws {
        try await roomService.banUser(jidString: jidString, fromRoomJIDString: roomJIDString, reason: reason, accountID: accountID)
    }

    public func grantVoice(nickname: String, inRoomJIDString roomJIDString: String, accountID: UUID) async throws {
        try await roomService.grantVoice(nickname: nickname, inRoomJIDString: roomJIDString, accountID: accountID)
    }

    public func revokeVoice(nickname: String, inRoomJIDString roomJIDString: String, accountID: UUID) async throws {
        try await roomService.revokeVoice(nickname: nickname, inRoomJIDString: roomJIDString, accountID: accountID)
    }

    public func changeRoomNickname(jidString: String, newNickname: String, accountID: UUID) async throws {
        try await roomService.changeRoomNickname(jidString: jidString, newNickname: newNickname, accountID: accountID)
    }

    public func getRoomConfig(jidString: String, accountID: UUID) async throws -> DataFormInfo {
        try await roomService.getRoomConfig(jidString: jidString, accountID: accountID)
    }

    public func submitRoomConfig(jidString: String, fields: [RoomConfigField], accountID: UUID) async throws {
        try await roomService.submitRoomConfig(jidString: jidString, fields: fields, accountID: accountID)
    }

    public func getAffiliationList(
        affiliation: RoomAffiliation,
        inRoomJIDString roomJIDString: String,
        accountID: UUID
    ) async throws -> [RoomAffiliationItem] {
        try await roomService.getAffiliationList(affiliation: affiliation, inRoomJIDString: roomJIDString, accountID: accountID)
    }

    public func setAffiliation(
        jidString: String,
        inRoomJIDString roomJIDString: String,
        to affiliation: RoomAffiliation,
        reason: String? = nil,
        accountID: UUID
    ) async throws {
        try await roomService.setAffiliation(jidString: jidString, inRoomJIDString: roomJIDString, to: affiliation, reason: reason, accountID: accountID)
    }

    public func destroyRoom(jid: BareJID, reason: String? = nil, accountID: UUID) async throws {
        try await roomService.destroyRoom(jid: jid, reason: reason, accountID: accountID)
    }

    public func destroyRoom(jidString: String, reason: String? = nil, accountID: UUID) async throws {
        try await roomService.destroyRoom(jidString: jidString, reason: reason, accountID: accountID)
    }

    public func acceptInvite(_ invite: PendingRoomInvite, nickname: String, accountID: UUID) async throws {
        try await roomService.acceptInvite(invite, nickname: nickname, accountID: accountID)
    }

    public func declineInvite(_ invite: PendingRoomInvite, reason: String? = nil, accountID: UUID) async throws {
        try await roomService.declineInvite(invite, reason: reason, accountID: accountID)
    }

    public enum ChatServiceError: Error, LocalizedError {
        case invalidJID(String)
        case notConnected(UUID)
        case encryptionFailed(String)
        case notOutgoingMessage
        /// A room message the room has not echoed yet has no stanza-id to retract it or reply to it by.
        case unconfirmedRoomMessage
        /// A message that arrived without an id cannot be replied to.
        case unidentifiedMessage
        /// Only a room's messages are moderated.
        case notRoom
        /// The conversation a message is sent in is not one of the account's.
        case conversationNotInAccount
        /// The message replied to, corrected or retracted is not in the conversation it is sent in.
        case messageNotInConversation
        /// The message to correct has been retracted since.
        case messageRetracted
        /// An earlier correction of the message is still being sent.
        case correctionInFlight
        case timeout
        /// The archive cannot be read until its features, and in a room the user's own occupant id, are known.
        case archiveNotReady
        /// The archive answered with a page it marks unstable (XEP-0313), whose entries may still change, so none was
        /// stored.
        case unstableArchive
        /// Conversation has encryption enabled but the peer's device list holds no devices: the peer has no OMEMO, or
        /// lists none. Surfaced to the UI so the composer text is retained instead of silently downgrading to
        /// plaintext.
        case omemoNoLocalDevices(conversationJID: BareJID)
        /// Conversation has encryption enabled and the peer lists devices, but none of them is trusted.
        case omemoNoTrustedDevices(conversationJID: BareJID)
        /// Encryption enabled but the device list of the peer, or of one room member, could not be read.
        case omemoDeviceListUnavailable(conversationJID: BareJID)
        /// Encryption enabled but OMEMO service unavailable (not connected, module rebuild in progress).
        /// Thrown from both 1:1 and group send paths; the parameter is `conversationJID` (peer or room).
        case omemoServiceUnavailable(conversationJID: BareJID)
        /// Group conversation has encryption enabled but every occupant
        /// resolves to `omemoNoLocalDevices` or `omemoNoTrustedDevices`.
        case omemoNoTrustedDevicesInRoom(roomJID: BareJID, untrustedJIDs: [BareJID])
        /// Room encryption enabled, but the room is not known to show its members' real addresses (XEP-0384).
        case omemoRoomNotNonAnonymous(roomJID: BareJID)
        /// Room encryption enabled, but the room's owner, admin or member list could not be read.
        case roomMemberListUnavailable(roomJID: BareJID)
        /// Encryption enabled, but `requester` asked for unencrypted messages (XEP-0384 §5.7) and the user has not
        /// switched encryption off since.
        case plaintextRequested(requester: String, reason: String?)
        case roomJoinRefused(BareJID, RoomJoinRefusal)
        /// The room refused a nickname change because someone else uses or has reserved the nickname.
        case nicknameInUse(BareJID)
        /// A room action found the room's join still unanswered, or the account's bookmarks unsettled within its wait.
        case roomBusy(BareJID)
        /// The user is not in the room, which takes no messages from them.
        case notInRoom(BareJID)

        public var errorDescription: String? {
            switch self {
            case let .invalidJID(string): "Invalid JID: \(string)"
            case .notConnected: notConnectedDescription
            case let .encryptionFailed(reason): "Encryption failed: \(reason)"
            case .notOutgoingMessage: "Cannot correct a message that was not sent by you"
            case .unconfirmedRoomMessage: "The room has not confirmed this message yet"
            case .unidentifiedMessage: "This message has no id to reply to"
            case .notRoom: "Only a room's messages can be removed by a moderator"
            case .conversationNotInAccount: "This chat does not belong to the account"
            case .messageNotInConversation: "The message is not in this chat"
            case .messageRetracted: "The message has been retracted"
            case .correctionInFlight: "An earlier edit of this message is still being sent"
            case .timeout: "The room did not confirm the join in time"
            case .archiveNotReady: "The archive isn't ready to read yet. Try again shortly."
            case .unstableArchive: "The server's archive is still settling. Try again shortly."
            case .omemoNoLocalDevices:
                "Cannot send: the contact has no OMEMO devices on their device list. They may not have OMEMO set up."
            case .omemoNoTrustedDevices:
                "Cannot send: no trusted devices for this contact. Verify a device fingerprint first."
            case .omemoDeviceListUnavailable:
                "Cannot send: the list of devices to encrypt for could not be read. Try again shortly."
            case .omemoServiceUnavailable:
                "Cannot send: encryption service unavailable. Try reconnecting."
            case .omemoNoTrustedDevicesInRoom:
                "Cannot send: room has no occupants with trusted devices."
            case .omemoRoomNotNonAnonymous:
                "Cannot send: the room hides its members' addresses, so the message cannot be encrypted for them."
            case .roomMemberListUnavailable:
                "Cannot send: the room doesn't let you see its members, so the message cannot be encrypted for all of them."
            case let .plaintextRequested(requester, reason):
                "Cannot send: \(PlaintextRequest.summary(requester: requester, reason: reason)). Switch encryption off to send unencrypted."
            case let .roomJoinRefused(_, refusal): refusal.displayText
            case .nicknameInUse: "That nickname is taken in this room."
            case .roomBusy: "The room is still being joined, or its bookmarks are loading. Try again in a moment."
            case .notInRoom: "You are not in the room, so the message was not sent."
            }
        }
    }

    // MARK: - Event Handling

    func handleEvent(_ event: XMPPEvent, accountID: UUID) async {
        switch event {
        case let .messageReceived(xmppMessage):
            await handleMessageReceived(xmppMessage, accountID: accountID)
        case let .messageCarbonReceived(forwarded): await handleCarbon(forwarded, accountID: accountID, isOutgoing: false)
        case let .messageCarbonSent(forwarded): await handleCarbon(forwarded, accountID: accountID, isOutgoing: true)
        case let .deliveryReceiptReceived(messageID, from):
            await handleDeliveryReceipt(messageID: messageID, from: from, accountID: accountID)
        case let .chatMarkerReceived(messageID, markerType, from):
            await handleChatMarker(messageID: messageID, type: markerType, from: from, accountID: accountID)
        case let .chatStateChanged(from, chatState, type):
            handleChatStateChanged(from: from, state: chatState, messageType: type, accountID: accountID)
        case let .messageCorrected(id, body, range, from, type, author):
            await handleMessageCorrected(originalID: id, newBody: body, replyFallbackRange: range, by: AmendmentSender(from: from, roomAuthor: author), messageType: type, accountID: accountID)
        case let .messageRetracted(id, from, type, author): await handleMessageRetracted(originalID: id, by: AmendmentSender(from: from, roomAuthor: author), messageType: type, accountID: accountID)
        case let .messageModerated(id, _, room, _): await handleMessageModerated(originalID: id, room: room, accountID: accountID)
        case let .messageError(id, from, error): await handleMessageError(messageID: id, errorText: error.displayText, from: from, accountID: accountID)
        case let .rosterUpdated(update):
            if update.isInitialResponse { startCatchUp { await $0.syncRecentHistory(accountID: accountID) } }
        case let .presenceUpdated(from, presence):
            handlePresenceForResourceLock(from: from, presence: presence, accountID: accountID)
        case let .roomJoined(room, occupancy, created): await handleRoomJoined(room, occupancy: occupancy, isNewlyCreated: created, accountID: accountID)
        case let .roomOccupantJoined(room, occupant), let .roomOccupantUpdated(room, occupant): roomService.upsertRoomOccupant(room: room, occupant: occupant, accountID: accountID)
        case let .roomOccupantLeft(room, occupant, reason, isSelf):
            await roomService.handleRoomOccupantLeft(room: room, occupant: occupant, reason: reason, isSelf: isSelf, accountID: accountID)
        case let .roomOccupantNickChanged(room, old, occupant, isSelf):
            roomService.handleRoomOccupantNickChanged(room: room, oldNickname: old, occupant: occupant, isSelf: isSelf, accountID: accountID)
        case let .roomSubjectChanged(room, subject, _): await handleRoomSubjectChanged(room: room, subject: subject, accountID: accountID)
        case let .roomInviteReceived(invite): roomService.handleRoomInviteReceived(invite, accountID: accountID)
        case let .roomMessageReceived(message, author): await handleRoomMessageReceived(message, author: author, accountID: accountID)
        case let .mucPrivateMessageReceived(message, author): await handleMUCPrivateMessageReceived(message, author: author, accountID: accountID)
        case let .roomDestroyed(room, _, _): await handleRoomDestroyed(room: room, accountID: accountID)
        case let .mucSelfPingFailed(room, reason): await roomService.handleMUCSelfPingFailed(room: room, reason: reason, accountID: accountID)
        case let .roomJoinRefused(room, nickname, error): await roomService.handleRoomJoinRefused(room: room, nickname: nickname, error: error, accountID: accountID)
        case .connected: roomService.clearPendingLeaves(accountID: accountID)
        case .streamResumed: roomService.handleStreamResumed(accountID: accountID)
        case let .disconnected(reason): handleMUCDisconnect(reason: reason, accountID: accountID)
        case .authenticationFailed, .plainSignInRefused,
             .presenceReceived, .iqReceived,
             .presenceSubscriptionRequest, .presenceSubscriptionApproved, .presenceSubscriptionRevoked,
             .archivedMessagesLoaded, .messageAcknowledged,
             .pepItemsPublished, .pepItemsRetracted,
             .vcardAvatarHashReceived,
             .jingleFileTransferReceived, .jingleFileTransferCompleted,
             .jingleFileTransferFailed, .jingleFileTransferProgress,
             .jingleChecksumReceived,
             .blockListLoaded, .contactBlocked, .contactUnblocked,
             .omemoDeviceListReceived, .omemoEncryptedMessageReceived, .omemoSessionEstablished, .omemoSessionAdvanced, .omemoRecipientsPartial, .omemoSetupChanged,
             .oobIQOfferReceived:
            break
        }
    }

    /// Clears the blip-safe live state (locks/typing/rooms) on every disconnect, scoped to the disconnecting
    /// account so a global `removeAll` can't erase other still-connected accounts' rooms. Drops pending invites
    /// and pending leaves only on intentional `.requested` teardown; a `streamError`/`connectionLost`/`redirect`
    /// blip preserves them.
    private func handleMUCDisconnect(reason: DisconnectReason, accountID: UUID) {
        if case .requested = reason {
            purgeAccount(accountID)
        } else {
            clearLiveChatState(for: accountID)
        }
    }

    // MARK: - Private: Event Handlers

    private func handleDeliveryReceipt(messageID: String, from: JID, accountID: UUID) async {
        guard let conversationID = await conversation(forSender: from, accountID: accountID)?.id,
              await amendSentMessage(stanzaID: messageID, in: conversationID, { TranscriptAmendment(action: .delivery, targetMessageID: $0) })
        else { return }
        await messagesChanged(in: conversationID)
    }

    /// Amends the message this account sent under `stanzaID`. Returns `false`, having written nothing, when it sent
    /// none.
    private func amendSentMessage(stanzaID: String, in conversationID: UUID, _ amendment: (UUID) -> TranscriptAmendment) async -> Bool {
        let recent = await (try? transcripts.fetchMessages(for: conversationID, before: nil, limit: Self.sentLookback)) ?? []
        guard let message = await sentMessage(stanzaID: stanzaID, among: recent, in: conversationID) else { return false }
        try? await transcripts.appendAmendment(amendment(message.id), conversationID: conversationID)
        return true
    }

    /// The message this account sent under `stanzaID`: the newest such among `recent`, else the newest in the whole
    /// transcript. Only sent messages match, since every client numbers its own stanzas and a received message can
    /// carry the same stanza id.
    private func sentMessage(stanzaID: String, among recent: [ChatMessage], in conversationID: UUID) async -> ChatMessage? {
        if let message = recent.first(where: { $0.isOutgoing && $0.stanzaID == stanzaID }) { return message }
        let older = try? await transcripts.findMessages(stanzaID: stanzaID, conversationID: conversationID)
        return older?.filter(\.isOutgoing).max { $0.timestamp < $1.timestamp }
    }

    private func handleChatMarker(messageID: String, type: ChatMarkerType, from: JID, accountID: UUID) async {
        guard type == .displayed, let conversation = await conversation(forSender: from, accountID: accountID) else { return }
        if conversation.isDirectChat {
            guard await markDisplayed(upTo: messageID, in: conversation.id) else { return }
        } else {
            // In a room, one occupant's marker says nothing about the others, so it counts as a delivery there, and so
            // it does in a private chat with one of the room's occupants.
            try? await transcripts.appendAmendment(
                TranscriptAmendment(action: .delivery, targetStanzaID: messageID),
                conversationID: conversation.id
            )
        }
        await messagesChanged(in: conversation.id)
    }

    /// How many of a chat's newest messages, received ones included, a sent message is looked up in, and a displayed
    /// marker is carried back through.
    static let sentLookback = 200

    /// Marks the sent message a displayed marker names as read, and the ones sent before it: a marker covers every
    /// message up to the one it names (XEP-0333). One before it that may be lost is left out, since a later message's
    /// marker does not prove that it arrived. So is a retracted one without proof that it arrived, since a message whose
    /// send failed is stored as retracted too. Messages already read are left alone, which makes a repeated marker a
    /// no-op. Beyond the lookback, only the named message is marked and the rest keep the mark they have. Returns whether
    /// any message was marked.
    private func markDisplayed(upTo stanzaID: String, in conversationID: UUID) async -> Bool {
        guard let recent = try? await transcripts.fetchMessages(for: conversationID, before: nil, limit: Self.sentLookback),
              let named = await sentMessage(stanzaID: stanzaID, among: recent, in: conversationID) else { return false }
        // Newest first, so the messages sent before the named one follow it.
        let covered = recent.firstIndex { $0.id == named.id }.map { Array(recent[$0...]) } ?? [named]
        // A marker speaks only for messages the contact received: one that failed, and a directly sent file, which has
        // no stanza, keep their own outcome. A read message does not end the walk, since an older one can turn up
        // behind it later, when the archive delivers what another of the user's devices sent.
        let unread = covered.filter {
            $0.isOutgoing && $0.stanzaID != nil && $0.errorText == nil && !$0.isDisplayed
                && ($0.id == named.id || $0.deliveryState != nil || (!$0.awaitsAcknowledgement && !$0.isRetracted))
        }
        for message in unread {
            try? await transcripts.appendAmendment(
                TranscriptAmendment(action: .displayed, targetMessageID: message.id),
                conversationID: conversationID
            )
        }
        return !unread.isEmpty
    }

    /// Returns `true` if the element is a receipt or chat marker. One the contact sent is recorded. One that another of
    /// the user's devices sent acknowledges the contact's message, and says nothing about the user's own.
    private func handleCarbonReceiptOrMarker(
        _ element: DuckoXMPP.XMLElement, from: JID, accountID: UUID, isOutgoing: Bool
    ) async -> Bool {
        if let received = element.child(named: "received", namespace: XMPPNamespaces.receipts),
           let messageID = received.attribute("id") {
            if !isOutgoing {
                await handleDeliveryReceipt(messageID: messageID, from: from, accountID: accountID)
            }
            return true
        }
        for markerType in ChatMarkerType.allCases {
            if let marker = element.child(named: markerType.rawValue, namespace: XMPPNamespaces.chatMarkers),
               let messageID = marker.attribute("id") {
                if !isOutgoing {
                    await handleChatMarker(messageID: messageID, type: markerType, from: from, accountID: accountID)
                }
                return true
            }
        }
        return false
    }

    private func handleChatStateChanged(from: JID, state: ChatState, messageType: XMPPMessage.MessageType, accountID: UUID) {
        typingStates[accountID, default: [:]][from.bareJID] = state
        guard messageType != .groupchat else { return }
        learnChatStateUse(of: chatStatePeer(from, accountID: accountID), uses: true, accountID: accountID)
    }

    /// A moderation is applied in the room alone, never in a private chat with one of its occupants.
    private func handleMessageModerated(originalID: String, room: BareJID, accountID: UUID) async {
        guard let conversation = try? await store.fetchConversation(jid: room.description, type: .groupchat, accountID: accountID, importSourceJID: nil)
        else { return }
        try? await recordModeration(of: originalID, in: conversation.id)
    }

    private func handleMessageError(messageID: String?, errorText: String, from: JID, accountID: UUID) async {
        guard let messageID,
              let conversationID = await conversation(forSender: from, accountID: accountID)?.id,
              await amendSentMessage(stanzaID: messageID, in: conversationID, {
                  TranscriptAmendment(action: .error, targetMessageID: $0, errorText: errorText)
              })
        else { return }
        await messagesChanged(in: conversationID)
    }

    /// The user's nickname in `room`, which the room confirmed. The room module's confirmed nickname comes first, and
    /// the stored one stands in, such as while a join waits. Only the room's confirmations write the stored nickname: a
    /// join and the user's own nickname change.
    func ownNickname(inRoom room: BareJID, accountID: UUID) async -> String? {
        if let nickname = accountService?.roomModule(for: accountID)?.confirmedNickname(in: room) { return nickname }
        let stored = try? await store.fetchConversation(jid: room.description, type: .groupchat, accountID: accountID, importSourceJID: nil)
        return stored?.roomNickname
    }

    /// Files a room's message, which `author` sent as the room's module saw it.
    private func handleRoomMessageReceived(_ xmppMessage: XMPPMessage, author: RoomAuthorIdentity?, accountID: UUID) async {
        let metadata = InboundMessageMetadata(xmppMessage)
        guard await !showsEncryptionNotice(for: xmppMessage, inRoom: true, roomAuthor: author, accountID: accountID), let from = xmppMessage.from else { return }

        // Accept messages with body or OOB attachments
        let body = xmppMessage.body ?? metadata.attachments.first?.url
        guard let body else { return }

        let roomJID = from.bareJID
        let arrival = roomArrival(of: xmppMessage, in: roomJID, accountID: accountID)

        let senderNickname: String? = if case let .full(fullJID) = from {
            fullJID.resourcePart
        } else {
            nil
        }

        let serverID = trustedServerID(in: metadata, trustedBy: roomStanzaIDAuthority(roomJID, accountID: accountID))

        // The room echoes the user's own messages, which were stored when sent.
        if await isOwnRoomEcho(xmppMessage, body: body, author: author, accountID: accountID) {
            if let ownRow = await ownRow(echoedBy: metadata, body: body, in: roomJID, accountID: accountID) {
                try? await recordEcho(of: ownRow, serverID: serverID)
            }
            return
        }

        let fromLabel = senderNickname ?? roomJID.description

        // Deduplicate replayed stanzas (stream recovery, MAM catchup)
        if await isDuplicateRoomMessage(stanzaID: metadata.stanzaID, from: fromLabel, as: author, in: roomJID, accountID: accountID) {
            return
        }

        let conversation: Conversation
        do {
            conversation = try await findOrCreateGroupConversation(for: roomJID, listing: .createUnlisted, accountID: accountID)
        } catch {
            return
        }

        let replyFallbackRange = metadata.replyFallbackRange(in: xmppMessage.body)
        let filtered = await filterBody(body, direction: .incoming, accountID: accountID, fallback: roomJID, isUnstyled: xmppMessage.isUnstyled, attachments: metadata.attachments, replyFallbackRange: replyFallbackRange)

        let message = ChatMessage(
            id: UUID(),
            conversationID: conversation.id,
            stanzaID: metadata.stanzaID,
            serverID: serverID,
            fromJID: fromLabel,
            roomSender: author.map(RoomSenderIdentity.init),
            body: filtered.body,
            htmlBody: filtered.htmlBody,
            timestamp: arrival.sentTime,
            isOutgoing: false,
            isDelivered: false,
            isEdited: false,
            type: "groupchat",
            replyToID: metadata.replyToID,
            replyToJID: metadata.replyToJID,
            replyFallbackRange: replyFallbackRange,
            attachments: metadata.attachments
        )
        await persistAndNotify(message, in: conversation, accountID: accountID, isReplayed: arrival.isJoinHistory)
    }

    /// Files a room's private message, which `author` sent as the room's module saw it. One encrypted in a way this
    /// device cannot read is skipped, since `handleMessageReceived` shows its notice, as it does for a 1:1 message.
    private func handleMUCPrivateMessageReceived(_ xmppMessage: XMPPMessage, author: RoomAuthorIdentity?, accountID: UUID) async {
        guard xmppMessage.unreadableEncryption == nil, let from = xmppMessage.from, case let .full(fullJID) = from else { return }

        let metadata = InboundMessageMetadata(xmppMessage)
        let body = xmppMessage.body ?? metadata.attachments.first?.url
        guard let body else { return }

        let roomJID = fullJID.bareJID
        let nickname = fullJID.resourcePart

        if await isDuplicateRoomMessage(
            stanzaID: metadata.stanzaID, from: nickname, as: author, in: roomJID, occupantNickname: nickname, accountID: accountID
        ) {
            return
        }

        let conversation: Conversation
        do {
            conversation = try await findOrCreateMUCPMConversation(for: roomJID, nickname: nickname, accountID: accountID)
        } catch {
            log.warning("Failed to create MUC PM conversation: \(error)")
            log.debug("The MUC PM conversation that failed is with \(roomJID)/\(nickname)")
            return
        }

        let replyFallbackRange = metadata.replyFallbackRange(in: xmppMessage.body)
        let filtered = await filterBody(body, direction: .incoming, accountID: accountID, fallback: roomJID, isUnstyled: xmppMessage.isUnstyled, attachments: metadata.attachments, replyFallbackRange: replyFallbackRange)

        let message = ChatMessage(
            id: UUID(),
            conversationID: conversation.id,
            stanzaID: metadata.stanzaID,
            // The account's archive stamps it, so catch-up knows its archived copy.
            serverID: trustedServerID(in: metadata, trustedBy: accountStanzaIDAuthority(accountID: accountID)),
            fromJID: nickname,
            roomSender: author.map(RoomSenderIdentity.init),
            body: filtered.body,
            htmlBody: filtered.htmlBody,
            timestamp: sentTime(of: xmppMessage, accountID: accountID),
            isOutgoing: false,
            isDelivered: false,
            isEdited: false,
            type: "chat",
            replyToID: metadata.replyToID,
            replyToJID: metadata.replyToJID,
            replyFallbackRange: replyFallbackRange,
            attachments: metadata.attachments
        )
        learnChatStateUse(of: .occupant(fullJID), from: xmppMessage, accountID: accountID)
        await persistAndNotify(message, in: conversation, accountID: accountID)
    }

    func findOrCreateMUCPMConversation(
        for roomJID: BareJID, nickname: String, accountID: UUID
    ) async throws -> Conversation {
        let conversations = try await store.fetchConversations(for: accountID)
        if let existing = conversations.first(where: {
            $0.jid == roomJID && $0.type == .chat && $0.occupantNickname == nickname
        }) {
            return existing
        }
        let conversation = Conversation(
            id: UUID(),
            accountID: accountID,
            jid: roomJID,
            type: .chat,
            displayName: nickname,
            isMuted: false,
            unreadCount: 0,
            occupantNickname: nickname,
            createdAt: Date()
        )
        try await store.upsertConversation(conversation)
        return conversation
    }

    /// Records a file `jid` sent directly to this account as an incoming message that carries the saved file as its
    /// attachment.
    func recordReceivedFile(_ attachment: Attachment, from jid: BareJID, accountID: UUID) async throws {
        let conversation = try await findOrCreateConversation(for: jid, accountID: accountID)
        let message = ChatMessage(
            id: UUID(),
            conversationID: conversation.id,
            fromJID: jid.description,
            body: "",
            timestamp: Date(),
            isOutgoing: false,
            isDelivered: false,
            isEdited: false,
            type: "chat",
            attachments: [attachment]
        )
        await persistAndNotify(message, in: conversation, accountID: accountID)
    }

    /// Adds a file this account is sending directly to its chat, where it shows like any other attachment. Returns the
    /// conversation the row went into.
    func recordSentFile(_ attachment: Attachment, id: UUID, to jid: BareJID, accountID: UUID) async throws -> UUID {
        let conversation = try await findOrCreateConversation(for: jid, accountID: accountID)
        let message = ChatMessage(
            id: id,
            conversationID: conversation.id,
            fromJID: jid.description,
            body: "",
            timestamp: Date(),
            isOutgoing: true,
            isDelivered: false,
            isEdited: false,
            type: "chat",
            attachments: [attachment]
        )
        try await persistMessage(message, in: conversation, accountID: accountID)
        return conversation.id
    }

    /// Records how a directly sent file ended: delivered, or the reason it was not.
    func recordSentFileOutcome(messageID: UUID, in conversationID: UUID, failure: String?) async {
        let amendment = if let failure {
            TranscriptAmendment(action: .error, targetMessageID: messageID, errorText: failure)
        } else {
            TranscriptAmendment(action: .delivery, targetMessageID: messageID)
        }
        try? await transcripts.appendAmendment(amendment, conversationID: conversationID)
        await messagesChanged(in: conversationID)
    }

    /// Clears the stored failure of a directly sent file whose transfer starts again.
    func clearSentFileFailure(messageID: UUID, in conversationID: UUID) async throws {
        try await transcripts.appendAmendment(
            TranscriptAmendment(action: .error, targetMessageID: messageID, errorText: nil), conversationID: conversationID
        )
        await messagesChanged(in: conversationID)
    }

    /// `isStored` tells that the transcript holds the message already. A message `isReplayed` from before the user
    /// joined, as a room's join history is, neither counts as unread nor draws attention.
    func persistAndNotify(_ message: ChatMessage, in conversation: Conversation, accountID: UUID, isStored: Bool = false, isReplayed: Bool = false) async {
        // The user's own message from another device is new here but was read where they wrote it.
        let isNew = !message.isOutgoing && !isReplayed
        let countsAsUnread = isNew && conversation.id != activeConversationID
        let isKept = await (try? isStored
            ? recordStoredMessage(message, in: conversation, incrementUnread: countsAsUnread, accountID: accountID)
            : persistMessage(message, in: conversation, incrementUnread: countsAsUnread, accountID: accountID))
        guard isKept != false else { return }

        // Storing the message took a while, and the chat can have come into view or gone out of it meanwhile, so
        // whether it is looked at is read again here, for the marker and the read count together. A room's marker
        // checks once more after its nickname lookup.
        if conversation.id == activeConversationID {
            if !message.isOutgoing {
                await sendDisplayedMarkerIfNeeded(for: message, in: conversation, accountID: accountID)
            }
            try? await store.markConversationRead(conversation.id)
            if countsAsUnread {
                await republishConversations(for: accountID)
            }
        } else if isNew, !countsAsUnread {
            _ = try? await store.updateConversation(conversation.id) { $0.unreadCount += 1 }
            await republishConversations(for: accountID)
        }

        guard !isReplayed else { return }
        // Read again, so a mute that completed while the message was stored keeps it quiet.
        onIncomingMessage?(message, current(conversation))
    }

    /// Publishes the account's conversations as the store has them. A failed fetch leaves what is published as it is.
    private func republishConversations(for accountID: UUID) async {
        guard let fetched = try? await store.fetchConversations(for: accountID) else { return }
        setConversations(fetched, for: accountID)
    }

    /// Handles a destroyed room: clears live room state and deletes the room's conversation, so the room stops
    /// lingering after destruction.
    private func handleRoomDestroyed(room: BareJID, accountID: UUID) async {
        clearRoomState(for: room, accountID: accountID)
        try? await deleteRoomConversation(jid: room, accountID: accountID)
    }

    /// Removes the room's conversation: its transcript, its store record, and the cached `openConversations` (which the
    /// contact list and chat tabs observe). The transcript is deleted *before* the record so that a failed transcript
    /// delete leaves the record in place — keeping the JSONL reachable by the account-purge sweep
    /// (`deleteTranscriptsForAccount`) for retry, rather than orphaning it. Each step stops on its error.
    func deleteRoomConversation(jid room: BareJID, accountID: UUID) async throws {
        guard let conversation = try await store.fetchConversation(jid: room.description, type: .groupchat, accountID: accountID, importSourceJID: nil)
        else { return }
        try await transcripts.deleteTranscripts(for: conversation.id)
        try await store.deleteConversation(conversation.id)
        removeCachedConversation(id: conversation.id, accountID: accountID)
    }

    /// Shows or hides the room's row, keeping its history either way.
    func setRoomListed(_ isListed: Bool, jid room: BareJID, accountID: UUID) async throws {
        guard let conversation = try await store.fetchConversation(jid: room.description, type: .groupchat, accountID: accountID, importSourceJID: nil),
              let updated = try await store.updateConversation(conversation.id, { $0.isListed = isListed })
        else { return }
        updateCachedConversation(updated)
    }

    private func handleRoomSubjectChanged(room: BareJID, subject: String?, accountID: UUID) async {
        roomService.handleRoomSubjectChanged(room: room, accountID: accountID)
        let conversations = await (try? store.fetchConversations(for: accountID)) ?? []
        guard let conversation = conversations.first(where: { $0.jid == room && $0.type == .groupchat }),
              let updated = try? await store.updateConversation(conversation.id, { $0.roomSubject = subject }) else { return }
        updateCachedConversation(updated)
    }

    /// Clears the room's occupancy state and finishes its pending join waiter without success.
    package func clearRoomState(for jid: BareJID, accountID: UUID) {
        roomService.clearRoomState(for: jid, accountID: accountID)
    }

    /// Per-account disconnect clear. Drops the account's live room state and keeps what
    /// `RoomService.clearRoomState(forAccount:)` keeps across a blip, leaving other accounts' rooms intact. Filters the `(accountID, room)`-keyed maps directly (synchronous) rather than
    /// re-deriving rooms from persisted conversations, so it can run in `disconnect`'s no-await prefix.
    private func clearRoomState(forAccount accountID: UUID) {
        roomService.clearRoomState(forAccount: accountID)
    }

    // MARK: - Lifecycle

    /// Drops one account's live chat state — peer resource locks, incoming typing indicators, the user's own chat
    /// states, and room-keyed state. Shared by the `.disconnected` handler and `purgeAccount` so the two stay in lockstep. Clears only
    /// state that must reset on a blip: locks, typing, and room occupancy are rebuilt on reconnect/rejoin.
    private func clearLiveChatState(for accountID: UUID) {
        clearLocks(accountID: accountID)
        typingStates.removeValue(forKey: accountID)
        clearOutgoingChatStates(for: accountID)
        clearRoomState(forAccount: accountID)
    }

    /// Drops one account's chat state when the user ends its session, which a stream blip never does. Pending
    /// invites are discarded only here, because the server never re-delivers them on a reconnect. Pending leaves are
    /// discarded because they belong to the session a resume would continue, and this teardown ends it. So are the marks
    /// of rooms created in that session and not configured yet. Persisted conversations survive offline.
    func purgeAccount(_ accountID: UUID) {
        clearLiveChatState(for: accountID)
        roomService.clearInvites(accountID: accountID)
        roomService.clearPendingLeaves(accountID: accountID)
        roomService.clearRoomMemberships(accountID: accountID)
        roomService.clearNewlyCreatedRooms(accountID: accountID)
        deferredRoomCatchUps[accountID] = nil
    }

    /// Drops what a disconnect keeps of a deleted account: its published conversations and which of its peers send no
    /// chat states. The messages it still had on their way go too.
    func forgetAccount(_ accountID: UUID) {
        removeOutstandingSends(accountID: accountID)
        conversationsByAccount.removeValue(forKey: accountID)
        rebuildOpenConversations()
        forgetChatStateUse(of: accountID)
    }

    // MARK: - Private: Group OMEMO

    /// Resolved group-message payload: whether OMEMO applied, the body to put on the wire (none when encrypted, but a
    /// fallback when only legacy OMEMO devices receive it), and the elements to attach. Built before persist so an
    /// encryption failure throws with nothing persisted (mirrors how 1:1 resolves `trustedDeviceIDsForSend` first). An
    /// encrypted message is marked inside its envelope.
    struct PreparedGroupMessage {
        let isEncrypted: Bool
        let body: String?
        let additionalElements: [DuckoXMPP.XMLElement]
    }

    /// Resolves OMEMO for a group message and prepares the wire payload without sending. Fail-closed while a member's
    /// request for unencrypted messages is unanswered, when the service is unwired, the room is not known to be
    /// non-anonymous, its member lists or one member's device list cannot be read, or no member but the user has a
    /// trusted device. The message is encrypted to the trusted devices of the members that have any, and members
    /// without one receive nothing.
    func prepareGroupMessage(
        room: BareJID, body: String,
        conversation: Conversation, additionalElements: [DuckoXMPP.XMLElement]
    ) async throws -> PreparedGroupMessage {
        guard conversation.encryptionEnabled, let accountID = conversation.accountID else {
            return PreparedGroupMessage(isEncrypted: false, body: body, additionalElements: additionalElements)
        }
        try refuseWhilePlaintextRequested(in: conversation)
        guard let omemoService else {
            throw ChatServiceError.omemoServiceUnavailable(conversationJID: room)
        }
        guard await roomAdvertisesAskingIfUnknown(XMPPNamespaces.mucNonAnonymous, room: room, accountID: accountID) else {
            throw ChatServiceError.omemoRoomNotNonAnonymous(roomJID: room)
        }

        let memberJIDs = try await roomMemberJIDs(roomJIDString: room.description, accountID: accountID)
        guard !memberJIDs.isEmpty else {
            throw ChatServiceError.encryptionFailed("no room members with known JIDs")
        }
        let recipients = try await groupRecipients(among: memberJIDs, in: room, omemoService: omemoService, accountID: accountID)
        let stanza = try await encryptedGroupStanza(
            Self.envelopeContent(body: body, additionalElements, isMarkable: true), in: room, for: recipients, omemoService: omemoService, accountID: accountID
        )
        return PreparedGroupMessage(isEncrypted: true, body: stanza.body, additionalElements: stanza.elements)
    }

    /// The trusted devices of each of `memberJIDs` but the account itself, whose own devices are encrypted to
    /// separately. Members without a trusted device are left out, and none having one throws, naming them.
    private func groupRecipients(
        among memberJIDs: [BareJID], in room: BareJID, omemoService: OMEMOService, accountID: UUID
    ) async throws -> [(jid: BareJID, deviceIDs: [UInt32])] {
        let ownJID = resolvedAccountJID(for: accountID)
        let members = memberJIDs.filter { $0 != ownJID }
        let resolutions = await withTaskGroup(of: (BareJID, OMEMOService.EncryptionResolution).self) { group in
            for member in members {
                group.addTask { await (member, omemoService.shouldEncrypt(jid: member, accountID: accountID, conversationEncryptionEnabled: true)) }
            }
            var resolutions: [BareJID: OMEMOService.EncryptionResolution] = [:]
            for await (member, resolution) in group {
                resolutions[member] = resolution
            }
            return resolutions
        }
        var recipients: [(jid: BareJID, deviceIDs: [UInt32])] = []
        var untrustedJIDs: [BareJID] = []
        for member in members {
            guard let resolution = resolutions[member] else { continue }
            switch resolution {
            case let .proceed(deviceIDs):
                recipients.append((jid: member, deviceIDs: deviceIDs))
            case .noLocalDevicesForPeer, .noTrustedDevicesForPeer:
                untrustedJIDs.append(member)
            case .deviceListUnavailable:
                throw ChatServiceError.omemoDeviceListUnavailable(conversationJID: member)
            case .userDisabled, .serviceUnavailable:
                // Neither is reached: encryption was asked for, and the service is wired.
                throw ChatServiceError.omemoServiceUnavailable(conversationJID: room)
            }
        }
        guard !recipients.isEmpty else {
            throw ChatServiceError.omemoNoTrustedDevicesInRoom(roomJID: room, untrustedJIDs: untrustedJIDs)
        }
        return recipients
    }

    /// Sends a prepared group payload. The only step that touches the transport — kept separate so callers
    /// can persist the optimistic message before this runs and roll it back when it throws.
    func sendPreparedGroupMessage(
        _ prepared: PreparedGroupMessage, room: BareJID, stanzaID: String, mucModule: MUCModule
    ) async throws {
        try await mucModule.sendMessage(
            to: room, body: prepared.body, id: stanzaID, markable: !prepared.isEncrypted,
            additionalElements: prepared.additionalElements
        )
    }

    /// Prepares and sends a group message in one step, for a caller that stores its amendment only once the send went
    /// through.
    func encryptAndSendGroupMessage(
        room: BareJID, body: String, stanzaID: String,
        conversation: Conversation, mucModule: MUCModule,
        additionalElements: [DuckoXMPP.XMLElement] = []
    ) async throws {
        let prepared = try await prepareGroupMessage(
            room: room, body: body, conversation: conversation, additionalElements: additionalElements
        )
        try await sendPreparedGroupMessage(prepared, room: room, stanzaID: stanzaID, mucModule: mucModule)
    }

    /// Throws `notInRoom` unless the user is joined to `room`, or `notConnected` when the account is offline.
    func requireJoined(_ room: BareJID, accountID: UUID) throws {
        guard accountService?.connectedClient(for: accountID) != nil else { throw ChatServiceError.notConnected(accountID) }
        guard roomService.membership(forRoomJIDString: room.description, accountID: accountID) == .joined else {
            throw ChatServiceError.notInRoom(room)
        }
    }

    /// Bumps the revision (so the open chat view refreshes) and reloads `messages` only when `conversationID` matches the active one.
    func messagesChanged(in conversationID: UUID) async {
        bumpRevision(for: conversationID)
        if conversationID == activeConversationID {
            messages = await loadMessages(for: conversationID)
        }
    }

    func bumpRevision(for conversationID: UUID) {
        messagesRevisions[conversationID, default: 0] &+= 1
    }

    private func accountJID(for accountID: UUID, fallback: BareJID) -> BareJID {
        accountService?.accounts.first { $0.id == accountID }?.jid ?? fallback
    }

    /// Single entry point for running a body through the filter pipeline, so every send/receive/correction/archive
    /// path shares one place to set direction, account JID, `isUnstyled`, and the archive safety flags (rather than
    /// each site rebuilding `MessageContent`/`FilterContext` and risking a forgotten flag).
    func filterBody(
        _ body: String,
        direction: FilterDirection,
        accountID: UUID,
        fallback: BareJID,
        isUnstyled: Bool = false,
        isEncrypted: Bool = false,
        attachments: [Attachment] = [],
        replyFallbackRange: Range<Int>? = nil
    ) async -> MessageContent {
        // No preview is fetched for an encrypted body's links.
        await filterBody(
            body, direction: direction, accountJID: accountJID(for: accountID, fallback: fallback), isUnstyled: isUnstyled,
            allowLinkPreviewFetches: !isEncrypted, attachments: attachments, replyFallbackRange: replyFallbackRange
        )
    }

    private func filterBody(
        _ body: String,
        direction: FilterDirection,
        accountJID: BareJID,
        isUnstyled: Bool = false,
        allowLinkPreviewFetches: Bool = true,
        attachments: [Attachment] = [],
        allowBodyMutation: Bool = true,
        replyFallbackRange: Range<Int>? = nil
    ) async -> MessageContent {
        // A reply's body is kept as it came, so the range of its quote still fits it. The display-only HTML and the
        // links to preview are those of the reply's own text.
        if let replyFallbackRange {
            var content = await filterBody(
                body.removingUnicodeScalars(at: replyFallbackRange), direction: direction, accountJID: accountJID,
                isUnstyled: isUnstyled, allowLinkPreviewFetches: allowLinkPreviewFetches, attachments: attachments, allowBodyMutation: false
            )
            content.body = body
            return content
        }
        let content = MessageContent(body: body, isUnstyled: isUnstyled)
        // A body that only repeats an attachment's link is shown as the attachment, which decides for itself when the
        // link is fetched, so no preview is fetched for it.
        let context = FilterContext(
            accountJID: accountJID,
            allowLinkPreviewFetches: allowLinkPreviewFetches && !attachments.areLinked(by: body),
            allowBodyMutation: allowBodyMutation
        )
        return await filterPipeline.process(content, direction: direction, context: context)
    }

    /// Bridges optional `OMEMOService` to `EncryptionResolution`. Fail-closed: nil service → `.serviceUnavailable`
    /// (every dispatch throws). Collapsing nil-service into `.userDisabled` or `.proceed([])` would silently
    /// downgrade an encryption-required send to plaintext.
    func resolveEncryption(
        jid: BareJID, accountID: UUID, conversationEncryptionEnabled: Bool
    ) async -> OMEMOService.EncryptionResolution {
        guard conversationEncryptionEnabled else { return .userDisabled }
        guard let omemoService else { return .serviceUnavailable }
        return await omemoService.shouldEncrypt(
            jid: jid, accountID: accountID,
            conversationEncryptionEnabled: conversationEncryptionEnabled
        )
    }

    /// Canonical home for the XEP-0359 §3 `by`-filter contract.
    ///
    /// Returns the archive-stamped stanza id only when its `by` attribute parses to a `BareJID` equal to `trustedBy`
    /// (the account's or, for groupchat, the room's bare JID, only when that entity advertises `urn:xmpp:sid:0`).
    /// Without the filter, a remote peer can stamp their own `<stanza-id>` and use the dedup key to silently suppress
    /// legitimate later messages.
    ///
    /// `BareJID`-aware comparison (not raw string equality) — a server may stamp `by="Alice@Example.COM"` while our
    /// canonicalized `accountJID.description` is `"alice@example.com"`; `BareJID.init` normalizes both sides.
    ///
    /// Fail-closed: returns nil when `trustedBy` is nil, as when the entity does not advertise `urn:xmpp:sid:0` or its
    /// features are unknown. Falling back to the peer JID would let a peer's own `<stanza-id by=...>` pass the filter.
    func trustedServerID(in metadata: InboundMessageMetadata, trustedBy: BareJID?) -> String? {
        guard let trustedBy else { return nil }
        return metadata.serverIdentifiers.first { identifier in
            guard let by = identifier.by, let parsed = BareJID.parse(by) else { return false }
            return parsed == trustedBy
        }?.id
    }

    /// Strict variant of `accountJID(for:)`: returns nil when the account
    /// can't be resolved, instead of falling back to a (potentially attacker-
    /// controlled) peer JID. Use this for trust-filter inputs.
    func resolvedAccountJID(for accountID: UUID) -> BareJID? {
        accountService?.accounts.first { $0.id == accountID }?.jid
    }

    private func handleMessageReceived(_ xmppMessage: XMPPMessage, accountID: UUID) async {
        if await showsEncryptionNotice(for: xmppMessage, inRoom: false, accountID: accountID) || shouldSkipRawMessage(xmppMessage, accountID: accountID) { return }

        // Headline messages are transient (RFC 6121 §5.2.2) — surface but don't persist
        if xmppMessage.messageType == .headline {
            if xmppMessage.body != nil, xmppMessage.from != nil {
                onHeadlineMessage?(xmppMessage)
            }
            return
        }

        // Parse OOB attachments before body check — OOB-only messages have no body
        let metadata = InboundMessageMetadata(xmppMessage)

        guard xmppMessage.messageType == .chat || xmppMessage.messageType == .normal,
              let from = xmppMessage.from else { return }
        let fromJID = from.bareJID

        // Accept messages with body or OOB attachments
        let body = xmppMessage.body ?? metadata.attachments.first?.url
        guard let body else { return }

        // Capture the arrival tick now, before the first await, so the resource lock learned below advances in
        // arrival order even if this handler interleaves with another inbound's handler on the MainActor.
        let lockSequence = nextLockSequence()

        let stanzaID = metadata.stanzaID
        // XEP-0359 mod_mam stanza-id — preferred dedup key (globally unique within the user's archive,
        // unlike per-sender `stanzaID`). See `trustedServerID` for the §3 `by`-filter trust contract.
        let serverID = trustedServerID(
            in: metadata, trustedBy: accountStanzaIDAuthority(accountID: accountID)
        )
        if await isDuplicateIncoming(serverID: serverID, stanzaID: stanzaID, from: fromJID, accountID: accountID) {
            return
        }

        let conversation: Conversation
        do {
            conversation = try await findOrCreateConversation(for: fromJID, accountID: accountID)
        } catch {
            return
        }

        let replyFallbackRange = metadata.replyFallbackRange(in: xmppMessage.body)
        let filtered = await filterBody(body, direction: .incoming, accountID: accountID, fallback: fromJID, isUnstyled: xmppMessage.isUnstyled, attachments: metadata.attachments, replyFallbackRange: replyFallbackRange)

        let message = ChatMessage(
            id: UUID(),
            conversationID: conversation.id,
            stanzaID: stanzaID,
            serverID: serverID,
            fromJID: fromJID.description,
            body: filtered.body,
            htmlBody: filtered.htmlBody,
            timestamp: sentTime(of: xmppMessage, accountID: accountID),
            isOutgoing: false,
            isDelivered: false,
            isEdited: false,
            type: "chat",
            replyToID: metadata.replyToID,
            replyToJID: metadata.replyToJID,
            replyFallbackRange: replyFallbackRange,
            attachments: metadata.attachments
        )
        // RFC 6121 §5.1: lock the conversation to the peer's most recent full resource. Placed after every
        // accept guard so bodyless chat-state-only, duplicate, or stream-replayed stanzas can't move the lock.
        // Only accepted live 1:1 inbound moves the lock — MAM ingest, carbons, and MUC PMs are deliberately excluded.
        learnResourceLock(from: from, accountID: accountID, sequence: lockSequence)
        learnChatStateUse(of: .contact(fromJID), from: xmppMessage, accountID: accountID)
        await persistAndNotify(message, in: conversation, accountID: accountID)
    }

    private func handleCarbon(_ forwarded: ForwardedMessage, accountID: UUID, isOutgoing: Bool) async {
        guard forwarded.message.messageType != .groupchat, forwarded.message.messageType != .error,
              let peer = isOutgoing ? forwarded.message.to : forwarded.message.from else { return }
        let jid = peer.bareJID

        // Classified before any cleartext child is read, since next to an encrypted payload those children are not
        // covered by the encryption.
        if forwarded.message.isEncrypted {
            await omemoService?.handleEncryptedCarbon(forwarded, isOutgoing: isOutgoing, accountID: accountID)
            return
        }

        // Handle receipt/marker carbons (bodyless) before the body guard.
        // Carbon-forwarded stanzas bypass ReceiptsModule dispatch, so parse XML directly.
        if await handleCarbonReceiptOrMarker(forwarded.message.element, from: .bare(jid), accountID: accountID, isOutgoing: isOutgoing) {
            return
        }

        let roomAuthor = carbonRoomAuthor(of: forwarded.message, chatWith: peer, accountID: accountID)
        if await applyAmendment(
            carriedBy: forwarded.message, chatWith: peer, sentAt: forwarded.sentTime, roomAuthor: roomAuthor, isDecrypted: false, accountID: accountID
        ) {
            return
        }

        await ingestCarbonBody(forwarded, peer: peer, roomAuthor: roomAuthor, accountID: accountID, isOutgoing: isOutgoing)
    }

    /// Persists a carbon after classification, keeping direction-specific filtering and trust here. It is filed in the
    /// chat with `peer`, the private chat when `peer` is a room's occupant. An invite shows as an event of its own live,
    /// so it is never filed in a chat. Neither is a private message carrying muc#user from a room the user has no chat
    /// with. One without muc#user from such a room looks like a contact's message, so it is filed in a 1:1 chat with
    /// the room's address. A private message's sender is `roomAuthor`, as the carbon showed it.
    private func ingestCarbonBody(_ forwarded: ForwardedMessage, peer: JID, roomAuthor: RoomAuthorIdentity?, accountID: UUID, isOutgoing: Bool) async {
        let metadata = InboundMessageMetadata(forwarded.message)
        guard !forwarded.message.carriesInvite, let body = forwarded.message.body ?? metadata.attachments.first?.url,
              let chat = await chat(with: peer, accountID: accountID, opensDirectChat: !forwarded.message.hasClassifiedEvent)
        else { return }
        let jid = peer.bareJID
        let nickname = chat.occupant?.resourcePart
        // XEP-0359 trust-filtered (see `trustedServerID`). Inbound carbons key on `serverID` — without it, a carbon
        // insert followed by a MAM replay would double-persist (MAM keys on serverID, older carbons keyed only on
        // stanzaID). Outgoing carbons reuse the simpler `(stanzaID, fromJID)` path since the message persisted before send.
        // A room's private messages key on their stanzaID and sender in the private chat, as live ones do.
        let serverID = trustedServerID(
            in: metadata, trustedBy: accountStanzaIDAuthority(accountID: accountID)
        )

        let isDup: Bool = if isOutgoing {
            await isDuplicate(stanzaID: metadata.stanzaID, from: jid, occupantNickname: nickname, accountID: accountID)
        } else if let nickname {
            await isDuplicateRoomMessage(
                stanzaID: metadata.stanzaID, from: nickname, as: roomAuthor, in: jid, occupantNickname: nickname, accountID: accountID
            )
        } else {
            await isDuplicateIncoming(
                serverID: serverID, stanzaID: metadata.stanzaID, from: jid, accountID: accountID
            )
        }
        if isDup { return }

        let filterDirection: FilterDirection = isOutgoing ? .outgoing : .incoming
        let replyFallbackRange = metadata.replyFallbackRange(in: forwarded.message.body)
        let filtered = await filterBody(body, direction: filterDirection, accountID: accountID, fallback: jid, isUnstyled: forwarded.message.isUnstyled, attachments: metadata.attachments, replyFallbackRange: replyFallbackRange)

        let message = ChatMessage(
            id: UUID(),
            conversationID: chat.conversation.id,
            stanzaID: metadata.stanzaID,
            serverID: serverID,
            fromJID: nickname ?? jid.description,
            roomSender: chat.occupant == nil ? nil : roomAuthor.map(RoomSenderIdentity.init),
            body: filtered.body,
            htmlBody: filtered.htmlBody,
            timestamp: forwarded.sentTime,
            isOutgoing: isOutgoing,
            isDelivered: false,
            isEdited: false,
            type: "chat",
            replyToID: metadata.replyToID,
            replyToJID: metadata.replyToJID,
            replyFallbackRange: replyFallbackRange,
            attachments: metadata.attachments
        )
        if !isOutgoing {
            learnChatStateUse(of: chat.occupant.map(ChatStateRecipient.occupant) ?? .contact(jid), from: forwarded.message, accountID: accountID)
        }
        _ = try? await persistMessage(message, in: chat.conversation, accountID: accountID)
    }

    /// Returns `true` if the raw `.messageReceived` stanza should be skipped because a classified event handles it.
    private func shouldSkipRawMessage(_ message: XMPPMessage, accountID: UUID) -> Bool {
        if message.hasClassifiedEvent { return true }
        // A room private message without a muc#user element, handled by .mucPrivateMessageReceived
        guard message.messageType == .chat || message.messageType == .normal, let from = message.from, case .full = from else { return false }
        let roomJID = from.bareJID
        return openConversations.contains { $0.jid == roomJID && $0.type == .groupchat && $0.accountID == accountID }
    }

    /// Returns `false` when the message was not kept because its room is gone.
    @discardableResult
    func persistMessage(
        _ message: ChatMessage,
        in conversation: Conversation,
        incrementUnread: Bool = false,
        accountID: UUID
    ) async throws -> Bool {
        try await transcripts.appendMessage(message)
        return try await recordStoredMessage(message, in: conversation, incrementUnread: incrementUnread, accountID: accountID)
    }

    /// Updates the conversation for a message the transcript already holds. Returns `false` when the message was not
    /// kept because its room is gone.
    private func recordStoredMessage(
        _ message: ChatMessage,
        in conversation: Conversation,
        incrementUnread: Bool,
        accountID: UUID
    ) async throws -> Bool {
        // Only what this message changes is written to the conversation's row. The caller's copy was taken before its
        // own awaits, and writing all of it back would undo what another handler stored meanwhile, such as encryption
        // that the contact's previous message switched on. The row's last message stays when this one is older, and the
        // check runs inside the store's update, so no other writer can slip in between.
        let record: @Sendable (inout Conversation) -> Void = { conversation in
            conversation.recordLastMessage(message, winsTies: true)
            if incrementUnread {
                conversation.unreadCount += 1
            }
        }
        if try await store.updateConversation(conversation.id, record) == nil {
            // The row went away while this message was on its way. A chat the user deleted starts again with it. A
            // room that was destroyed does not come back for a straggler, and what was just written for it goes too:
            // without its row, no later cleanup would find it.
            guard conversation.type == .chat else {
                try? await transcripts.deleteTranscripts(for: conversation.id)
                return false
            }
            var created = conversation
            record(&created)
            try await store.upsertConversation(created)
        }

        try await setConversations(store.fetchConversations(for: accountID), for: accountID)

        await messagesChanged(in: conversation.id)
        return true
    }

    private func isDuplicate(stanzaID: String?, from jid: BareJID, occupantNickname: String?, accountID: UUID) async -> Bool {
        guard let stanzaID,
              let conversationID = await conversationID(for: .bare(jid), accountID: accountID, occupantNickname: occupantNickname)
        else { return false }
        return await (try? transcripts.messageExists(stanzaID: stanzaID, conversationID: conversationID)) ?? false
    }

    /// Inbound dedup of a message that `sender` sent as `author` describes in `room`, or in the private chat with the
    /// room's occupant `occupantNickname`. Only a stored message from the same sender is a copy, since another occupant
    /// can take the nickname and reuse a message id. The user's own echoes are told apart before this.
    private func isDuplicateRoomMessage(
        stanzaID: String?, from sender: String, as author: RoomAuthorIdentity?, in room: BareJID, occupantNickname: String? = nil, accountID: UUID
    ) async -> Bool {
        guard let stanzaID,
              let conversationID = await conversationID(for: .bare(room), accountID: accountID, occupantNickname: occupantNickname)
        else { return false }
        let roomSender = author.map(RoomSenderIdentity.init)
        return await (try? transcripts.messageExists(stanzaID: stanzaID, fromJID: sender, as: roomSender, conversationID: conversationID)) ?? false
    }

    /// Inbound 1:1 dedup. When a `serverID` is present it is the *only* key — falling through to `(stanzaID, fromJID)`
    /// would mis-dedup against a stale archive entry whose `stanzaID` collides (e.g. a CLI peer that restarted and
    /// reset its sequential id counter). Fallback path only when no XEP-0359 stamp is present.
    private func isDuplicateIncoming(serverID: String?, stanzaID: String?, from jid: BareJID, accountID: UUID) async -> Bool {
        guard let conversationID = await conversationID(for: .bare(jid), accountID: accountID) else { return false }
        if let serverID {
            return await (try? transcripts.messageExists(serverID: serverID, conversationID: conversationID)) ?? false
        }
        guard let stanzaID else { return false }
        return await (try? transcripts.messageExists(stanzaID: stanzaID, fromJID: jid.description, as: nil, conversationID: conversationID)) ?? false
    }

    public func loadMessages(for conversationID: UUID) async -> [ChatMessage] {
        await (try? fetchMessageHistory(for: conversationID, before: nil, limit: 50)) ?? []
    }

    public func fetchMessageHistory(
        for conversationID: UUID,
        before: Date?,
        limit: Int
    ) async throws -> [ChatMessage] {
        let messages = try await transcripts.fetchMessages(for: conversationID, before: before, limit: limit)
        return messages.reversed()
    }

    // MARK: - Transcript Lifecycle

    public func deleteTranscriptsForAccount(_ accountID: UUID) async throws {
        let conversations = try await store.fetchConversations(for: accountID)
        for conversation in conversations {
            try await transcripts.deleteTranscripts(for: conversation.id)
        }
    }

    // MARK: - Transcript Queries

    public func fetchAllConversations() async throws -> [Conversation] {
        try await store.fetchAllConversations()
    }

    /// Every stored day of the given conversations, newest first, equal dates in the order the conversations were
    /// given.
    public func transcriptDays(for conversationIDs: [UUID]) async throws -> [TranscriptDay] {
        var days: [(day: TranscriptDay, order: Int)] = []
        for (order, conversationID) in conversationIDs.enumerated() {
            for date in try await transcripts.transcriptDays(for: conversationID) {
                days.append((TranscriptDay(conversationID: conversationID, date: date), order))
            }
        }
        return days
            .sorted { $0.day.date == $1.day.date ? $0.order < $1.order : $0.day.date > $1.day.date }
            .map(\.day)
    }

    /// The messages of one day that a search for `query` finds, oldest first. Each call reads one
    /// day's file, so messages can be stored between the calls of a search over many days.
    public func matchingMessages(_ query: String, on day: TranscriptDay) async throws -> [ChatMessage] {
        try await transcripts.matchingMessages(query, in: day.conversationID, on: day.date)
    }

    /// The newest `limit` messages of the given conversations that a search for `query` finds. They are grouped by
    /// conversation and day, newest day first, each day's messages oldest first. Days are read from
    /// the newest on, and no day older than the last one needed is read.
    public func searchTranscriptMessages(
        query: String, in conversationIDs: [UUID], limit: Int
    ) async throws -> [(day: TranscriptDay, messages: [ChatMessage])] {
        let days = try await transcriptDays(for: conversationIDs)
        var results: [(day: TranscriptDay, messages: [ChatMessage])] = []
        var remaining = limit
        var index = days.startIndex
        while remaining > 0, index < days.endIndex {
            // Conversations sharing a date are read together: which of their matches are the newest is only known
            // once all of them are in.
            let date = days[index].date
            var found: [(day: TranscriptDay, messages: [ChatMessage])] = []
            while index < days.endIndex, days[index].date == date {
                let matches = try await matchingMessages(query, on: days[index])
                if !matches.isEmpty {
                    found.append((days[index], matches))
                }
                index += 1
            }
            let count = found.reduce(0) { $0 + $1.messages.count }
            results += count > remaining ? Self.newest(remaining, of: found) : found
            remaining -= min(count, remaining)
        }
        return results
    }

    /// The `count` newest messages of one date's matches, each day keeping its order. Of two messages with one
    /// timestamp in a day, the one shown later is the newer.
    private static func newest(
        _ count: Int, of found: [(day: TranscriptDay, messages: [ChatMessage])]
    ) -> [(day: TranscriptDay, messages: [ChatMessage])] {
        let positions = found.enumerated().flatMap { dayIndex, entry in
            entry.messages.enumerated().map { (day: dayIndex, offset: $0.offset, timestamp: $0.element.timestamp) }
        }
        let newestFirst = positions.sorted { lhs, rhs in
            if lhs.timestamp != rhs.timestamp { return lhs.timestamp > rhs.timestamp }
            return lhs.day == rhs.day ? lhs.offset > rhs.offset : lhs.day < rhs.day
        }
        var kept: [Int: Set<Int>] = [:]
        for position in newestFirst.prefix(count) {
            kept[position.day, default: []].insert(position.offset)
        }
        return found.enumerated().compactMap { dayIndex, entry in
            guard let offsets = kept[dayIndex] else { return nil }
            return (entry.day, entry.messages.enumerated().filter { offsets.contains($0.offset) }.map(\.element))
        }
    }

    public func fetchMessageHistory(for conversationID: UUID, on date: Date) async throws -> [ChatMessage] {
        try await transcripts.fetchMessages(for: conversationID, on: date)
    }

    /// The timeline notes stamped at or after `since` and before `before`. A nil bound is open.
    public func fetchNotes(for conversationID: UUID, since: Date?, before: Date? = nil) async -> [TimelineNote] {
        await (try? transcripts.fetchNotes(for: conversationID, since: since, before: before)) ?? []
    }

    // MARK: - Server History

    public func fetchServerHistory(
        jid: BareJID,
        accountID: UUID,
        before: Date?,
        limit: Int
    ) async throws -> (messages: [ChatMessage], hasMore: Bool) {
        guard let client = accountService?.connectedClient(for: accountID) else {
            throw ChatServiceError.notConnected(accountID)
        }
        guard let mamModule = await client.module(ofType: MAMModule.self) else {
            return ([], false)
        }

        let conversation = try await findOrCreateConversation(for: jid, accountID: accountID)
        let roomSupportsOccupantIDs: Bool?
        switch await archiveReadiness(ofRoom: conversation.type == .groupchat ? conversation.jid : nil, accountID: accountID) {
        case let .readable(supportsOccupantIDs): roomSupportsOccupantIDs = supportsOccupantIDs
        case .notArchived: return ([], false)
        case .featuresUnknown, .ownOccupantIDUnknown: throw ChatServiceError.archiveNotReady
        }
        let accountJID = accountJID(for: accountID, fallback: jid)
        let endISO = before.map { $0.formatted(.iso8601) }

        let to: BareJID? = conversation.type == .groupchat ? conversation.jid : nil
        let with: BareJID? = conversation.type == .groupchat ? nil : jid
        // The last page of the range is the one adjacent to `before`. A page can hold nothing to add, only duplicates
        // and entries without a body, while the archive goes on before it. A correction or retraction can come a page
        // before the message it names, so it waits for the pages before it, and is dropped when the fetch ends first.
        var page = MAMModule.RSMBefore.lastPage
        var added: [ChatMessage] = []
        var waiting: [MessageAmendment] = []
        var amendedIDs: Set<UUID> = []
        for _ in 0 ..< Self.maxServerHistoryPages {
            let (archived, fin) = try await mamModule.queryMessages(
                MAMModule.Query(to: to, with: with, end: endISO, before: page, max: limit)
            )
            guard fin.isStable else { throw ChatServiceError.unstableArchive }
            var read = ArchiveRead(roomSupportsOccupantIDs: roomSupportsOccupantIDs, isCatchUp: false)
            read.decrypted = await decryptedEntries(of: archived, in: conversation, read: read, accountID: accountID) { [weak accountService] in
                accountService?.connectedClient(for: accountID) === client
            }
            let converted = try await convertAndDedup(
                archived: archived, conversation: conversation, read: read, accountJID: accountJID, accountID: accountID
            )
            added = converted.messages + added
            try await recordLastMessage(of: converted.messages, in: conversation.id)
            let applied = await applyArchivedAmendments(waiting + converted.amendments, in: conversation, accountID: accountID)
            waiting = applied.unapplied
            amendedIDs.formUnion(applied.amendedIDs)
            guard added.isEmpty || !waiting.isEmpty, !fin.complete, let first = fin.first else {
                return try await (stored(added, amendedIDs: amendedIDs), !fin.complete)
            }
            page = .id(first)
        }
        return try await (stored(added, amendedIDs: amendedIDs), true)
    }

    /// How many archive pages one history fetch reads before it gives up finding anything to add.
    private static let maxServerHistoryPages = 10

    /// `messages` as stored, with the corrections and retractions applied to the ones in `amendedIDs`.
    private func stored(_ messages: [ChatMessage], amendedIDs: Set<UUID>) async throws -> [ChatMessage] {
        var current: [ChatMessage] = []
        for message in messages {
            guard amendedIDs.contains(message.id) else {
                current.append(message)
                continue
            }
            try await current.append(transcripts.findMessage(id: message.id, conversationID: message.conversationID) ?? message)
        }
        return current
    }

    public func fetchServerHistory(
        jidString: String,
        accountID: UUID,
        before: Date?,
        limit: Int
    ) async throws -> (messages: [ChatMessage], hasMore: Bool) {
        guard let jid = BareJID.parse(jidString) else {
            throw ChatServiceError.invalidJID(jidString)
        }
        return try await fetchServerHistory(jid: jid, accountID: accountID, before: before, limit: limit)
    }

    /// Records the user's join of `room`, reports it when the join created it, then catches up on its archive if it
    /// waited for the join.
    private func handleRoomJoined(_ room: BareJID, occupancy: RoomOccupancy, isNewlyCreated: Bool, accountID: UUID) async {
        await roomService.handleRoomJoined(room: room, occupancy: occupancy, isNewlyCreated: isNewlyCreated, accountID: accountID)
        // A leave or a teardown while the join was being stored cleared the mark, and the room needs no configuring.
        if isNewlyCreated, roomService.isRoomNewlyCreated(jidString: room.description, accountID: accountID) {
            onRoomCreated?(room.description, accountID)
        }
        if deferredRoomCatchUps[accountID]?.isEmpty == false {
            startCatchUp { await $0.catchUpDeferredRoom(room, accountID: accountID) }
        }
    }

    private func startCatchUp(_ catchUp: @escaping @MainActor (ChatService) async -> Void) {
        let taskID = UUID()
        pendingTasks[taskID] = Task { [weak self] in
            defer { self?.pendingTasks[taskID] = nil }
            guard let self else { return }
            await catchUp(self)
        }
    }

    /// Stores the new messages among `archived`, read from `conversation`'s archive, and returns them with the archive's
    /// corrections and retractions. Their senders are told apart, and their encrypted entries stored, as `read` tells.
    func convertAndDedup(
        archived: [ArchivedMessage],
        conversation: Conversation,
        read: ArchiveRead,
        accountJID: BareJID,
        accountID: UUID
    ) async throws -> (messages: [ChatMessage], amendments: [MessageAmendment]) {
        var newMessages: [ChatMessage] = []
        var amendments: [MessageAmendment] = []
        // The user's own entries in a room are told apart by the user's identity, read once for the whole read. A room
        // whose features are unknown is never read, so it has none to tell apart.
        let ownRoomIdentity: OwnRoomIdentity? = if conversation.type == .groupchat, let roomSupportsOccupantIDs = read.roomSupportsOccupantIDs {
            await ownRoomIdentity(in: conversation.jid, supportsOccupantIDs: roomSupportsOccupantIDs, accountID: accountID)
        } else {
            nil
        }

        for entry in archived {
            let forwarded = entry.forwarded
            let roomAuthor = archivedRoomAuthor(of: forwarded.message, in: conversation, roomSupportsOccupantIDs: read.roomSupportsOccupantIDs, accountID: accountID)
            if MessageAmendment.isCarried(by: forwarded.message) {
                if let amendment = MessageAmendment(forwarded.message, timestamp: forwarded.sentTime, roomAuthor: roomAuthor, in: conversation) {
                    amendments.append(amendment)
                }
                continue
            }
            if forwarded.message.carriesOnlyOMEMOKeys { continue }
            let metadata = InboundMessageMetadata(forwarded.message)
            let isEncrypted = forwarded.message.isEncrypted
            let body = forwarded.message.body ?? metadata.attachments.first?.url ?? (isEncrypted ? "" : nil)
            guard let body else { continue }

            let isOwnRoomEntry = ownRoomIdentity?.isSender(of: forwarded.message, author: roomAuthor) == true
            let meta = resolveMessageMeta(forwarded: forwarded, conversation: conversation, isOwnRoomEntry: isOwnRoomEntry, accountJID: accountJID)
            let roomSender = roomAuthor.map(RoomSenderIdentity.init)

            // Every entry is known by the archive's id for it, which is the stanza-id the archive stamped (XEP-0313), so
            // reading a range again adds nothing.
            if isEncrypted {
                // One that did not decrypt, or has no OMEMO payload, shows its notice.
                let archivedEntry = ArchivedEntry(
                    forwarded: forwarded, body: "", isEncrypted: true, meta: meta, roomSender: roomSender,
                    serverID: entry.messageID, metadata: metadata,
                    undecryptableReason: forwarded.message.unreadableEncryption
                )
                if let message = try await storeArchivedEncryptedEntry(
                    archivedEntry, read: read, in: conversation, accountJID: accountJID, accountID: accountID
                ) {
                    newMessages.append(message)
                }
                continue
            }

            let archivedEntry = ArchivedEntry(
                forwarded: forwarded, body: body, isEncrypted: false, meta: meta, roomSender: roomSender,
                serverID: entry.messageID, metadata: metadata
            )
            if try await archivedPlaintextExists(archivedEntry, in: conversation) {
                continue
            }
            let message = await makeArchivedMessage(archivedEntry, in: conversation, accountJID: accountJID)
            try await transcripts.appendMessage(message)
            newMessages.append(message)
        }

        return (newMessages.sorted { $0.timestamp < $1.timestamp }, amendments)
    }

    /// Whether a plaintext archive entry is stored already: under the archive's id for it, or as a copy stored without a
    /// server id, which then gets the archive's id recorded.
    private func archivedPlaintextExists(_ entry: ArchivedEntry, in conversation: Conversation) async throws -> Bool {
        if try await transcripts.messageExists(serverID: entry.serverID, conversationID: conversation.id) {
            return true
        }
        return try await recordArchiveID(onCopyOf: entry, in: conversation) != nil
    }

    /// Records the archive's id for `entry` on the copy of it stored without a server id, and returns that copy. The
    /// user's own room message is stored before it is sent and keeps no server id while its live echo was missed, so it
    /// is found as its echo would find it. Any other copy lacks one when it came while its server's stanza-ids were not
    /// trusted. That copy is matched by message id, in the entry's direction, and by the entry's sender when received.
    func recordArchiveID(onCopyOf entry: ArchivedEntry, in conversation: Conversation) async throws -> ChatMessage? {
        let stored: ChatMessage? = if conversation.type == .groupchat, entry.meta.isOutgoing {
            try await ownRow(echoedBy: entry.metadata, ofEncrypted: entry.isEncrypted, body: entry.body, conversationID: conversation.id)
        } else if let stanzaID = entry.metadata.stanzaID {
            try await transcripts.findMessages(stanzaID: stanzaID, conversationID: conversation.id).first { stored in
                guard stored.serverID == nil else { return false }
                return entry.meta.isOutgoing ? stored.isOutgoing : stored.isReceived(from: entry.meta.fromJID, as: entry.roomSender)
            }
        } else {
            nil
        }
        guard let stored else { return nil }
        try await recordServerID(entry.serverID, on: stored)
        return stored
    }

    /// Per-entry inputs for building an archived `ChatMessage`.
    struct ArchivedEntry {
        let forwarded: ForwardedMessage
        let body: String
        let isEncrypted: Bool
        let meta: MessageMeta
        let roomSender: RoomSenderIdentity?
        /// The archive's id for the entry.
        let serverID: String
        let metadata: InboundMessageMetadata
        var undecryptableReason: UndecryptableReason?
    }

    /// Builds the persisted `ChatMessage` for an archived entry. A plaintext entry's display-only `htmlBody` goes
    /// through the live paths' styling and mention filters, so a backfilled message renders like a live one. The
    /// archive-path flags leave its body as the raw archived `body` that `convertAndDedup`'s checks compared.
    ///
    /// An archived encrypted entry is built as an undecryptable row with an empty body, which `decryptedRow` fills when
    /// the entry decrypted. It takes no reply or file from outside its encryption (XEP-0420).
    func makeArchivedMessage(_ entry: ArchivedEntry, in conversation: Conversation, accountJID: BareJID) async -> ChatMessage {
        let filterDirection: FilterDirection = entry.meta.isOutgoing ? .outgoing : .incoming
        let cleartext = entry.isEncrypted ? nil : entry.metadata
        let replyFallbackRange = cleartext?.replyFallbackRange(in: entry.forwarded.message.body)
        let filtered: MessageContent? = if entry.isEncrypted {
            nil
        } else {
            await filterBody(
                entry.body, direction: filterDirection, accountJID: accountJID,
                isUnstyled: entry.forwarded.message.isUnstyled,
                allowLinkPreviewFetches: false, allowBodyMutation: false, replyFallbackRange: replyFallbackRange
            )
        }

        return ChatMessage(
            id: UUID(),
            conversationID: conversation.id,
            stanzaID: entry.metadata.stanzaID,
            serverID: entry.serverID,
            fromJID: entry.meta.fromJID,
            roomSender: entry.roomSender,
            body: filtered?.body ?? "",
            htmlBody: filtered?.htmlBody,
            timestamp: entry.forwarded.sentTime,
            isOutgoing: entry.meta.isOutgoing,
            isDelivered: false,
            isEdited: false,
            type: entry.meta.messageType,
            replyToID: cleartext?.replyToID, replyToJID: cleartext?.replyToJID,
            replyFallbackRange: replyFallbackRange,
            isEncrypted: entry.isEncrypted,
            isUndecryptable: entry.isEncrypted,
            undecryptableReason: entry.undecryptableReason,
            attachments: cleartext?.attachments ?? []
        )
    }

    struct MessageMeta {
        let fromJID: String
        let isOutgoing: Bool
        let messageType: String
    }

    private func resolveMessageMeta(
        forwarded: ForwardedMessage,
        conversation: Conversation,
        isOwnRoomEntry: Bool,
        accountJID: BareJID
    ) -> MessageMeta {
        switch conversation.type {
        case .groupchat:
            // MUC: extract nickname from resource part
            let senderNickname: String? = if case let .full(fullJID) = forwarded.message.from {
                fullJID.resourcePart
            } else {
                nil
            }
            return MessageMeta(
                fromJID: senderNickname ?? conversation.jid.description,
                isOutgoing: isOwnRoomEntry,
                messageType: conversation.type.rawValue
            )
        case .chat:
            // 1:1 chat: compare bare JIDs. A room's private chat stores the occupant's nickname either way, as live.
            return MessageMeta(
                fromJID: conversation.occupantNickname ?? forwarded.message.from?.bareJID.description ?? accountJID.description,
                isOutgoing: forwarded.message.from?.bareJID == accountJID,
                messageType: forwarded.message.messageType?.rawValue ?? "chat"
            )
        }
    }

    func findOrCreateConversation(for jid: BareJID, accountID: UUID) async throws -> Conversation {
        let conversations = try await store.fetchConversations(for: accountID)
        if let existing = conversations.first(where: { $0.jid == jid && $0.occupantNickname == nil }) {
            return existing
        }
        return try await createDirectConversation(for: jid, accountID: accountID)
    }

    /// The account's chat with the contact `jid` alone, created when there is none. A room or a room's private chat
    /// at the same address is never it.
    func findOrCreateDirectConversation(for jid: BareJID, accountID: UUID) async throws -> Conversation {
        let conversations = try await store.fetchConversations(for: accountID)
        if let existing = conversations.directChat(with: jid, accountID: accountID) {
            return existing
        }
        return try await createDirectConversation(for: jid, accountID: accountID)
    }

    private func createDirectConversation(for jid: BareJID, accountID: UUID) async throws -> Conversation {
        let conversation = Conversation(
            id: UUID(),
            accountID: accountID,
            jid: jid,
            type: .chat,
            isMuted: false,
            unreadCount: 0,
            encryptionEnabled: OMEMOPreferences.shared.encryptByDefault,
            createdAt: Date()
        )
        try await store.upsertConversation(conversation)
        return conversation
    }

    /// The room's conversation, as `listing` asks for it. While `roomJoinsAreVisits`, a confirmed join changes nothing
    /// about it either.
    func findOrCreateGroupConversation(for room: BareJID, listing: RoomListing, accountID: UUID) async throws -> Conversation {
        let conversations = try await store.fetchConversations(for: accountID)
        let existing = conversations.first { $0.jid == room && $0.type == .groupchat }
        guard case let .list(nickname, occupantID) = listing, !roomJoinsAreVisits else {
            if let existing { return existing }
            return try await createGroupConversation(for: room, isListed: false, nickname: nil, occupantID: nil, accountID: accountID)
        }
        guard let existing else {
            let created = try await createGroupConversation(for: room, isListed: true, nickname: nickname, occupantID: occupantID, accountID: accountID)
            await republishConversations(for: accountID)
            return created
        }
        guard !existing.isListed || existing.roomNickname != nickname || existing.roomOccupantID != occupantID,
              let updated = try await store.updateConversation(existing.id, {
                  $0.isListed = true
                  $0.roomNickname = nickname
                  $0.roomOccupantID = occupantID
              })
        else { return existing }
        if existing.isListed {
            // An open room window reads the cached copy, which under the old nickname would not find the user among the
            // occupants.
            updateCachedConversation(updated)
        } else {
            // A row turned listed may not be cached yet, and the cache only replaces a copy it already holds.
            await republishConversations(for: accountID)
        }
        return updated
    }

    private func createGroupConversation(
        for room: BareJID, isListed: Bool, nickname: String?, occupantID: String?, accountID: UUID
    ) async throws -> Conversation {
        let conversation = Conversation(
            id: UUID(),
            accountID: accountID,
            jid: room,
            type: .groupchat,
            isMuted: false,
            unreadCount: 0,
            roomNickname: nickname,
            roomOccupantID: occupantID,
            isListed: isListed,
            encryptionEnabled: OMEMOPreferences.shared.encryptByDefault,
            createdAt: Date()
        )
        try await store.upsertConversation(conversation)
        return conversation
    }

    private func conversationID(for from: JID, accountID: UUID, occupantNickname: String? = nil) async -> UUID? {
        await conversation(for: from, accountID: accountID, occupantNickname: occupantNickname)?.id
    }

    /// The conversation a receipt, marker or error from `from` speaks about. A room's occupant writes from the room's
    /// address with their nickname as the resource, so what they send belongs to the private chat with them when there
    /// is one, and never to the private chat with another occupant.
    private func conversation(forSender from: JID, accountID: UUID) async -> Conversation? {
        let bareJID = from.bareJID
        var candidates = openConversations.filter { $0.jid == bareJID && $0.accountID == accountID }
        if candidates.isEmpty {
            candidates = await ((try? store.fetchConversations(for: accountID)) ?? []).filter { $0.jid == bareJID }
        }
        if case let .full(sender) = from, let privateChat = candidates.first(where: { $0.occupantNickname == sender.resourcePart }) {
            return privateChat
        }
        return candidates.first { $0.occupantNickname == nil }
    }

    /// Resolves the conversation for a JID, checking in-memory list first then the store.
    private func conversation(for from: JID, accountID: UUID, occupantNickname: String? = nil) async -> Conversation? {
        let bareJID = from.bareJID
        let predicate: (Conversation) -> Bool = {
            $0.jid == bareJID && $0.accountID == accountID &&
                (occupantNickname == nil || $0.occupantNickname == occupantNickname)
        }
        if let cached = openConversations.first(where: predicate) {
            return cached
        }
        if let chatConv = try? await store.fetchConversation(jid: bareJID.description, type: .chat, accountID: accountID, importSourceJID: nil),
           occupantNickname == nil || chatConv.occupantNickname == occupantNickname {
            return chatConv
        }
        if let groupConv = try? await store.fetchConversation(jid: bareJID.description, type: .groupchat, accountID: accountID, importSourceJID: nil),
           occupantNickname == nil || groupConv.occupantNickname == occupantNickname {
            return groupConv
        }
        return nil
    }
}
