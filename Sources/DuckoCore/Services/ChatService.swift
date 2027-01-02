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
    /// (corrections, retractions, reactions, markers), which don't bump `lastMessageDate`.
    public private(set) var messagesRevisions: [UUID: Int] = [:]
    public var onIncomingMessage: ((ChatMessage, Conversation) -> Void)?
    /// Messages that no longer need attention, whether or not they were announced through `onIncomingMessage`.
    public var onMessagesSettled: ((SettledMessages) -> Void)?
    /// A join that created a room, which stays locked until its configuration is submitted. Called once per creating
    /// join, unless a leave or the end of the session cleared the mark before the join was stored.
    public var onRoomCreated: ((_ roomJID: String, _ accountID: UUID) -> Void)?
    /// An invitation the user sent from this device that came back.
    public var onRoomInviteBounced: ((_ bounce: RoomInviteBounce, _ accountID: UUID) -> Void)?
    /// A correction, retraction or reaction that came encrypted and was applied, as the event a plaintext one comes in,
    /// whether a device the user has not trusted sent it, and its account.
    public var onDecryptedAmendment: ((_ event: XMPPEvent, _ isFromUntrustedDevice: Bool, _ accountID: UUID) -> Void)?
    /// A note, as stored, that a contact's message switched encryption on, asked for unencrypted messages or was encrypted
    /// again after such a request, and its conversation.
    public var onEncryptionNote: ((TimelineNote, Conversation) -> Void)?
    /// A conversation and its account whose read position moved because the chat was looked at here.
    var onReadHere: ((_ conversationID: UUID, _ accountID: UUID) -> Void)?
    /// An account whose archives have been read as far as they can be on this connection. A room put off until its join
    /// reports again once its own catch-up ended.
    var onCatchUpEnded: ((_ accountID: UUID) -> Void)?
    /// Called when the catch-up on the account's own archive read all it could, with the messages about calls among it. The
    /// catch-up waits for it, so a host that writes at once has stored their rows by its end.
    var onCallArchiveRead: ((_ callMessages: [ArchivedMessage], CallService.ArchiveCoverage, _ accountID: UUID) async -> Void)?
    /// Called with the messages about calls among a chat's older ones, and returns the rows stored for them.
    var onOlderCallsRead: ((_ callMessages: [ArchivedMessage], _ accountID: UUID) async -> [ChatMessage])?
    public var onHeadlineMessage: (@Sendable (XMPPMessage) -> Void)?
    /// A stored message whose session ended without proof that the server has it, and its conversation. A requested
    /// disconnect waits for it, so it must not disconnect the account itself.
    public var onSendUnconfirmed: (@MainActor (ChatMessage, Conversation) async -> Void)?
    /// Called once an encrypted message to a contact or a room was sent, a file's included, with who cannot read it, also
    /// when that is nobody. The send waits for it. A correction, a retraction or a reaction does not call it, since a new
    /// device never got what they change.
    public var onDevicesLeftOut: (@MainActor (Conversation, LeftOutDevices) async -> Void)?
    /// Whether a message or a file to a contact waits until the user has decided about each new device of the contact
    /// and of their own. Otherwise it waits only when the contact has no approved device, and else goes to the approved
    /// ones and leaves the others out.
    @ObservationIgnored public var asksAboutUndecidedDevices = false

    let store: any PersistenceStore
    let transcripts: any TranscriptStore
    private let filterPipeline: MessageFilterPipeline
    weak var accountService: AccountService?
    private(set) weak var omemoService: OMEMOService?
    /// The `paused` each chat gets once the user stops typing, per account.
    var typingDebounce: [UUID: [ChatRecipient: Task<Void, Never>]] = [:]
    /// The chat state last sent to each chat, per account, so typing sends `composing` once, not on every keystroke.
    var sentChatStates: [UUID: [ChatRecipient: ChatState]] = [:]
    /// The contacts and occupants, per account, whose last message came without a chat state and who get none, across sessions.
    var chatStateSilentPeers: [UUID: Set<ChatRecipient>] = [:]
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
    /// How far each account's catch-up got on its present connection.
    var catchUpProgress: [UUID: CatchUpProgress] = [:]
    /// The messages that wait for a running catch-up, by conversation: those it stored, what the room replayed on join,
    /// what the account's server held for the user, and the live ones that came after them. `messagesWaitingForCatchUp`
    /// tells which of them the chat window leaves out.
    var caughtUpMessages: [UUID: Set<UUID>] = [:]
    /// The arrivals, stored changes and moves of a read position still to be handled.
    var chatQueues: [ChatQueueKey: ChatQueue] = [:]
    /// Per account, the latest position the server holds for each chat, as it told on this connection or as this device
    /// published it.
    var positionsReadElsewhere: [UUID: [JID: DisplayedPosition]] = [:]
    /// Per account, the message of each contact that a displayed marker from another of the user's devices named before it was
    /// stored.
    var markedElsewhere: [UUID: [BareJID: String]] = [:]
    /// Per account, the rooms whose catch-up was put off until their join.
    var deferredRoomCatchUps: [UUID: Set<UUID>] = [:]
    /// Per-account map of the peer's most-recently-seen full-JID resource for live 1:1 chats
    /// (RFC 6121 §5.1 resource locking). Account-scoped — the same bare peer JID can exist under
    /// multiple accounts. Internal routing state, not observed UI state, so kept `private`.
    private var lockedResourcesByAccount: [UUID: [BareJID: String]] = [:]
    /// Arrival sequence (from `nextLockSequence`) of the end of each account's last session, whose messages lock nothing any
    /// more.
    private var sessionEndSequences: [UUID: UInt64] = [:]
    private var nextInboundLockSequence: UInt64 = 0
    /// Chats whose encryption a contact's message is switching on, or back from a request for unencrypted messages,
    /// right now.
    var encryptionSwitchesInFlight: Set<UUID> = []
    /// Conversations whose contact's request for unencrypted messages is being recorded right now.
    var plaintextRequestsInFlight: Set<UUID> = []
    /// The messages whose corrections are being sent right now.
    var correctionsInFlight: Set<UUID> = []
    /// Per account and corrected message, the corrections sent to rooms in the clear from this process, by the stanza ids
    /// their echoes are known by. Kept after the echo, since a gateway to IRC can repeat it line by line.
    var sentCorrections: [UUID: [UUID: [String: SentCorrection]]] = [:]
    /// Per account, the reactions sent from this process, by the stanza id each went out under.
    var sentReactions: [UUID: [String: SentReaction]] = [:]
    /// By message id, the last of the changes to the user's reactions on it that are on their way.
    var reactionToggles: [UUID: Task<Void, Never>] = [:]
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
        sessionEndSequences[accountID] = nextLockSequence()
        lockedResourcesByAccount.removeValue(forKey: accountID)
    }

    /// Returns a monotonic arrival tick. Captured synchronously at an inbound handler's entry (before any
    /// await), since a message can wait to be stored while the contact's resource or the account's session ends.
    func nextLockSequence() -> UInt64 {
        defer { nextInboundLockSequence &+= 1 }
        return nextInboundLockSequence
    }

    /// Learns the peer's resource from an accepted live 1:1 inbound message (plaintext or OMEMO).
    /// A full `from` locks (re-locking when the resource differs; `FullJID` guarantees a non-empty resource);
    /// a bare `from` releases the lock (RFC 6121 §5.1: a message from the bare JID releases it). `sequence` is
    /// the inbound's arrival tick — a learn older than the resource's last unavailable presence or than the end of the
    /// account's session is dropped.
    func learnResourceLock(from: JID, facts: SessionFacts, sequence: UInt64) {
        let accountID = facts.accountID
        // A groupchat/MUC sender (room@conference/nick) must never move the 1:1 lock. Callers route room messages
        // elsewhere, and this guard keeps it so for any caller.
        let bareJID = from.bareJID
        if facts.isRoom { return }
        if let sessionEnd = sessionEndSequences[accountID], sequence < sessionEnd { return }
        let queue = chatQueues[.arrivals(ArrivalPeer(accountID: accountID, jid: bareJID))]
        if case let .full(fullJID) = from, let gone = queue?.goneResources[fullJID.resourcePart], sequence < gone { return }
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
        chatQueues[.arrivals(ArrivalPeer(accountID: accountID, jid: fullJID.bareJID))]?.goneResources[fullJID.resourcePart] = nextLockSequence()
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
    func updateCachedConversation(_ conversation: Conversation) {
        guard let accountID = conversation.accountID,
              let index = conversationsByAccount[accountID]?.firstIndex(where: { $0.id == conversation.id }) else { return }
        conversationsByAccount[accountID]?[index] = conversation
        rebuildOpenConversations()
    }

    /// Drops a single conversation from its owning account's slot and republishes. The no-op
    /// guard keeps the union rebuild off the hot path when the id isn't cached (e.g. a deleted
    /// room that was never open).
    private func removeCachedConversation(id: UUID, accountID: UUID) {
        caughtUpMessages[id] = nil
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
        guard let client = accountService?.connectedClient(for: accountID), let chatModule = await client.module(ofType: ChatModule.self) else {
            throw ChatServiceError.notConnected(accountID)
        }
        let jid = conversation.jid

        let filtered = await filterBody(body, direction: .outgoing, accountID: accountID, fallback: jid, allowBodyMutation: true)
        let stanzaID = client.generateID()
        let trusted = try await trustedDeviceIDsForSend(.content, to: jid, in: conversation, accountID: accountID)
        var reply: MessageReply?
        if let quoted {
            reply = try await messageReply(
                quoting: quoted, by: contactAuthor(of: quoted, with: jid, accountID: accountID), inPlaintext: trusted == nil,
                in: conversation, accountID: accountID
            )
        }
        let wireBody = reply?.body(replying: filtered.body) ?? filtered.body

        let message = ChatMessage(
            id: messageID, conversationID: conversation.id, stanzaID: stanzaID,
            fromJID: jid.description, body: wireBody, htmlBody: filtered.htmlBody,
            timestamp: Date(), isOutgoing: true, isDelivered: false, isEdited: false,
            type: "chat", replyToID: reply?.id, replyToJID: reply?.author.description, replyFallbackRange: reply?.fallbackRange,
            isEncrypted: trusted != nil, attachments: attachments
        )
        try await storeAndSend(message, in: conversation, over: client, accountID: accountID) {
            try await dispatchSend(SendDispatchContext(
                jid: jid, body: wireBody, stanzaID: stanzaID,
                trustedDeviceIDs: trusted?.deviceIDs, accountID: accountID,
                chatModule: chatModule, additionalElements: attachments.map(Self.oobElement) + (reply?.elements ?? [])
            ))
        }
        if let leftOut = trusted?.leftOut { await onDevicesLeftOut?(conversation, leftOut) }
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
        // Only what the chat window shows, or messages that wait for a catch-up would count as read unseen.
        let loaded = try? await fetchShownMessages(for: id, before: nil, limit: Self.loadedMessageCount)
        // A later selection, or the chat going out of view, took over during the load. It owns `messages` now, and
        // this one must not mark a chat read that nobody is looking at any more.
        guard activeConversationID == id else { return }
        messages = loaded ?? []
        // Only bump when the active conversation actually changed: re-selecting
        // the same conversation is a no-op for observers, and the unconditional
        // bump triggered a redundant `windowState.refreshMessages()` round-trip.
        if previousID != id {
            bumpRevision(for: id)
        }
        if let loaded {
            let conversation = openConversations.first { $0.id == id }
            queueReadPosition(atNewestOf: loaded, in: id, accountID: accountID ?? conversation?.accountID)
        }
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
    /// the clear. Leaves a note in the timeline saying so, stamped `messageTime`, the time the chat shows for that
    /// message. Does nothing once the user has switched encryption off or while the contact's request for unencrypted
    /// messages is held.
    func enableEncryptionForContact(in conversation: Conversation, accountID: UUID, messageTime: Date) async {
        let conversationID = conversation.id
        // Catch-up loads the account's conversations only once its whole archive is read, so a chat it found or made
        // may not be loaded yet. The passed copy then stands in.
        let conversation = current(conversation)
        // A live message and one from the archive can both get here before the first one's switch is stored. Only the first
        // goes on: the other would leave a note of its own.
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
            try await appendEncryptionNote(TimelineNote(conversationID: conversationID, timestamp: messageTime, kind: .encryptionEnabledByContact), in: conversation)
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

    func sendDisplayedMarkerIfNeeded(for message: ChatMessage, in conversation: Conversation, accountID: UUID) async {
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

    /// How the stored room was destroyed, or nil when it is not marked. Joining the address of a marked room could create
    /// it anew.
    public func storedDestruction(of room: BareJID, accountID: UUID) async throws -> RoomDestruction? {
        try await roomService.storedDestruction(of: room, accountID: accountID)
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
        guard let client = accountService?.connectedClient(for: accountID), let mucModule = await client.module(ofType: MUCModule.self) else {
            throw ChatServiceError.notConnected(accountID)
        }
        let room = conversation.jid

        var reply: MessageReply?
        if let quoted {
            reply = try await messageReply(
                quoting: quoted, by: roomAuthor(of: quoted, in: room, accountID: accountID), inPlaintext: !conversation.encryptionEnabled,
                in: conversation, accountID: accountID
            )
        }
        let filtered = await filterBody(body, direction: .outgoing, accountID: accountID, fallback: room, allowBodyMutation: true)
        let wireBody = reply?.body(replying: filtered.body) ?? filtered.body

        let stanzaID = client.generateID()
        // Resolve encryption before persisting so a "no trusted devices" throw leaves nothing persisted
        // (mirrors 1:1).
        let prepared = try await prepareGroupMessage(
            .content, room: room, body: wireBody, conversation: conversation,
            additionalElements: attachments.map(Self.oobElement) + (reply?.elements ?? [])
        )
        if let quoted {
            // It can have been retracted while the message was prepared.
            try await requireNotRetracted(quoted, in: conversation, accountID: accountID)
        }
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
        if let leftOut = prepared.leftOut { await onDevicesLeftOut?(conversation, leftOut) }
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
    /// account is not connected, when no membership is known. A room marked destroyed reads so whenever the user is
    /// neither in it nor joining it, a refused join included.
    public func roomMembership(forRoomJIDString jidString: String, accountID: UUID) -> RoomMembership? {
        guard case .connected = accountService?.connectionStates[accountID] else { return nil }
        let membership = roomService.membership(forRoomJIDString: jidString, accountID: accountID)
        guard membership != .joined, membership != .joining, let room = BareJID.parse(jidString),
              let destruction = conversationsByAccount[accountID]?.first(where: { $0.jid == room && $0.type == .groupchat })?.roomDestruction
        else { return membership }
        return .destroyed(destruction)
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

    /// Sets the room's topic, which an empty `subject` clears. It returns once the room confirms the change and throws
    /// the room's refusal. It also returns when the room gives no answer within a few seconds or the connection drops,
    /// which leaves the outcome unknown.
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

    /// Destroys the room for everyone and marks it destroyed. `AppEnvironment.destroyRoom` also turns off its bookmark's
    /// auto-join and takes it off the list.
    public func destroyRoom(jid: BareJID, reason: String? = nil, accountID: UUID) async throws {
        try await roomService.destroyRoom(jid: jid, reason: reason, accountID: accountID)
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
        /// The message replied to, corrected, retracted or reacted to is not in the conversation it is sent in.
        case messageNotInConversation
        /// The message to correct, to react to or to reply to has been retracted since.
        case messageRetracted
        /// Another device's correction encrypted the message while one was about to go out, or went out, in the clear.
        case messageEncryptedMeanwhile
        /// An earlier correction of the message is still being sent.
        case correctionInFlight
        /// The message takes no reaction, as `canReact(to:in:accountID:)` tells.
        case reactionsUnavailable
        /// The server or the recipient refused the reaction before it was stored.
        case reactionRefused(ReactionEncryption)
        /// The reaction would have gone out in the clear from an encrypted chat, which the user was not told before.
        case reactionNotEncrypted
        /// What was to be added is not one emoji.
        case notAnEmoji
        /// The room lists the emoji it takes, without this one.
        case emojiNotAllowed(String)
        case timeout
        /// The archive cannot be read until its features, and in a room the user's own occupant id, are known.
        case archiveNotReady
        /// The room refused its archive to the user, who had not joined it. Joining may open the archive.
        case archiveNeedsJoin(XMPPStanzaError)
        /// The archive answered with a page it marks unstable (XEP-0313), whose entries may still change, so none was
        /// stored.
        case unstableArchive
        /// Conversation has encryption enabled but the peer's device list holds no devices: the peer has no OMEMO, or
        /// lists none. Surfaced to the UI so the composer text is retained instead of silently downgrading to
        /// plaintext.
        case omemoNoLocalDevices(conversationJID: BareJID)
        /// Conversation has encryption enabled and the user refused every device the peer lists.
        case omemoNoTrustedDevices(conversationJID: BareJID)
        /// Encryption enabled, and the user has yet to decide about the devices named before the message can go out. In a
        /// room these are the members', none of whom has an approved device.
        case undecidedDevices(conversationJID: BareJID, UndecidedDevices)
        /// Encryption enabled but the device list of the peer, or of one room member, could not be read.
        case omemoDeviceListUnavailable(conversationJID: BareJID)
        /// Encryption enabled but OMEMO service unavailable (not connected, module rebuild in progress).
        /// Thrown from both 1:1 and group send paths; the parameter is `conversationJID` (peer or room).
        case omemoServiceUnavailable(conversationJID: BareJID)
        /// Group conversation has encryption enabled but every occupant
        /// resolves to `omemoNoLocalDevices` or `omemoNoTrustedDevices`, or has undecided devices without a usable key.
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
            case .messageEncryptedMeanwhile: "Another device has just encrypted this message. Try again."
            case .correctionInFlight: "An earlier edit of this message is still being sent"
            case .reactionsUnavailable: "This message does not take reactions"
            case let .reactionRefused(encryption): encryption == .missing ? "The reaction was refused. It was not encrypted." : "The reaction was refused"
            case .reactionNotEncrypted: "\(ChatService.unencryptedReactionNotice). React again to send it anyway."
            case .notAnEmoji: "A reaction is a single emoji"
            case let .emojiNotAllowed(emoji): "The room does not take \(emoji) as a reaction"
            case .timeout: "The room did not confirm the join in time"
            case .archiveNotReady: "The archive isn't ready to read yet. Try again shortly."
            case let .archiveNeedsJoin(refusal): refusal.errorDescription
            case .unstableArchive: "The server's archive is still settling. Try again shortly."
            case .omemoNoLocalDevices:
                "Cannot send: the contact has no OMEMO devices on their device list. They may not have OMEMO set up."
            case .omemoNoTrustedDevices:
                "Cannot send: none of the contact's devices is trusted. Trust one of them first."
            case .undecidedDevices:
                "Cannot send: you have not decided yet which devices may read your messages. Decide about the devices first."
            case .omemoDeviceListUnavailable:
                "Cannot send: the list of devices to encrypt for could not be read. Try again shortly."
            case .omemoServiceUnavailable:
                "Cannot send: encryption service unavailable. Try reconnecting."
            case .omemoNoTrustedDevicesInRoom:
                "Cannot send: none of the members' devices is trusted. To trust one, open Device Fingerprints in a chat with that member."
            case .omemoRoomNotNonAnonymous:
                "Cannot send: the room hides its members' addresses, so the message cannot be encrypted for them."
            case .roomMemberListUnavailable:
                "Cannot send: the room doesn't let you see its members, so the message cannot be encrypted for all of them."
            case let .plaintextRequested(requester, reason):
                "Cannot send: \(PlaintextRequest.summary(requester: requester, reason: reason)). Switch encryption off to send unencrypted."
            case let .roomJoinRefused(_, refusal): refusal.displayText
            case .nicknameInUse: "That nickname is taken in this room."
            case .roomBusy: "The room is still being joined, or its bookmarks are loading. Try again in a moment."
            case .notInRoom: "You are not in the room, so nothing was sent."
            }
        }
    }

    // MARK: - Event Handling

    func handleEvent(_ event: XMPPEvent, accountID: UUID) async {
        switch event {
        case let .messageReceived(message): await handleMessageReceived(message, accountID: accountID)
        case let .messageCarbonReceived(forwarded): await handleCarbon(forwarded, accountID: accountID, isOutgoing: false)
        case let .messageCarbonSent(forwarded): await handleCarbon(forwarded, accountID: accountID, isOutgoing: true)
        case let .deliveryReceiptReceived(messageID, from):
            await handleDeliveryReceipt(messageID: messageID, from: from, accountID: accountID)
        case let .chatMarkerReceived(messageID, markerType, from):
            await handleChatMarker(messageID: messageID, type: markerType, from: from, accountID: accountID)
        case let .chatStateChanged(from, chatState, type):
            handleChatStateChanged(from: from, state: chatState, messageType: type, accountID: accountID)
        case let .messageCorrected(_, _, _, _, _, message, author), let .messageRetracted(_, _, _, message, author), let .messageReacted(_, _, message, author):
            await handleMessageAmended(message, roomAuthor: author, accountID: accountID)
        case let .messageModerated(_, _, _, _, message): await handleMessageAmended(message, roomAuthor: nil, accountID: accountID)
        case let .messageError(id, from, error): await handleMessageError(messageID: id, errorText: error.displayText, from: from, accountID: accountID)
        case let .rosterUpdated(update):
            // Also when the server refused the roster, since the session goes on without it.
            if update.origin == .initial { startTask { await $0.syncRecentHistory(accountID: accountID) } }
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
        case let .roomInviteBounced(room, invitee, error): onRoomInviteBounced?(RoomInviteBounce(room: room, invitee: invitee, error: error), accountID)
        case let .roomMessageReceived(message, author): await handleRoomMessageReceived(message, author: author, accountID: accountID)
        case let .mucPrivateMessageReceived(message, author): await handleMUCPrivateMessageReceived(message, author: author, accountID: accountID)
        case let .omemoEncryptedMessageReceived(message, outcome, author):
            await omemoService?.handleEncryptedMessageReceived(message, outcome: outcome, roomAuthor: author, accountID: accountID)
        case let .roomDestroyed(room, reason, venue): await roomService.noteRoomDestroyed(room: room, destruction: RoomDestruction(reason: reason, replacement: venue), accountID: accountID)
        case let .mucSelfPingFailed(room, reason): await roomService.handleMUCSelfPingFailed(room: room, reason: reason, accountID: accountID)
        case let .roomJoinRefused(room, nickname, error): await roomService.handleRoomJoinRefused(room: room, nickname: nickname, error: error, accountID: accountID)
        case .connected: roomService.clearPendingLeaves(accountID: accountID)
        case .streamResumed: roomService.handleStreamResumed(accountID: accountID)
        case let .disconnected(reason): await handleDisconnect(reason: reason, accountID: accountID)
        case .authenticationFailed, .plainSignInRefused,
             .presenceReceived, .iqReceived,
             .presenceSubscriptionRequest, .presenceSubscriptionApproved, .presenceSubscriptionRevoked,
             .archivedMessagesLoaded, .messageAcknowledged,
             .pepItemsPublished, .pepItemsRetracted, .vcardAvatarHashReceived,
             .jingleFileTransferReceived, .jingleFileTransferCompleted,
             .jingleFileTransferFailed, .jingleFileTransferProgress,
             .jingleChecksumReceived, .callSessionChanged,
             .blockListLoaded, .contactBlocked, .contactUnblocked,
             .omemoDeviceListReceived, .omemoSessionEstablished, .omemoSessionAdvanced, .omemoRecipientsPartial, .omemoSetupChanged,
             .oobIQOfferReceived:
            break
        }
    }

    /// Clears the blip-safe live state (locks/typing/rooms) on every disconnect, scoped to the disconnecting
    /// account so a global `removeAll` can't erase other still-connected accounts' rooms. Drops pending invites
    /// and pending leaves only on intentional `.requested` teardown; a `streamError`/`connectionLost`/`redirect`
    /// blip preserves them. No catch-up will end on the connection any more, so what waited for it shows.
    private func handleDisconnect(reason: DisconnectReason, accountID: UUID) async {
        if case .requested = reason {
            purgeAccount(accountID)
        } else {
            clearLiveChatState(for: accountID)
        }
        await showCaughtUpMessages(accountID: accountID)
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

    /// Records the receipt or chat marker that the contact sent in `element`, if it holds one.
    private func handleCarbonReceiptOrMarker(_ element: DuckoXMPP.XMLElement, from: JID, accountID: UUID) async {
        if let received = element.child(named: "received", namespace: XMPPNamespaces.receipts),
           let messageID = received.attribute("id") {
            await handleDeliveryReceipt(messageID: messageID, from: from, accountID: accountID)
            return
        }
        for markerType in ChatMarkerType.allCases {
            if let marker = element.child(named: markerType.rawValue, namespace: XMPPNamespaces.chatMarkers),
               let messageID = marker.attribute("id") {
                await handleChatMarker(messageID: messageID, type: markerType, from: from, accountID: accountID)
                return
            }
        }
    }

    private func handleChatStateChanged(from: JID, state: ChatState, messageType: XMPPMessage.MessageType, accountID: UUID) {
        typingStates[accountID, default: [:]][from.bareJID] = state
        guard messageType != .groupchat else { return }
        learnChatStateUse(of: chatStatePeer(from, accountID: accountID), uses: true, accountID: accountID)
    }

    private func handleMessageError(messageID: String?, errorText: String, from: JID, accountID: UUID) async {
        guard let messageID, await !undoReaction(sentAs: messageID, refusedBy: from, accountID: accountID),
              let conversationID = await conversation(forSender: from, accountID: accountID)?.id,
              await amendSentMessage(stanzaID: messageID, in: conversationID, {
                  TranscriptAmendment(action: .error, targetMessageID: $0, errorText: errorText)
              })
        else { return }
        await messagesChanged(in: conversationID)
    }

    /// The user's nickname in the room of `facts`, which the room confirmed. The room module's confirmed nickname comes
    /// first, and the stored one stands in, such as while a join waits. Only the room's confirmations write the stored
    /// nickname: a join and the user's own nickname change.
    func ownNickname(facts: SessionFacts) async -> String? {
        if let nickname = facts.confirmedNickname { return nickname }
        let stored = try? await store.fetchConversation(jid: facts.peer.description, type: .groupchat, accountID: facts.accountID, importSourceJID: nil)
        return stored?.roomNickname
    }

    /// Files a room's message, which `author` sent as the room's module saw it.
    private func handleRoomMessageReceived(_ xmppMessage: XMPPMessage, author: RoomAuthorIdentity?, accountID: UUID) async {
        let metadata = InboundMessageMetadata(xmppMessage)
        guard await !showsEncryptionNotice(for: xmppMessage, inRoom: true, roomAuthor: author, accountID: accountID), let from = xmppMessage.from else { return }

        // Accept messages with body or OOB attachments
        let body = xmppMessage.body ?? metadata.attachments.first?.url
        guard let body else { return }

        let room = from.bareJID
        let arrival = roomArrival(of: xmppMessage, in: room, accountID: accountID)
        let facts = sessionFacts(for: room, accountID: accountID)
        let sender = if case let .full(occupant) = from { occupant.resourcePart } else { room.description }
        let message = PlaintextArrival(
            stanza: xmppMessage, metadata: metadata, body: body, sender: sender,
            roomSender: author.map(RoomSenderIdentity.init), serverID: trustedServerID(in: metadata, trustedBy: facts.roomStanzaIDAuthority),
            sentTime: arrival.sentTime
        )
        await takeUpArrival(from: room, accountID: accountID) { [self] in
            await storeRoomMessage(message, from: author, arrival: arrival, facts: facts)
        }.value
    }

    private func storeRoomMessage(
        _ message: PlaintextArrival, from author: RoomAuthorIdentity?, arrival: RoomArrival, facts: SessionFacts
    ) async -> ArrivalAnnouncement? {
        let (room, accountID) = (facts.peer, facts.accountID)
        let (metadata, body, serverID) = (message.metadata, message.body, message.serverID)
        // The room echoes the user's own messages. One this device sent was stored when it was sent. One from another
        // device is stored here, unless a copy of it is stored already.
        let isOwn = await isOwnRoomEcho(
            message.stanza, body: body, author: author, sentAt: arrival.stampedTime, facts: facts
        )
        if isOwn, let ownRow = await ownRow(echoedBy: metadata, body: body, sentAt: arrival.stampedTime, in: room, accountID: accountID) {
            try? await recordEcho(of: ownRow, serverID: serverID)
            return nil
        }

        // Joining stores the room first, so a room without a conversation is one the user is not in, or one whose history
        // was deleted meanwhile. Its message creates none.
        guard let conversation = try? await store.fetchConversation(jid: room.description, type: .groupchat, accountID: accountID, importSourceJID: nil)
        else { return nil }

        let ids = MessageIDs(
            serverID: serverID, stanzaID: isOwn ? metadata.originOrStanzaID : metadata.stanzaID,
            sentTime: isOwn ? arrival.stampedTime : arrival.sentTime
        )
        if !isOwn {
            // Before the user's own message is looked for, so another occupant's message that is replayed never confirms it.
            if await isStoredRoomMessage(ids, from: message.sender, as: author, in: conversation.id) { return nil }
            if arrival.isJoinHistory, let serverID,
               await confirmOwnMessage(
                   echoedBy: metadata, body: body, sentAt: arrival.sentTime, serverID: serverID, in: conversation
               ) {
                return nil
            }
        }

        var message = message
        message.isOutgoing = isOwn
        let sender = message.sender
        return await storeReceivedMessage(
            transcriptRow(for: message, in: conversation, accountID: accountID), in: conversation, accountID: accountID,
            isReplayed: arrival.isJoinHistory, counts: arrival.counts,
            unlessStored: { [self] in
                if isOwn {
                    await isStoredOwnRoomMessage(ids, metadata, body: body, in: conversation)
                } else {
                    await isStoredRoomMessage(ids, from: sender, as: author, in: conversation.id)
                }
            }
        )
    }

    /// Files a room's private message, which `author` sent as the room's module saw it. One encrypted in a way this
    /// device cannot read is skipped, since `handleMessageReceived` shows its notice, as it does for a 1:1 message.
    private func handleMUCPrivateMessageReceived(_ xmppMessage: XMPPMessage, author: RoomAuthorIdentity?, accountID: UUID) async {
        guard xmppMessage.unreadableEncryption == nil, let from = xmppMessage.from, case let .full(fullJID) = from else { return }

        let metadata = InboundMessageMetadata(xmppMessage)
        let body = xmppMessage.body ?? metadata.attachments.first?.url
        guard let body else { return }
        let arrival = directArrival(of: xmppMessage, accountID: accountID)
        // The account's archive stamps it, so catch-up knows its archived copy.
        let serverID = trustedServerID(in: metadata, trustedBy: accountStanzaIDAuthority(accountID: accountID))
        let message = PlaintextArrival(
            stanza: xmppMessage, metadata: metadata, body: body, sender: fullJID.resourcePart, roomSender: author.map(RoomSenderIdentity.init),
            serverID: serverID, sentTime: arrival.sentTime
        )
        await takeUpArrival(from: fullJID.bareJID, accountID: accountID) { [self] in
            await storePrivateMessage(message, from: fullJID, as: author, isHeld: arrival.isHeld, accountID: accountID)
        }.value
    }

    private func storePrivateMessage(
        _ message: PlaintextArrival, from occupant: FullJID, as author: RoomAuthorIdentity?, isHeld: Bool, accountID: UUID
    ) async -> ArrivalAnnouncement? {
        let conversation: Conversation
        do {
            conversation = try await findOrCreateMUCPMConversation(for: occupant.bareJID, nickname: occupant.resourcePart, accountID: accountID)
        } catch {
            log.warning("Failed to create MUC PM conversation: \(error)")
            log.debug("The MUC PM conversation that failed is with \(occupant)")
            return nil
        }
        let ids = MessageIDs(serverID: message.serverID, stanzaID: message.metadata.stanzaID, sentTime: message.sentTime)
        return await storeReceivedMessage(
            transcriptRow(for: message, in: conversation, accountID: accountID), in: conversation, accountID: accountID, isHeld: isHeld,
            didStore: { [self] in
                learnChatStateUse(of: .occupant(occupant), from: message.stanza, accountID: accountID)
            },
            unlessStored: { [self] in
                await isStoredRoomMessage(ids, from: occupant.resourcePart, as: author, in: conversation.id)
            }
        )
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
        return try await store.findOrInsertConversation(conversation)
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
        await receiveMessage(message, in: conversation, accountID: accountID)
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

    /// Publishes the account's conversations as the store has them. A failed fetch leaves what is published as it is.
    func republishConversations(for accountID: UUID) async {
        guard let fetched = try? await store.fetchConversations(for: accountID) else { return }
        setConversations(fetched, for: accountID)
    }

    /// Removes the room's conversation: its transcript, its store record, and the cached `openConversations` (which the
    /// contact list and chat tabs observe).
    ///
    /// The transcript goes before the record, so that a failed transcript delete leaves the record in place, and the
    /// account purge (`deleteTranscriptsForAccount`) can still find the transcript.
    ///
    /// The transcript is deleted again after the record, for a message stored in between. A message recorded later
    /// finds no record and deletes what it stored (`recordStoredMessage`). The first error ends the deletion, so when
    /// the second transcript delete fails, that message may be left without a record.
    func deleteRoomConversation(jid room: BareJID, accountID: UUID) async throws {
        guard let conversation = try await store.fetchConversation(jid: room.description, type: .groupchat, accountID: accountID, importSourceJID: nil)
        else { return }
        try await transcripts.deleteTranscripts(for: conversation.id)
        try await store.deleteConversation(conversation.id)
        removeCachedConversation(id: conversation.id, accountID: accountID)
        try await transcripts.deleteTranscripts(for: conversation.id)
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
        positionsReadElsewhere[accountID] = nil
        markedElsewhere[accountID] = nil
    }

    /// Drops what a disconnect keeps of a deleted account: its published conversations and which of its peers send no
    /// chat states. The messages it still had on their way go too, as do the arrivals not taken up yet and the records
    /// of the reactions and corrections it sent.
    func forgetAccount(_ accountID: UUID) {
        removeOutstandingSends(accountID: accountID)
        dropQueuedOperations(accountID: accountID)
        catchUpProgress[accountID] = nil
        sentReactions[accountID] = nil
        sentCorrections[accountID] = nil
        sessionEndSequences[accountID] = nil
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
        let body: String?
        let additionalElements: [DuckoXMPP.XMLElement]
        let isEncrypted: Bool
        /// Who cannot read the message. Nil when OMEMO does not apply, and for a change of a message.
        var leftOut: LeftOutDevices?
    }

    /// Resolves OMEMO for a group message and prepares the wire payload without sending. An encrypted one goes to
    /// `groupRecipients`, and none is prepared where that throws.
    func prepareGroupMessage(
        _ kind: EncryptedSendKind, room: BareJID, body: String,
        conversation: Conversation, additionalElements: [DuckoXMPP.XMLElement]
    ) async throws -> PreparedGroupMessage {
        guard conversation.encryptionEnabled, let accountID = conversation.accountID else {
            return PreparedGroupMessage(body: body, additionalElements: additionalElements, isEncrypted: false)
        }
        let (recipients, leftOut) = try await groupRecipients(kind, in: conversation, accountID: accountID)
        let stanza = try await encryptedGroupStanza(
            Self.envelopeContent(body: body, additionalElements, isMarkable: true), in: room, for: recipients, accountID: accountID
        )
        return PreparedGroupMessage(body: stanza.body, additionalElements: stanza.elements, isEncrypted: true, leftOut: leftOut)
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
    /// path shares one place to set direction, account JID, `isUnstyled`, and the safety flags (rather than each site
    /// rebuilding `MessageContent`/`FilterContext` and risking a forgotten flag). Pass `allowBodyMutation` only for a text
    /// this device is about to send.
    func filterBody(
        _ body: String,
        direction: FilterDirection,
        accountID: UUID,
        fallback: BareJID,
        isUnstyled: Bool = false,
        isEncrypted: Bool = false,
        attachments: [Attachment] = [],
        allowBodyMutation: Bool = false,
        replyFallbackRange: Range<Int>? = nil
    ) async -> MessageContent {
        // No preview is fetched for an encrypted body's links.
        await filterBody(
            body, direction: direction, accountJID: accountJID(for: accountID, fallback: fallback), isUnstyled: isUnstyled,
            allowLinkPreviewFetches: !isEncrypted, attachments: attachments, allowBodyMutation: allowBodyMutation,
            replyFallbackRange: replyFallbackRange
        )
    }

    private func filterBody(
        _ body: String,
        direction: FilterDirection,
        accountJID: BareJID,
        isUnstyled: Bool = false,
        allowLinkPreviewFetches: Bool = true,
        attachments: [Attachment] = [],
        allowBodyMutation: Bool = false,
        replyFallbackRange: Range<Int>? = nil
    ) async -> MessageContent {
        // A reply's body is kept as it came, so the range of its quote still fits it. The display-only HTML and the
        // links to preview are those of the reply's own text.
        if let replyFallbackRange {
            var content = await filterBody(
                body.removingUnicodeScalars(at: replyFallbackRange), direction: direction, accountJID: accountJID,
                isUnstyled: isUnstyled, allowLinkPreviewFetches: allowLinkPreviewFetches, attachments: attachments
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
            allowBodyMutation: allowBodyMutation,
            pictureAddresses: attachments.pictureAddresses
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
        guard !isAboutCall(xmppMessage, accountID: accountID) else { return }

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

        let lockSequence = nextLockSequence()
        let arrival = directArrival(of: xmppMessage, accountID: accountID)
        let facts = sessionFacts(for: fromJID, accountID: accountID)
        // XEP-0359 mod_mam stanza-id — preferred dedup key (globally unique within the user's archive,
        // unlike per-sender `stanzaID`). See `trustedServerID` for the §3 `by`-filter trust contract.
        let message = PlaintextArrival(
            stanza: xmppMessage, metadata: metadata, body: body, sender: fromJID.description,
            serverID: trustedServerID(in: metadata, trustedBy: facts.accountStanzaIDAuthority), sentTime: arrival.sentTime
        )
        await takeUpArrival(from: fromJID, accountID: accountID) { [self] in
            guard let conversation = try? await findOrCreateConversation(for: fromJID, accountID: accountID) else { return nil }
            return await storeReceivedMessage(
                transcriptRow(for: message, in: conversation, accountID: accountID), in: conversation, accountID: accountID, isHeld: arrival.isHeld,
                didStore: { [self] in
                    // RFC 6121 §5.1: lock the conversation to the peer's most recent full resource. Only a message that was
                    // stored does, so bodyless chat-state-only, duplicate, or stream-replayed stanzas can't move the lock.
                    // Only accepted live 1:1 inbound moves the lock — MAM ingest, carbons, and MUC PMs are deliberately excluded.
                    learnResourceLock(from: from, facts: facts, sequence: lockSequence)
                    learnChatStateUse(of: .contact(fromJID), from: xmppMessage, accountID: accountID)
                },
                unlessStored: { [self] in
                    await isStoredIncoming(serverID: message.serverID, stanzaID: metadata.stanzaID, from: fromJID, in: conversation.id)
                }
            )
        }.value
    }

    /// Files a carbon's message, or applies the change it carries, among what arrives from its peer: the recipient of a sent
    /// one, else the sender. A receipt or marker in it is taken up at once.
    private func handleCarbon(_ forwarded: ForwardedMessage, accountID: UUID, isOutgoing: Bool) async {
        let message = forwarded.message
        guard message.messageType != .groupchat, message.messageType != .error, !isAboutCall(message, accountID: accountID),
              let peer = isOutgoing ? message.to : message.from else { return }
        let jid = peer.bareJID

        // Classified before any cleartext child is read, since next to an encrypted payload those children are not
        // covered by the encryption.
        if message.isEncrypted {
            await omemoService?.handleEncryptedCarbon(forwarded, isOutgoing: isOutgoing, accountID: accountID)
            return
        }

        let roomAuthor = carbonRoomAuthor(of: message, chatWith: peer, accountID: accountID)
        let sentTime = forwarded.sentTime
        let facts = sessionFacts(for: jid, accountID: accountID)
        let filing = takeUpArrival(from: jid, accountID: accountID) { [self] in
            if await applyAmendment(
                carriedBy: message, chatWith: peer, sentAt: sentTime, roomAuthor: roomAuthor, isDecrypted: false, facts: facts
            ) {
                return nil
            }
            return await storeCarbonBody(message, sentAt: sentTime, roomAuthor: roomAuthor, facts: facts, isOutgoing: isOutgoing)
        }

        // Carbon-forwarded stanzas bypass ReceiptsModule dispatch, so parse XML directly.
        if !isOutgoing {
            await handleCarbonReceiptOrMarker(message.element, from: .bare(jid), accountID: accountID)
        } else if let displayedID = Self.idMarkedDisplayed(by: message) {
            // A displayed marker reads the chat. Any other marker or receipt acknowledges the contact's message, and says
            // nothing about the user's own.
            await applyDisplayedMarkerSentElsewhere(naming: displayedID, inChatWith: jid, accountID: accountID)
        }
        await filing.value
    }

    /// Stores a carbon after classification, keeping direction-specific filtering and trust here. It is filed in the
    /// chat with its peer, the private chat when that is a room's occupant. An invite shows as an event of its own live,
    /// so it is never filed in a chat. Neither is a private message carrying muc#user from a room the user has no chat
    /// with. One without muc#user from such a room looks like a contact's message, so it is filed in a 1:1 chat with
    /// the room's address. A private message's sender is `roomAuthor`, as the carbon showed it.
    private func storeCarbonBody(
        _ stanza: XMPPMessage, sentAt sentTime: Date, roomAuthor: RoomAuthorIdentity?, facts: SessionFacts, isOutgoing: Bool
    ) async -> ArrivalAnnouncement? {
        let accountID = facts.accountID
        let metadata = InboundMessageMetadata(stanza)
        guard !stanza.carriesInvite, let body = stanza.body ?? metadata.attachments.first?.url, let peer = isOutgoing ? stanza.to : stanza.from,
              let chat = await chat(with: peer, accountID: accountID, opensDirectChat: !stanza.hasClassifiedEvent)
        else { return nil }
        let jid = peer.bareJID
        let nickname = chat.occupant?.resourcePart
        // XEP-0359 trust-filtered (see `trustedServerID`). Catch-up knows the archived copy by it.
        let serverID = trustedServerID(in: metadata, trustedBy: facts.accountStanzaIDAuthority)

        let message = await transcriptRow(
            for: PlaintextArrival(
                stanza: stanza, metadata: metadata, body: body, sender: nickname ?? jid.description,
                roomSender: chat.occupant == nil ? nil : roomAuthor.map(RoomSenderIdentity.init), serverID: serverID, isOutgoing: isOutgoing,
                sentTime: sentTime
            ),
            in: chat.conversation, accountID: accountID
        )
        let conversationID = chat.conversation.id
        let ids = MessageIDs(serverID: serverID, stanzaID: metadata.stanzaID, sentTime: message.timestamp)
        return await storeReceivedMessage(message, in: chat.conversation, accountID: accountID, didStore: { [self] in
            guard !isOutgoing else { return }
            learnChatStateUse(of: chat.occupant.map(ChatRecipient.occupant) ?? .contact(jid), from: stanza, accountID: accountID)
        }, unlessStored: { [self] in
            if isOutgoing {
                await isStoredSent(ids, in: chat.conversation, accountID: accountID)
            } else if let nickname {
                await isStoredRoomMessage(ids, from: nickname, as: roomAuthor, in: conversationID)
            } else {
                await isStoredIncoming(serverID: serverID, stanzaID: metadata.stanzaID, from: jid, in: conversationID)
            }
        })
    }

    /// Returns `true` if the raw `.messageReceived` stanza should be skipped because a classified event handles it.
    private func shouldSkipRawMessage(_ message: XMPPMessage, accountID: UUID) -> Bool {
        if message.hasClassifiedEvent { return true }
        // A room private message without a muc#user element, handled by .mucPrivateMessageReceived
        guard message.messageType == .chat || message.messageType == .normal, let from = message.from, case .full = from else { return false }
        return isRoom(from.bareJID, accountID: accountID)
    }

    /// Whether `jid` is a room the account is in or joining, or has a loaded chat with. `ducko room join` only visits a
    /// room and stores it without loading it, so there only the room module knows the room.
    func isRoom(_ jid: BareJID, accountID: UUID) -> Bool {
        accountService?.roomModule(for: accountID)?.isInRoom(jid) == true || openConversations.room(with: jid, accountID: accountID) != nil
    }

    public func loadMessages(for conversationID: UUID) async -> [ChatMessage] {
        await (try? fetchMessageHistory(for: conversationID, before: nil, limit: Self.loadedMessageCount)) ?? []
    }

    /// How many of a chat's newest messages are loaded when it comes into view.
    private static let loadedMessageCount = 50

    public func fetchMessageHistory(
        for conversationID: UUID,
        before: Date?,
        limit: Int
    ) async throws -> [ChatMessage] {
        let messages = try await transcripts.fetchMessages(for: conversationID, before: before, limit: limit)
        return await resolvingTrust(in: messages.reversed())
    }

    /// The chat's newest messages before `before` that its window shows, oldest first: all but those that wait for a running
    /// catch-up, which show together once it ends.
    public func fetchShownMessages(for conversationID: UUID, before: Date?, limit: Int) async throws -> [ChatMessage] {
        let fetched = try await fetchMessageHistory(for: conversationID, before: before, limit: limit + messagesWaitingForCatchUp(in: conversationID).count)
        // Looked up after the fetch, so one stored meanwhile is left out too.
        let waiting = messagesWaitingForCatchUp(in: conversationID)
        return Array(fetched.filter { !waiting.contains($0.id) }.suffix(limit))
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
        try await resolvingTrust(in: transcripts.matchingMessages(query, in: day.conversationID, on: day.date))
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
        try await resolvingTrust(in: transcripts.fetchMessages(for: conversationID, on: date))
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
        let archiveRead = await archiveRead(
            of: conversation, roomSupportsOccupantIDs: roomSupportsOccupantIDs, isCatchUp: false,
            countsSince: missedStartForOlderHistory(of: conversation, accountID: accountID), accountID: accountID
        )
        let endISO = before.map { $0.formatted(.iso8601) }

        let to: BareJID? = conversation.type == .groupchat ? conversation.jid : nil
        let with: BareJID? = conversation.type == .groupchat ? nil : jid
        // The last page of the range is the one adjacent to `before`. A page can hold nothing to add, only duplicates
        // and entries without a body, while the archive goes on before it. A correction, retraction or reaction can come a
        // page before the message it names, so it waits for the pages before it, and is dropped when the fetch ends first.
        var page = MAMModule.RSMBefore.lastPage
        var added: [ChatMessage] = []
        var waiting: [MessageAmendment] = []
        var amendedIDs: Set<UUID> = []
        for _ in 0 ..< Self.maxServerHistoryPages {
            let query = MAMModule.Query(to: to, with: with, end: endISO, before: page, max: limit)
            let (archived, fin) = try await historyPage(query, of: conversation, from: mamModule, accountID: accountID)
            guard fin.isStable else { throw ChatServiceError.unstableArchive }
            var read = archiveRead
            read.decrypted = await decryptedEntries(of: archived, in: conversation, read: read, accountID: accountID) { [weak accountService] in
                accountService?.connectedClient(for: accountID) === client
            }
            let converted = try await convertAndDedup(
                archived: archived, conversation: conversation, read: read, accountJID: accountJID, accountID: accountID
            )
            added = converted.messages + added
            if archiveRead.countsSince != nil, !converted.messages.isEmpty {
                // What was missed is counted. A catch-up that finds it stored already would not publish that.
                await republishConversations(for: accountID)
            }
            let applied = await applyArchivedAmendments(waiting + converted.amendments, in: conversation, accountID: accountID)
            waiting = applied.waiting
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

    /// `messages` as stored, with the corrections, retractions and reactions applied to the ones in `amendedIDs`.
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
            startTask { await $0.catchUpDeferredRoom(room, accountID: accountID) }
        }
    }

    /// Runs `work` in a task that `takePendingTasks` hands to the shutdown.
    func startTask(_ work: @escaping @MainActor (ChatService) async -> Void) {
        let taskID = UUID()
        pendingTasks[taskID] = Task { [weak self] in
            defer { self?.pendingTasks[taskID] = nil }
            guard let self else { return }
            await work(self)
        }
    }

    /// The stored copy of `entry`, with the archive's id for the entry recorded on it when it had no server id. The user's
    /// own room message is found as its echo would find it, by `ownRow`, and can have the server id of its live copy
    /// already. Any other copy is one without a server id, which came while its server's stanza-ids were not trusted. It
    /// is matched by message id, in the entry's direction, and by the entry's sender when received.
    func recordArchiveID(onCopyOf entry: ArchivedEntry, in conversation: Conversation) async throws -> ChatMessage? {
        let stored: ChatMessage? = if conversation.type == .groupchat, entry.meta.isOutgoing {
            try await ownRow(
                echoedBy: entry.metadata, ofEncrypted: entry.isEncrypted, body: entry.body, sentAt: entry.forwarded.sentTime,
                conversationID: conversation.id
            )
        } else if let stanzaID = entry.metadata.stanzaID {
            try await transcripts.findMessages(stanzaID: stanzaID, conversationID: conversation.id).first { stored in
                guard stored.serverID == nil else { return false }
                return entry.meta.isOutgoing ? stored.isOutgoing : stored.isReceived(from: entry.meta.fromJID, as: entry.roomSender)
            }
        } else {
            nil
        }
        guard let stored else { return nil }
        if stored.serverID == nil {
            try await recordServerID(entry.serverID, on: stored)
        }
        return stored
    }

    /// Per-entry inputs for building an archived `ChatMessage`.
    struct ArchivedEntry {
        let forwarded: ForwardedMessage
        let body: String
        let isEncrypted: Bool
        let meta: MessageMeta
        let roomAuthor: RoomAuthorIdentity?
        /// The archive's id for the entry.
        let serverID: String
        let metadata: InboundMessageMetadata
        var undecryptableReason: UndecryptableReason?

        var roomSender: RoomSenderIdentity? {
            roomAuthor.map(RoomSenderIdentity.init)
        }
    }

    /// Builds the persisted `ChatMessage` for an archived entry. A plaintext entry's display-only `htmlBody` goes
    /// through the live paths' styling and mention filters, so a backfilled message renders like a live one. Its body
    /// stays the raw archived `body`.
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
                allowLinkPreviewFetches: false, replyFallbackRange: replyFallbackRange
            )
        }

        return ChatMessage(
            id: UUID(),
            conversationID: conversation.id,
            stanzaID: entry.metadata.stanzaID,
            originID: entry.metadata.storedOriginID(in: conversation, isOutgoing: entry.meta.isOutgoing),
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

    func resolveMessageMeta(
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
        return try await store.findOrInsertConversation(conversation)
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
        let stored: Conversation = if let existing {
            existing
        } else {
            // Another join or a sent message can have stored it unlisted meanwhile, which is then returned.
            try await createGroupConversation(for: room, isListed: true, nickname: nickname, occupantID: occupantID, accountID: accountID)
        }
        var updated: Conversation?
        if !stored.isListed || stored.roomNickname != nickname || stored.roomOccupantID != occupantID {
            updated = try await store.updateConversation(stored.id) {
                $0.isListed = true
                $0.roomNickname = nickname
                $0.roomOccupantID = occupantID
            }
        }
        if existing?.isListed != true {
            // A row created or turned listed may not be cached yet, and the cache only replaces a copy it already holds.
            await republishConversations(for: accountID)
        } else if let updated {
            // An open room window reads the cached copy, which under the old nickname would not find the user among the
            // occupants.
            updateCachedConversation(updated)
        }
        return updated ?? stored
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
        return try await store.findOrInsertConversation(conversation)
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
}
