import DuckoCore
import Logging
import SwiftUI
import UniformTypeIdentifiers

private let log = Logger(label: "im.ducko.ui.chatwindow")

@MainActor @Observable
public final class ChatWindowState {
    var conversation: Conversation?
    /// The loaded window: a run of the chat's stored messages, oldest first. Assigned only by `publish`.
    private(set) var messages: [ChatMessage] = []

    /// The timeline notes from the oldest loaded message on. Assigned only by `publish`.
    private(set) var notes: [TimelineNote] = []
    var isLoading = false
    /// The first message the user had not seen, which a line is drawn above until they send something, call, react to a
    /// message below it or leave the chat, or until the new messages are read or answered on another device or retracted.
    private(set) var newMessagesStart: UUID?

    /// Whether this is the selected tab of an open window. Only then does a refresh draw the line above the new messages.
    @ObservationIgnored var isShown = false

    /// Where the transcript is scrolled to. Kept here so the tab has its place back when it is selected again.
    let scroller = TranscriptScroller()
    let transcriptAttachments = TranscriptAttachments()
    let reactions: ChatReactions

    var isAtNewest: Bool {
        scroller.isAtNewest
    }

    var timelineItems: [TimelineItem] {
        TimelineItem.merged(messages: messages, notes: notes)
    }

    // MARK: - Display

    /// The conversation as the service currently holds it (live), or `nil` when this
    /// tab's conversation isn't open. The value-type `conversation` copy is set once at
    /// `load()` and never refreshed, so it goes stale as unread, subject, and display
    /// fields change. `unreadCount`/`roomSubject` read this directly and surface `0`/`nil`
    /// once the conversation closes; only `displayName` (via `liveConversation`) keeps the
    /// last-known value as a fallback.
    private var serviceConversation: Conversation? {
        guard let id = conversation?.id else { return nil }
        return environment.chatService.openConversations.first { $0.id == id }
    }

    /// The live conversation, falling back to the value-type copy when this tab's
    /// conversation is no longer open (e.g. closed/deleted) so the last-known display
    /// survives. For display reads only — a send passes the stable `conversation` copy, which the service reads again as stored.
    var liveConversation: Conversation? {
        serviceConversation ?? conversation
    }

    /// The contact as the roster holds it now, which a tab opened before the roster was loaded picks up once it is.
    var contact: Contact? {
        contactAccountID.flatMap { environment.rosterService.contact(jidString: jidString, accountID: $0) }
    }

    /// The contact for their name and photo, which unlike `contact` stay while the account is disconnected.
    var knownContact: Contact? {
        contactAccountID.flatMap { environment.rosterService.knownContact(jidString: jidString, accountID: $0) }
    }

    /// A room and a private chat within one have no contact, which is known once the conversation is loaded.
    private var contactAccountID: UUID? {
        guard conversation?.isDirectChat != false else { return nil }
        return resolvedAccountID
    }

    var displayName: String {
        liveConversation?.title(with: knownContact) ?? knownContact?.displayName ?? jidString
    }

    var unreadCount: Int {
        serviceConversation?.unreadCount ?? 0
    }

    var badgedUnreadCount: Int {
        serviceConversation?.badgedUnreadCount ?? 0
    }

    var roomSubject: String? {
        serviceConversation?.roomSubject
    }

    /// The conversation as a Contact menu target; `nil` until `load()` resolves it.
    public var commandTarget: ContactCommandTarget? {
        guard let conversation = liveConversation else { return nil }
        return ContactCommandTarget(
            contactInfoRef: conversation.contactInfoRef,
            transcriptRef: ConversationRef(conversation: conversation),
            chatKey: ConversationKey(accountID: accountID, jid: jidString),
            contact: nil
        )
    }

    // MARK: - Composer Draft

    /// The composer's live text, retained per-tab so switching conversations in the
    /// single-window container neither bleeds the draft into another tab nor resets it.
    var draftText = ""

    // MARK: - Reply/Edit State

    var replyingTo: ChatMessage?
    /// The sent message whose bubble is being edited.
    var editingMessage: ChatMessage?
    /// The text in the edited message's bubble. Changing it clears the reason the last save failed.
    var editText = "" {
        didSet {
            if editText != oldValue {
                editError = nil
            }
        }
    }

    /// The text the open edit counts as unchanged: the message's own, or the text last saved while the edit stayed open.
    var editBaseline = ""
    /// Set when an edit starts, until its bubble has taken the keyboard.
    var pendsEditFocus = false
    /// Why the last save of the open edit failed, shown under its bubble.
    var editError: String?
    /// Changes whenever the composer is to take the keyboard back, as after an edit is closed.
    var composerFocusRequest = 0

    // MARK: - Send Error

    /// The error shown over the composer, of a send, a call, a room action, a join or a file that could not be attached. It
    /// stays until it is dismissed, or until a later send, call or room action clears or replaces it.
    var lastSendError: String?
    /// The body of the send that a request for unencrypted messages blocked. Send Unencrypted sends it.
    var blockedSendBody: String?
    /// The contact's request for unencrypted messages that blocked the last send, shown in a banner of its own.
    var plaintextRequest: (requester: String, reason: String?)?
    /// Whether the blocked send can go out unencrypted. Send Unencrypted resends only text, so a blocked send of files
    /// cannot.
    var offersSendUnencrypted: Bool { blockedSendBody != nil }
    /// What the blocked send replied to, so Send Unencrypted sends it as that reply even after the composer moved on.
    @ObservationIgnored private var blockedSendReplyTarget: ChatMessage?

    /// What stands in the way of the call the user placed here, which the chat window asks about.
    var callQuestion: CallQuestion?

    // MARK: - Attachments

    var pendingAttachments: [DraftAttachment] = []
    /// Whether the queued files go straight to the contact instead of being uploaded. Upload is preselected for every
    /// new batch.
    var sendsAttachmentsDirectly = false
    var isShowingFileImporter = false

    /// A direct transfer goes to one contact's device, so a room and a private chat within one only upload.
    var offersDirectTransfer: Bool {
        conversation?.isDirectChat == true
    }

    /// Encryption covers a chat's messages. A file is not encrypted on either way it can be sent: an upload is readable
    /// by the server that holds it, and a direct transfer by whatever its bytes pass through.
    var sendsFilesUnencryptedInEncryptedChat: Bool {
        liveConversation?.encryptionEnabled == true
    }

    /// This Mac's incomplete or refused encryption setup for the chat's account, while encryption is on in the chat and
    /// the user has not dismissed it here since the last failed attempt.
    var omemoSetupProblem: OMEMOSetupState? {
        guard liveConversation?.encryptionEnabled == true, let accountID = resolvedAccountID else { return nil }
        return environment.omemoService.setupProblem(accountID: accountID, conversationJID: jidString)
    }

    /// Whether Try Again runs for the chat's account, which the banner shows as "Trying…".
    var isRetryingOMEMOSetup: Bool {
        resolvedAccountID.map { environment.omemoService.retryingSetupAccounts.contains($0) } ?? false
    }

    var canRetryOMEMOSetup: Bool {
        isAccountConnected && !isRetryingOMEMOSetup
    }

    private var isAccountConnected: Bool {
        guard let accountID = resolvedAccountID, case .connected = environment.accountService.connectionStates[accountID] else { return false }
        return true
    }

    /// Whether the user is in this room, joining it, or out of it and why. Nil for a chat that is not a room, and while
    /// the account is not connected.
    var roomMembership: RoomMembership? {
        guard isGroupchat, let accountID = resolvedAccountID else { return nil }
        return environment.chatService.roomMembership(forRoomJIDString: jidString, accountID: accountID)
    }

    /// A room the user is not in takes no messages, though the draft stays.
    var blocksRoomSend: Bool {
        roomMembership.map { $0 != .joined } ?? false
    }

    /// The banner's joins are offered once the account's bookmark list is settled, which room actions need.
    var canJoinFromBanner: Bool {
        resolvedAccountID.map { environment.bookmarksService.isBookmarkListSettled(accountID: $0) } ?? false
    }

    /// Joins the room again under the stored nickname. The room's answer shows in the membership, a failure where
    /// `showRoomJoinFailure` puts it, and a bookmark that could not be updated in the send error banner.
    func rejoinRoom() async {
        guard let accountID = resolvedAccountID, let room = conversation?.jid else { return }
        do {
            let outcome = try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID)
            if let bookmarkError = outcome.bookmarkError {
                lastSendError = bookmarkError.localizedDescription
            }
        } catch {
            showRoomJoinFailure(error)
        }
    }

    /// Shows a failed join of this chat's room. The membership banner shows the room's refusal already, so only another
    /// failure goes to the send error banner.
    func showRoomJoinFailure(_ error: any Error) {
        if case ChatService.ChatServiceError.roomJoinRefused = error { return }
        lastSendError = error.localizedDescription
    }

    /// The files this chat's contact is sending right now, each of which gets a row at the end of the timeline until
    /// its message replaces it. A room's occupant shares the room's address, so only a chat with one contact has them.
    var receivingTransfers: [FileTransferService.ActiveTransfer] {
        guard conversation?.isDirectChat == true, let accountID = resolvedAccountID else { return [] }
        return environment.fileTransferService.activeTransfers.filter { transfer in
            transfer.isReceiving && transfer.accountID == accountID && transfer.peerJIDString == jidString
        }
    }

    var canSendDirectly: Bool {
        guard let accountID = resolvedAccountID else { return false }
        return environment.fileTransferService.canSendDirectly(toJIDString: jidString, accountID: accountID)
    }

    /// The contact's online sessions, in the order the contact shows them.
    var contactOnlineResources: [String] {
        guard let accountID = resolvedAccountID else { return [] }
        return environment.presenceService.onlineResources(ofJIDString: jidString, accountID: accountID)
    }

    func refreshDirectTransferSupport() async {
        guard let accountID = resolvedAccountID else { return }
        await environment.fileTransferService.refreshDirectTransferSupport(forJIDString: jidString, accountID: accountID)
    }

    /// The files this chat is uploading, each with a bubble of its own until its message takes its place. Matched by
    /// conversation, so a room's private chat and the room keep theirs apart.
    var sendingTransfers: [FileTransferService.ActiveTransfer] {
        guard let conversationID = conversation?.id else { return [] }
        return environment.fileTransferService.activeTransfers.filter { $0.isUpload && $0.conversationID == conversationID }
    }

    /// Stops a transfer of this chat, uploaded, sent directly or being received, by its row's id.
    func cancelTransfer(id: UUID) async {
        await environment.fileTransferService.cancelTransfer(id: id)
    }

    /// Sends a failed file again in its bubble: an upload by its row's id, a file sent directly by its message's.
    func retryTransfer(id: UUID) async {
        let service = environment.fileTransferService
        if service.activeTransfers.contains(where: { $0.id == id && $0.isUpload }) {
            await service.retryUpload(id: id)
            return
        }
        guard let accountID = resolvedAccountID, let conversation, conversation.isDirectChat,
              let index = messages.firstIndex(where: { $0.id == id }),
              let fileURL = messages[index].directlySentFileURL else { return }
        service.retryDirectTransfer(messageID: id, fileURL: fileURL, in: conversation, accountID: accountID)
        // A refresh reads only the newest messages again, so an older message's loaded copy would go on showing the
        // cleared failure over the new attempt's state.
        var window = messages
        window[index].errorText = nil
        publish(messages: window, fetchedNotes: notes)
    }

    /// Saves the message's shared files to the downloads folder. The send error lists those that failed.
    func saveToDownloads(_ message: ChatMessage) async {
        if let failure = await message.saveSharedFiles(besides: transcriptAttachments.sentFiles, with: environment.fileTransferService) {
            lastSendError = failure
        }
    }

    /// Takes a failed upload's bubble out of the chat.
    func removeTransfer(id: UUID) {
        environment.fileTransferService.removeUpload(id: id)
    }

    // MARK: - Groupchat

    var showParticipantSidebar = false

    var isGroupchat: Bool {
        conversation?.type == .groupchat
    }

    var myRoomRole: RoomRole? {
        guard isGroupchat,
              let nickname = liveConversation?.roomNickname,
              let accountID = resolvedAccountID else { return nil }
        let participants = environment.chatService.participants(forRoomJIDString: jidString, accountID: accountID)
        return participants.first { $0.nickname == nickname }?.role
    }

    // MARK: - Infinite Scroll

    var isLoadingOlder = false
    var hasReachedEnd = false
    /// Set when fetching older messages fails for a reason the user should see.
    var lastLoadHistoryError: String?

    /// What the list waits for before it asks the server archive for older messages again by itself.
    private enum OlderPageWait {
        case connection
        /// The room refused while the user was not in it. It is not asked again before the user joins.
        case joinAfterRefusal
        /// The archive was not ready while the user was not in the room. The join may settle that, and so may asking
        /// again before it.
        case joinAfterNotReady
    }

    /// Set when the server archive could not be read yet, and cleared only right before it is asked again.
    private var olderPageWait: OlderPageWait?

    /// Whether what the older page waited for has happened, so it can be loaded now.
    var canLoadAwaitedOlderPage: Bool {
        guard isAccountConnected else { return false }
        return switch olderPageWait {
        case .connection: true
        case .joinAfterRefusal, .joinAfterNotReady: roomMembership == .joined
        case nil: false
        }
    }

    // MARK: - Search

    var searchText = ""
    var isSearching = false
    var searchResults: [UUID] = []
    var currentSearchIndex = 0
    /// The text the results were found for. They and their highlight stay on it while the field is edited or emptied.
    private(set) var searchResultsQuery = ""

    var currentSearchResultID: UUID? {
        searchResults.indices.contains(currentSearchIndex) ? searchResults[currentSearchIndex] : nil
    }

    let jidString: String
    /// The account this tab is bound to, set at open time. Always non-nil in practice (every
    /// opened tab carries a real account); the `?? accounts.first?.id` fallbacks below are
    /// defensive only — there is no nil-account tab through which a live send could misroute.
    let accountID: UUID?
    let environment: AppEnvironment

    init(jidString: String, accountID: UUID?, environment: AppEnvironment, reactionSuggestions: ReactionSuggestions) {
        self.jidString = jidString
        self.accountID = accountID
        self.environment = environment
        self.reactions = ChatReactions(suggestions: reactionSuggestions)
    }

    /// The account to route this tab's reads/sends through: the bound `accountID`, falling back
    /// to the first account only defensively (no live tab actually has a nil account).
    var resolvedAccountID: UUID? {
        accountID ?? environment.accountService.accounts.first?.id
    }

    // MARK: - Public API

    func load() async {
        guard let accountID = resolvedAccountID else { return }

        isLoading = true
        defer { isLoading = false }

        do {
            let conv: Conversation
            if let slashIndex = jidString.firstIndex(of: "/"),
               jidString[..<slashIndex].contains("@") {
                // MUC PM: "room@conference/nick"
                let roomJIDString = String(jidString[..<slashIndex])
                let nickname = String(jidString[jidString.index(after: slashIndex)...])
                conv = try await environment.chatService.openMUCPMConversation(
                    roomJIDString: roomJIDString, nickname: nickname, accountID: accountID
                )
            } else {
                conv = try await environment.chatService.openConversation(jidString: jidString, accountID: accountID)
            }
            conversation = conv
            // From here on, whatever observes the conversation can ask for a refresh. The first fetch is therefore a
            // refresh itself, so one asked for meanwhile runs after it instead of being published over.
            await refreshMessages()
        } catch {
            // Conversation creation failed — leave state empty
        }
    }

    /// Reads the newest messages again and merges them into the window. In the selected chat, it also draws the line
    /// above the first unread one and has the transcript show them from there on. A reaction the user added to a message
    /// below that line takes it away, and so does an answer they sent from another device once nothing is unread. A call
    /// made while one is running does not run beside it: the running one goes round once more when it is done.
    func refreshMessages() async {
        guard let conversationID = conversation?.id else { return }
        guard runningRefresh == nil else {
            needsAnotherRefresh = true
            return
        }
        let refresh = Task {
            repeat {
                needsAnotherRefresh = false
                await refreshOnce(conversationID)
            } while needsAnotherRefresh
            runningRefresh = nil
        }
        runningRefresh = refresh
        await refresh.value
    }

    @ObservationIgnored private var runningRefresh: Task<Void, Never>?
    @ObservationIgnored private var needsAnotherRefresh = false

    private func refreshOnce(_ conversationID: UUID) async {
        let chatService = environment.chatService
        let dismissals = newMessagesDismissals
        let unread = isShown ? await chatService.unreadStart(in: conversationID) : nil
        let limit = max(
            MessageWindow.initialCount, min(messages.count + MessageWindow.pageSize, MessageWindow.refreshDepth),
            unread.map { $0.messageCount + MessageWindow.pageSize } ?? 0
        )
        let reloaded = await (try? chatService.fetchShownMessages(for: conversationID, before: nil, limit: limit)) ?? []
        let olderReactedTo = await readOlderReactedTo(than: reloaded, in: conversationID)
        let fetchedNotes = await chatService.fetchNotes(for: conversationID, since: reloaded.first?.timestamp)
        let loadedIDs = Set(messages.map(\.id))
        await loadStoredPreviews(for: reloaded.filter { !loadedIDs.contains($0.id) })
        let sentFiles = await reloaded.currentSentFiles()

        // Older pages and scrolling interleave at every wait above. The window is therefore put together only now,
        // from the state as it is, with nothing waited for until it is published. An answered line goes in that same step.
        if addsReactionBelowLine(reloaded + olderReactedTo.values) {
            answerNewMessagesInPlace()
        } else if unread == nil, addsOwnMessageBelowLine(reloaded) {
            newMessagesWereReadElsewhere()
        }
        let readingFrom = isAtNewest ? nil : messages.first
        var newStart: UUID?
        // No line for a start that does not show yet, that the user answered, or that was read on another device or
        // left behind meanwhile.
        if isShown, let start = unread?.messageID, !answeredMessages.contains(start), dismissals == newMessagesDismissals,
           reloaded.contains(where: { $0.id == start }) {
            newStart = start
        }
        var window = MessageWindow.refreshed(loaded: messages, reloaded: reloaded, isAtNewest: isAtNewest && newStart == nil)
        if let newStart, !window.contains(where: { $0.id == newStart }) {
            window = reloaded
        }
        transcriptAttachments.noteSentFiles(sentFiles, of: reloaded)
        publish(messages: window.map { olderReactedTo[$0.id] ?? $0 }, fetchedNotes: fetchedNotes)
        // In one step with the messages, so the view goes to the line at once.
        if let newStart, newStart != newMessagesStart {
            newMessagesStart = newStart
            scroller.showNewMessages(from: newStart)
        }
        // The reloaded messages no longer overlap the window, so it started over and what was being read is gone.
        if let readingFrom, !window.contains(where: { $0.id == readingFrom.id }) {
            scroller.scrollToNewest()
        }
    }

    // MARK: - New Messages

    /// Shows the new messages from the first one on. A line that is drawn stays when nothing is unread, unless the user
    /// answered below it elsewhere. Call when the chat comes into view, and when messages went unread.
    func showNewMessages() async {
        await refreshMessages()
        // The refresh that was already running, if there was one, draws the line.
        await runningRefresh?.value
    }

    /// Takes the line away because the user leaves the chat.
    func leaveNewMessages() {
        newMessagesDismissals += 1
        newMessagesStart = nil
        answeredMessages = []
        scroller.cancelNewMessages()
    }

    /// Takes the line away because the user sends something or calls, and goes to the newest message.
    func answerNewMessages() {
        removeAnsweredLine()
        scroller.scrollToNewest()
    }

    /// Whether `reloaded` adds a reaction of the user's to an already loaded message below the line.
    private func addsReactionBelowLine(_ reloaded: [ChatMessage]) -> Bool {
        guard let newMessagesStart else { return false }
        // The window loses its oldest messages at the newest one, the line's too. All that is left is below the line then.
        let start = messages.firstIndex { $0.id == newMessagesStart } ?? messages.startIndex
        let loadedKeys = Dictionary(messages[start...].map { ($0.id, $0.ownReactionKeys) }) { $1 }
        return reloaded.contains { message in
            guard let keys = loadedKeys[message.id] else { return false }
            return !message.ownReactionKeys.isSubset(of: keys)
        }
    }

    /// Whether `reloaded` adds a message of the user's below the line: one from another device, or one that `ducko send`
    /// stored on this Mac. A call of the contact's counts too once it turned into one the user placed on another device.
    /// One sent in this window took the line away before.
    private func addsOwnMessageBelowLine(_ reloaded: [ChatMessage]) -> Bool {
        guard let newMessagesStart else { return false }
        // Without the line's message, all that was read again is below the line.
        let start = reloaded.firstIndex { $0.id == newMessagesStart } ?? reloaded.startIndex
        let loadedOwnIDs = Set(messages.filter(\.isOutgoing).map(\.id))
        return reloaded[start...].contains { $0.isOutgoing && !loadedOwnIDs.contains($0.id) }
    }

    /// Takes the line away because the user reacted to a message below it. The view keeps its place, since there can be
    /// more to read after that message.
    private func answerNewMessagesInPlace() {
        removeAnsweredLine()
        scroller.cancelNewMessages()
    }

    private func removeAnsweredLine() {
        answeredMessages = Set(messages.map(\.id))
        newMessagesStart = nil
    }

    /// The messages the window held when the user answered. They can still be unread, but no line comes back above one of
    /// them until the user leaves the chat.
    @ObservationIgnored private var answeredMessages: Set<UUID> = []

    /// Takes the line away once the new messages were read or answered on another device or retracted, and goes to the newest
    /// one unless the user scrolled meanwhile.
    func newMessagesWereReadElsewhere() {
        newMessagesDismissals += 1
        newMessagesStart = nil
        scroller.skipNewMessages()
    }

    /// Counts the times the new messages were read, answered, or retracted elsewhere, or the user left the chat, so a
    /// refresh that looked them up before draws no line.
    @ObservationIgnored private var newMessagesDismissals = 0

    /// The only place that assigns `messages` and `notes`, in one step, so the timeline is never seen with the
    /// messages of one fetch and the notes of another.
    private func publish(messages window: [ChatMessage], fetchedNotes: [TimelineNote]) {
        let fetchedNoteIDs = Set(fetchedNotes.map(\.id))
        var windowNotes = fetchedNotes + notes.filter { !fetchedNoteIDs.contains($0.id) }
        if let start = window.first?.timestamp {
            // A note older than everything loaded belongs with the older messages, which are not on screen.
            windowNotes.removeAll { $0.timestamp < start }
        }
        // A window that lost its oldest message starts later than it did, so what was the end of history is no longer.
        if let previousOldest = messages.first, !window.contains(where: { $0.id == previousOldest.id }) {
            hasReachedEnd = false
        }
        let windowIDs = Set(window.map(\.id))
        previewURLs = previewURLs.filter { windowIDs.contains($0.key) }

        messages = window
        notes = windowNotes
        reconcileReply()
        reconcileEdit()
        refreshSearchResults()
        prefetchLinkPreviews()
    }

    /// Sends `body` as a new message, or as a reply to `replyTarget`. The composer has emptied the draft already, and
    /// what the user types while the message is sent stays in it. A body that fails to send goes back ahead of that.
    func sendMessage(_ body: String, replyingTo replyTarget: ChatMessage?) async {
        guard !blocksRoomSend, let accountID = resolvedAccountID, let conversation else {
            // The user is out of the room, or the chat is still loading or couldn't load.
            restoreDraft(body)
            return
        }
        answerNewMessages()

        do {
            try await environment.chatService.sendMessage(body, in: conversation, replyingTo: replyTarget, accountID: accountID)
            clearSendError()
            closeReply(to: replyTarget)
        } catch let ChatService.ChatServiceError.plaintextRequested(requester, reason) {
            lastSendError = nil
            blockedSendBody = body
            plaintextRequest = (requester, reason)
            blockedSendReplyTarget = replyTarget
            restoreDraft(body)
        } catch ChatService.ChatServiceError.notInRoom {
            // The room put the user out while the message was prepared.
            keepUnsentRoomMessage(body)
        } catch {
            closeReply(to: replyTarget, refusedWith: error)
            // Being put out of the room can fail the send in other ways too, such as a member list the room no longer
            // gives out.
            guard !blocksRoomSend else {
                keepUnsentRoomMessage(body)
                return
            }
            // A failed send leaves no message in the chat, so the composer restores the body. It keeps the reply too, unless
            // the message it answers was retracted.
            clearSendError()
            lastSendError = error.localizedDescription
            restoreDraft(body)
            log.warning("Send failed")
            log.debug("The send failed with: \(error)")
        }
    }

    /// Answers the request that blocked the last send by switching encryption off, then sends the blocked body once, as
    /// the new message or reply it was. Another reply the composer started since stays in the composer.
    func confirmPlaintextAndSend() async {
        guard !blocksRoomSend, let accountID = resolvedAccountID, let conversation, let body = blockedSendBody else { return }
        let replyTarget = blockedSendReplyTarget
        // Taken before the first wait, so pressing Send Unencrypted again meanwhile finds nothing left to send.
        clearSendError()
        do {
            try await environment.chatService.setEncryptionEnabled(false, for: conversation.id, accountID: accountID)
        } catch {
            lastSendError = error.localizedDescription
            return
        }
        // The room may have put the user out while encryption was switched off. The body waits in the composer.
        guard !blocksRoomSend else { return }
        answerNewMessages()
        do {
            try await environment.chatService.sendMessage(body, in: conversation, replyingTo: replyTarget, accountID: accountID)
        } catch {
            closeReply(to: replyTarget, refusedWith: error)
            lastSendError = error.localizedDescription
            log.warning("Send failed")
            log.debug("The send failed with: \(error)")
            return
        }
        // The composer gives up only what it still holds of the blocked send, ahead of anything typed since.
        if draftText == body {
            draftText = ""
        } else if draftText.hasPrefix(body + "\n") {
            draftText.removeFirst(body.count + 1)
        }
        closeReply(to: replyTarget)
    }

    /// Puts an unsent body back in the composer, ahead of any draft started meanwhile, so neither is lost.
    private func restoreDraft(_ body: String) {
        guard !body.isEmpty else { return }
        draftText = draftText.isEmpty ? body : body + "\n" + draftText
    }

    /// Keeps a body the room refused because it put the user out. The membership banner says why, so any earlier send
    /// error or blocked send is cleared. The body goes back in the composer, ahead of any draft started meanwhile.
    func keepUnsentRoomMessage(_ body: String) {
        clearSendError()
        restoreDraft(body)
    }

    func clearSendError() {
        lastSendError = nil
        blockedSendBody = nil
        plaintextRequest = nil
        blockedSendReplyTarget = nil
    }

    /// Sets this Mac's encryption up again for the chat's account, at once.
    func retryOMEMOSetup() async {
        guard let accountID = resolvedAccountID else { return }
        await environment.omemoService.retrySetup(accountID: accountID)
    }

    /// Hides the setup banner in this chat until the account's next attempt fails.
    func dismissOMEMOSetupProblem() {
        guard let accountID = resolvedAccountID else { return }
        environment.omemoService.dismissSetupProblem(accountID: accountID, conversationJID: jidString)
    }

    /// Runs a room action. An earlier error leaves the send error banner first, and the action's own shows there when
    /// it fails.
    func performRoomAction(_ action: @MainActor () async throws -> Void) async {
        lastSendError = nil
        do {
            try await action()
        } catch {
            lastSendError = error.localizedDescription
        }
    }

    func userIsTyping() async {
        guard let accountID = resolvedAccountID else { return }
        if let conv = conversation, let nick = conv.occupantNickname {
            // A private chat's tab is addressed by the occupant; the conversation names the room and the nickname.
            await environment.chatService.userIsTyping(inJIDString: conv.jid.description, occupantNickname: nick, accountID: accountID)
        } else {
            await environment.chatService.userIsTyping(inJIDString: jidString, accountID: accountID)
        }
    }

    // MARK: - Topic Editing

    /// The topic's editing state is kept here and not in the view, which all tabs share, so a topic that could not be
    /// sent stays with its room when another tab is selected.
    private(set) var isEditingTopic = false
    var topicDraft = ""
    private(set) var isSavingTopic = false

    func startEditingTopic() {
        topicDraft = roomSubject ?? ""
        isEditingTopic = true
    }

    func cancelEditingTopic() {
        isEditingTopic = false
    }

    /// Sends the typed topic and ends the editing once the room accepts it, or gives no answer within a few seconds. A
    /// topic that could not be sent, or that the room refuses, stays in the field, as does text typed meanwhile.
    func saveTopic() async {
        guard !isSavingTopic, let accountID = resolvedAccountID else { return }
        isSavingTopic = true
        defer { isSavingTopic = false }
        let draft = topicDraft
        await performRoomAction {
            try await environment.chatService.setRoomSubject(
                jidString: jidString, subject: draft.trimmingCharacters(in: .whitespacesAndNewlines), accountID: accountID
            )
            if topicDraft == draft { isEditingTopic = false }
        }
    }

    // MARK: - Infinite Scroll

    /// Loads the page before the oldest loaded message from the store, asking the server archive first when the store
    /// has nothing older. The page is inserted once scrolling has come to rest. The call returns once the page is
    /// waiting for that, not once it is inserted.
    func loadOlderMessages() async {
        guard let conversationID = conversation?.id, !isLoading, !isLoadingOlder, !hasReachedEnd else { return }

        isLoadingOlder = true
        do {
            let older: OlderPage
            switch try await fetchOlderPage(conversationID) {
            case let .page(page):
                older = page
            case .windowOutdated:
                isLoadingOlder = false
                await refreshMessages()
                return
            case let .notReadable(wait):
                // In one step, so the list finds no load running when it asks again.
                olderPageWait = wait
                lastLoadHistoryError = nil
                isLoadingOlder = false
                return
            }
            let chatService = environment.chatService
            let fetchedNotes = await chatService.fetchNotes(
                for: conversationID, since: older.page.first?.timestamp ?? older.anchor?.timestamp
            )
            await loadStoredPreviews(for: older.page)
            await transcriptAttachments.noteSentFiles(older.page.currentSentFiles(), of: older.page)
            lastLoadHistoryError = nil
            scroller.performWhenAtRest { [weak self] in
                self?.insert(older, fetchedNotes: fetchedNotes)
            }
        } catch {
            log.warning("Failed to load older messages")
            log.debug("Failed to load older messages: \(error)")
            lastLoadHistoryError = error.localizedDescription
            isLoadingOlder = false
            // No refresh here, though an earlier answer of the server may have stored entries that are not shown yet:
            // new rows would have the list ask for a page again, and an archive that answers with entries and then
            // an error could keep that going without end. They show with the next refresh.
        }
    }

    private struct OlderPage {
        var page: [ChatMessage]
        /// The message the page was taken before.
        var anchor: ChatMessage?
        var addedFromServer = false
        var endsHistory = false
    }

    private enum OlderPageResult {
        case page(OlderPage)
        /// The oldest loaded message is no longer stored, so the window itself is out of date.
        case windowOutdated
        /// The store has nothing older, and the server archive can't be read yet. The list asks again by itself after
        /// the wait, or with the next scroll to the top when there is none.
        case notReadable(OlderPageWait?)
    }

    /// Run at rest, from the state as it is then. A page whose window was replaced meanwhile is dropped.
    private func insert(_ older: OlderPage, fetchedNotes: [TimelineNote]) {
        isLoadingOlder = false
        if messages.first?.id == older.anchor?.id {
            let loadedIDs = Set(messages.map(\.id))
            publish(messages: older.page.filter { !loadedIDs.contains($0.id) } + messages, fetchedNotes: fetchedNotes)
            if older.endsHistory {
                hasReachedEnd = true
            }
        }
        if older.addedFromServer {
            Task { await refreshMessages() }
        }
    }

    /// The cutoff of a fetch for what is older than the window: the start of the second after the oldest loaded
    /// message's. Stored timestamps are cut to the second while archive entries carry fractions, so the cutoff takes
    /// in the whole second. The page is then found by position.
    private var olderCutoff: Date? {
        messages.first.map { Date(timeIntervalSince1970: $0.timestamp.timeIntervalSince1970.rounded(.down) + 1) }
    }

    private func fetchOlderPage(_ conversationID: UUID) async throws -> OlderPageResult {
        guard var older = try await fetchStoredOlderPage(conversationID) else { return .windowOutdated }
        guard older.page.isEmpty else { return .page(older) }
        guard let accountID = resolvedAccountID, conversation?.hasArchivedHistory != false else {
            older.endsHistory = true
            return .page(older)
        }
        // In a short chat the list asks with every row change, which must not repeat a request the room refused.
        let isUnjoinedRoom = isGroupchat && roomMembership != .joined
        if olderPageWait == .joinAfterRefusal, isUnjoinedRoom { return .notReadable(.joinAfterRefusal) }
        olderPageWait = nil
        do {
            return try await fetchOlderPageFromServer(conversationID, accountID: accountID, emptyPage: older)
        } catch ChatService.ChatServiceError.notConnected {
            return .notReadable(.connection)
        } catch ChatService.ChatServiceError.archiveNeedsJoin {
            return .notReadable(.joinAfterRefusal)
        } catch ChatService.ChatServiceError.archiveNotReady {
            return .notReadable(isUnjoinedRoom ? .joinAfterNotReady : nil)
        }
    }

    /// Asks the server for what is older than the window, for which the store gave `emptyPage`. A round that leaves older
    /// entries in the store gives a page. Otherwise a round that adds nothing is the end. A round can also add only
    /// entries that share the oldest loaded message's second and sort after it. Those give no page, and the next round
    /// reads past them as duplicates. The rounds are counted, so an archive that keeps adding such entries ends paging as
    /// well.
    private func fetchOlderPageFromServer(_ conversationID: UUID, accountID: UUID, emptyPage: OlderPage) async throws -> OlderPageResult {
        let chatService = environment.chatService
        var older = emptyPage
        for _ in 0 ..< MessageWindow.serverRounds {
            let (additions, _) = try await chatService.fetchServerHistory(
                jidString: jidString, accountID: accountID, before: olderCutoff, limit: MessageWindow.pageSize
            )
            // Read again without additions too: the history a room sends on a join can hold the same entries, and be stored
            // while the archive answers. It shows only once the room's catch-up ends.
            if additions.isEmpty, let conversation, !chatService.messagesWaitingForCatchUp(in: conversationID).isEmpty {
                _ = await chatService.finishCatchUp(of: conversation)
            }
            guard var stored = try await fetchStoredOlderPage(conversationID) else { return .windowOutdated }
            stored.addedFromServer = older.addedFromServer || !additions.isEmpty
            if !stored.page.isEmpty { return .page(stored) }
            older = stored
            guard !additions.isEmpty else { break }
        }
        older.endsHistory = true
        return .page(older)
    }

    /// The page before the window as the store has it, empty when the store has nothing older, and nil when the
    /// store no longer has the oldest loaded message.
    private func fetchStoredOlderPage(_ conversationID: UUID) async throws -> OlderPage? {
        var limit = 2 * MessageWindow.pageSize
        while true {
            let fetched = try await environment.chatService.fetchShownMessages(for: conversationID, before: olderCutoff, limit: limit)
            let anchor = messages.first
            let page = MessageWindow.olderPage(before: messages, in: fetched)
            if let page, !page.isEmpty {
                return OlderPage(page: page, anchor: anchor)
            }
            // Only a fetch that came back short holds everything before the cutoff. A full one was cut off inside a
            // run of messages sharing the oldest loaded one's second.
            guard fetched.count == limit else {
                return page.map { OlderPage(page: $0, anchor: anchor) }
            }
            limit *= 2
        }
    }

    func clearLoadHistoryError() {
        lastLoadHistoryError = nil
    }

    // MARK: - Search

    private func performSearch() {
        searchResultsQuery = searchText
        guard !searchText.isEmpty else {
            searchResults = []
            return
        }

        searchResults = searchMatches
        currentSearchIndex = searchResults.isEmpty ? 0 : searchResults.count - 1
        revealCurrentSearchResult()
    }

    /// Whether Find Next and Find Previous have something to do: matches to step through, or new text to search for.
    public var canStepFind: Bool {
        guard isSearching else { return false }
        let textChanged = searchText != searchResultsQuery
        return textChanged ? !searchText.isEmpty : !searchResults.isEmpty
    }

    /// Steps to the next older match, away from the newest one a search starts at. When the text changed since the
    /// last search, searches instead.
    public func findNext() {
        stepSearch(by: -1)
    }

    /// Steps to the next newer match. When the text changed since the last search, searches instead.
    public func findPrevious() {
        stepSearch(by: 1)
    }

    private func stepSearch(by offset: Int) {
        guard searchText == searchResultsQuery else {
            performSearch()
            return
        }
        guard !searchResults.isEmpty else { return }
        currentSearchIndex = (currentSearchIndex + offset + searchResults.count) % searchResults.count
        revealCurrentSearchResult()
    }

    private var searchMatches: [UUID] {
        messages
            .filter { $0.matchesSearch(searchResultsQuery) }
            .map(\.id)
    }

    private func revealCurrentSearchResult() {
        guard let currentSearchResultID else { return }
        scroller.reveal(currentSearchResultID)
    }

    /// Results are ids of loaded messages, and a published window can have lost some. The current result stays
    /// selected while its message is loaded, and nothing is scrolled to.
    private func refreshSearchResults() {
        guard !searchResultsQuery.isEmpty else { return }
        let matches = searchMatches
        guard matches != searchResults else { return }
        let current = currentSearchResultID
        searchResults = matches
        currentSearchIndex = current.flatMap { matches.firstIndex(of: $0) } ?? min(currentSearchIndex, max(0, matches.count - 1))
    }

    func dismissSearch() {
        isSearching = false
        searchText = ""
        searchResultsQuery = ""
        searchResults = []
        currentSearchIndex = 0
    }

    public func toggleSearch() {
        if isSearching {
            dismissSearch()
        } else {
            isSearching = true
        }
    }

    // MARK: - Link Previews

    /// Prefetched previews by URL string. The service's cache is not observable, so reading this is what redraws a
    /// bubble once its preview arrives.
    private var prefetchedLinkPreviews: [String: LinkPreview] = [:]

    func linkPreview(for message: ChatMessage) -> LinkPreview? {
        guard let url = previewURL(of: message) else { return nil }
        return prefetchedLinkPreviews[url] ?? environment.linkPreviewService.cachedPreview(for: url)
    }

    /// The link each loaded message shows a preview for, and the body it was found in. Finding a link costs a pass
    /// of the link detector, which building the rows would otherwise repeat for every loaded message.
    @ObservationIgnored private var previewURLs: [UUID: (body: String, url: String?)] = [:]

    /// A body that only repeats an attachment's link has no preview: fetching one would request the file on sight, which is the
    /// attachment's decision to make. For the same reason, a link to one of the message's pictures has none within other text.
    /// A reply is taken without its quote, whose link belongs to the message it answers.
    private func previewURL(of message: ChatMessage) -> String? {
        let message = message.hidingReplyFallback()
        if let known = previewURLs[message.id], known.body == message.body { return known.url }
        let url = message.bodyIsAttachmentLink ? nil : Self.previewableURL(in: message.body, besides: message.attachments.pictureAddresses)
        previewURLs[message.id] = (message.body, url)
        return url
    }

    private static func previewableURL(in body: String, besides pictures: Set<URL>) -> String? {
        let range = NSRange(body.startIndex..., in: body)
        return MessageLinks.detector.matches(in: body, range: range).lazy
            .compactMap(\.url)
            .firstPreviewable(besides: pictures)?
            .absoluteString
    }

    /// Fetches link previews for message URLs not yet in the service's cache.
    private func prefetchLinkPreviews() {
        let service = environment.linkPreviewService
        for message in messages {
            guard let urlString = previewURL(of: message),
                  service.cachedPreview(for: urlString) == nil,
                  let url = URL(string: urlString) else { continue }
            Task { [weak self] in
                guard let preview = try? await service.fetchPreview(for: url),
                      let self, prefetchedLinkPreviews[urlString] == nil else { return }
                prefetchedLinkPreviews[urlString] = preview
            }
        }
    }

    /// Reads the previews the store already has for `entering` into memory before their messages are published, so
    /// the rows are built with their previews and do not grow afterwards.
    private func loadStoredPreviews(for entering: [ChatMessage]) async {
        let service = environment.linkPreviewService
        for message in entering {
            guard let urlString = previewURL(of: message), service.cachedPreview(for: urlString) == nil else { continue }
            _ = await service.storedPreview(for: urlString)
        }
    }

    // MARK: - Attachments

    public func showFileImporter() {
        isShowingFileImporter = true
    }

    func addAttachment(url: URL) {
        let mimeType = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"

        let draft = DraftAttachment(
            url: url,
            fileName: url.lastPathComponent,
            mimeType: mimeType
        )
        if pendingAttachments.isEmpty {
            sendsAttachmentsDirectly = false
        }
        pendingAttachments.append(draft)
    }

    func removeAttachment(id: UUID) {
        pendingAttachments.removeAll { $0.id == id }
    }

    func clearAttachments() {
        pendingAttachments = []
    }

    func sendAttachments() async {
        guard let accountID = resolvedAccountID, let conversation else { return }

        let directly = sendsAttachmentsDirectly
        // An uploaded file goes out as a message, which the contact's unanswered request for unencrypted messages
        // blocks. The files stay queued instead of being uploaded for nothing.
        if !directly, let request = liveConversation?.unansweredPlaintextRequest {
            showPlaintextRequestBlockingFiles(requester: request.requester, reason: request.reason)
            return
        }

        let attachmentsToSend = pendingAttachments
        answerNewMessages()
        clearAttachments()
        lastSendError = nil

        if directly {
            await sendDirectly(attachmentsToSend, in: conversation, accountID: accountID)
        } else {
            await upload(attachmentsToSend, in: conversation, accountID: accountID)
        }
    }

    /// Only a chat with one contact sends directly, so no room can refuse the files.
    private func sendDirectly(_ attachments: [DraftAttachment], in conversation: Conversation, accountID: UUID) async {
        for attachment in attachments {
            do {
                // Returns once the file has its row in the chat, which reports how the transfer goes from there.
                try await environment.fileTransferService.startDirectTransfer(url: attachment.url, in: conversation, accountID: accountID)
            } catch {
                lastSendError = error.localizedDescription
            }
        }
    }

    /// Every file gets its bubble at once, in the order chosen, and then they upload one after another. A file that
    /// cannot be read gets no bubble and shows as a send error. A failure stays
    /// in its file's bubble. What refuses the rest, the room putting the user out or the contact's request for
    /// unencrypted messages, puts the file and the ones still waiting back in the queue instead.
    private func upload(_ attachments: [DraftAttachment], in conversation: Conversation, accountID: UUID) async {
        let service = environment.fileTransferService
        var queued: [(attachment: DraftAttachment, id: UUID)] = []
        for attachment in attachments {
            do {
                try queued.append((attachment, service.queueUpload(url: attachment.url, in: conversation, accountID: accountID)))
            } catch {
                lastSendError = error.localizedDescription
            }
        }
        // The file at `index`, unless the user stopped it, and the files after it still waiting their turn go back in the
        // queue without bubbles.
        func putBack(from index: Int) {
            let returned = queued[index...].enumerated().filter { offset, entry in
                offset == 0 ? !service.wasUploadStopped(id: entry.id) : service.isUploadWaiting(id: entry.id)
            }.map(\.element)
            for entry in returned {
                service.removeUpload(id: entry.id)
            }
            requeue(returned.map(\.attachment))
        }
        for (index, entry) in queued.enumerated() {
            // One the user stopped, retried or removed meanwhile is left as it is.
            guard service.isUploadWaiting(id: entry.id) else { continue }
            // The room may put the user out while the files upload.
            guard !blocksRoomSend else {
                putBack(from: index)
                return
            }
            do {
                try await service.runUpload(id: entry.id)
            } catch let ChatService.ChatServiceError.plaintextRequested(requester, reason) {
                putBack(from: index)
                showPlaintextRequestBlockingFiles(requester: requester, reason: reason)
                return
            } catch {
                // Being put out of the room fails the file as not in the room, or in other ways, such as a member list
                // the room no longer gives out.
                let isNotInRoom = if case ChatService.ChatServiceError.notInRoom = error { true } else { false }
                if isNotInRoom || blocksRoomSend {
                    putBack(from: index)
                    return
                }
            }
        }
    }

    /// Puts files back in the queue, ahead of any added meanwhile.
    private func requeue(_ attachments: [DraftAttachment]) {
        pendingAttachments = attachments + pendingAttachments
    }

    /// Send Unencrypted resends only text, so the banner does not offer it for files.
    private func showPlaintextRequestBlockingFiles(requester: String, reason: String?) {
        clearSendError()
        plaintextRequest = (requester, reason)
    }
}

private extension ChatMessage {
    /// The emoji the user has on the message, each as the key all its spellings share.
    var ownReactionKeys: Set<String> {
        Set(reactions.first(where: \.reactor.isOwn)?.emojis.map(ReactionEmoji.key(of:)) ?? [])
    }
}
