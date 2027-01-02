import DuckoCore
import SwiftUI

/// App-owned state for the single tabbed chat window. Retains each open tab's
/// `ChatWindowState` in `states` so switching tabs never destroys per-conversation UI
/// state (draft, search, reply/edit, sidebar). Tabs are keyed by `ConversationKey`
/// (account + full JID, a bare one in its normalized form), so the same peer JID under two accounts opens two
/// distinct tabs, and a MUC PM (`room@conf/nick`) stays distinct from the room (`room@conf`).
@MainActor @Observable
public final class ChatContainerState {
    public private(set) var orderedTabs: [ConversationKey] = [] {
        didSet { saveTabs() }
    }

    private var states: [ConversationKey: ChatWindowState] = [:]
    public var selectedKey: ConversationKey? {
        didSet {
            saveTabs()
            selectedState?.isShown = isWindowOpen
            // The chat window's one file importer rebinds to the newly selected tab, so the outgoing tab's request
            // would otherwise reopen the picker when that tab comes back.
            guard let oldValue, oldValue != selectedKey else { return }
            states[oldValue]?.isShowingFileImporter = false
            // The same goes for the one fingerprint sheet.
            states[oldValue]?.isShowingDeviceFingerprints = false
            states[oldValue]?.isShown = false
            states[oldValue]?.leaveNewMessages()
        }
    }

    /// Counts the requests to scroll the selected tab into view that can leave the selection as it is: its chat was
    /// picked again, or the Window menu moved it.
    private(set) var revealRequests = 0

    /// Whether the chat window is open. Saved with the tabs, so a relaunch knows whether to bring it back. Reading
    /// positions last while it is open, so closing it puts every tab back at its newest message. Opening it shows what
    /// came while it was closed, also behind the window the user is in.
    public var isWindowOpen = false {
        didSet {
            saveTabs()
            guard oldValue != isWindowOpen else { return }
            selectedState?.isShown = isWindowOpen
            guard !isWindowOpen else {
                syncActiveConversation(showsNewMessages: true)
                return
            }
            for state in states.values {
                state.isShowingDeviceFingerprints = false
                state.leaveNewMessages()
                state.scroller.reset(to: .newest)
            }
        }
    }

    /// Whether the chat window is the focused window of the active app.
    public var isWindowFocused = false {
        didSet { inViewChanged(from: oldValue && !isOpeningQuietly) }
    }

    /// Set while the window, just opened or open already, is being put behind the window the user is in. It can be the
    /// focused window for a moment then, without the user having gone to it.
    public var isOpeningQuietly = false {
        didSet { inViewChanged(from: isWindowFocused && !oldValue) }
    }

    /// Whether the user is looking at the chat window. The selected tab is the active conversation only while they
    /// are: messages arriving in a chat window that is closed, behind another window or still being put there, or in a
    /// backgrounded app are unread, not seen.
    private var isInView: Bool {
        isWindowFocused && !isOpeningQuietly
    }

    private func inViewChanged(from wasInView: Bool) {
        guard isInView != wasInView else { return }
        syncActiveConversation(showsNewMessages: true)
    }

    /// Call when the selected chat's unread count changed. Messages that went unread, such as those catch-up found, are
    /// shown from the first one on, and count as read only after that.
    func unreadCountChanged() {
        guard let selectedState else { return }
        if selectedState.unreadCount > 0 {
            syncActiveConversation(showsNewMessages: true)
        } else if environment.chatService.activeConversationID != selectedState.conversation?.id {
            // Only the active conversation is read here.
            selectedState.newMessagesWereReadElsewhere()
        }
    }

    /// Whether the user is looking at the selected chat's newest messages. Scrolled up into earlier messages, what
    /// arrives is below the fold: it stays unread, and nobody is told it was read. With no tab selected, nothing is
    /// seen.
    private var isSelectedChatSeen: Bool {
        isInView && (selectedState?.isAtNewest ?? false)
    }

    /// Makes the selected tab the active conversation while it is seen, and no conversation otherwise. With
    /// `showsNewMessages`, it first shows the messages that arrived while the tab was not selected or not seen, and where
    /// the new ones start, which can leave the newest one out of view.
    private func syncActiveConversation(showsNewMessages: Bool) {
        if isSelectedChatSeen, let selectedState {
            scheduleActivation(of: selectedState, showsNewMessages: showsNewMessages)
        } else {
            scheduleDeactivation()
            if showsNewMessages, let selectedState {
                Task { await selectedState.showNewMessages() }
            }
        }
    }

    /// Drives the container-owned New Chat sheet so the tab-bar "+" and the menu-bar
    /// New Chat command work when the chat window is frontmost — the Contacts window
    /// (owner of the original new-chat sheet) isn't the focused scene then. A new request replaces a sheet already up.
    var newChatRequest: NewChatRequest?

    private let environment: AppEnvironment
    private let defaults: UserDefaults
    /// One for the app, so every chat ranks by the same counts.
    private let reactionSuggestions: ReactionSuggestions

    public init(environment: AppEnvironment, defaults: UserDefaults) {
        self.environment = environment
        self.defaults = defaults
        self.reactionSuggestions = ReactionSuggestions(defaults: defaults)

        environment.omemoService.onTrustDecision = { [weak self] accountID, peerJID, deviceID, isApproved in
            guard let self else { return }
            // Every tab, selected or not, can wait for the decision.
            for state in states.values {
                state.noteTrustDecision(accountID: accountID, peerJID: peerJID, deviceID: deviceID, isApproved: isApproved)
            }
        }

        // Here rather than in the chat window's view, so no tab outlives its conversation while the window is closed.
        Task { [weak self] in
            let staleTabs = Observations<[ConversationKey], Never>.untilFinished { [weak self] in
                guard let self else { return .finish }
                return .next(self.staleTabs)
            }
            for await keys in staleTabs {
                for key in keys {
                    self?.close(key)
                }
            }
        }
    }

    public var selectedState: ChatWindowState? {
        selectedKey.flatMap { states[$0] }
    }

    /// The tab whose call something stands in the way of. It can be another than the selected one, since that shows only
    /// after some seconds.
    var stateWithCallQuestion: ChatWindowState? {
        orderedTabs.lazy.compactMap { self.states[$0] }.first { $0.callQuestion != nil }
    }

    public var hasTabs: Bool {
        !orderedTabs.isEmpty
    }

    /// False while the New Chat sheet, the file importer or the fingerprint sheet is up: tab shortcuts still reach the
    /// window behind them, and a switch would rebind the open importer to another tab and close the fingerprint sheet.
    public var canCycleTabs: Bool {
        orderedTabs.count > 1 && newChatRequest == nil && selectedState?.isShowingFileImporter != true && !isFingerprintSheetOpen
    }

    private var isFingerprintSheetOpen: Bool {
        states.values.contains(where: \.isShowingDeviceFingerprints)
    }

    /// What was held while the sheet was open can go out now, in every tab.
    private func fingerprintSheetClosed() {
        for state in states.values {
            state.finishApproval()
        }
    }

    public func state(for key: ConversationKey) -> ChatWindowState? {
        states[key]
    }

    func badgedUnreadCount(of key: ConversationKey) -> Int {
        states[key]?.badgedUnreadCount ?? 0
    }

    // MARK: - Tab Lifecycle

    /// `jidString` may be a bare address in any spelling. A private chat's address with a nickname is taken as it is.
    /// `draft` goes into the message field unsent, unless the field already holds text.
    public func open(_ jidString: String, accountID: UUID?, draft: RedactedText? = nil) {
        let key = ConversationKey(accountID: accountID, jid: JIDValidation.normalizedBareJID(jidString) ?? jidString)
        if states[key] == nil {
            addTab(key, selecting: true)
        } else {
            select(key)
        }
        fillIn(draft, in: key)
    }

    /// Adds a tab without switching to it. It becomes the selected tab only when there is no other. `draft` goes into the
    /// message field as in `open`.
    public func openInBackground(_ jidString: String, accountID: UUID?, draft: RedactedText? = nil) {
        let key = ConversationKey(accountID: accountID, jid: JIDValidation.normalizedBareJID(jidString) ?? jidString)
        if states[key] == nil {
            addTab(key, selecting: selectedKey == nil)
        }
        fillIn(draft, in: key)
    }

    private func fillIn(_ draft: RedactedText?, in key: ConversationKey) {
        guard let draft else { return }
        states[key]?.fillIn(draft)
    }

    private func addTab(_ key: ConversationKey, selecting: Bool) {
        let state = ChatWindowState(jidString: key.jid, accountID: key.accountID, environment: environment, reactionSuggestions: reactionSuggestions)
        // Arriving at the newest message is what makes a chat seen, and leaving it what ends that.
        state.scroller.onIsAtNewestChange = { [weak self, weak state] in
            guard let self, let state, state === selectedState else { return }
            syncActiveConversation(showsNewMessages: false)
        }
        state.isFingerprintSheetOpen = { [weak self] in self?.isFingerprintSheetOpen ?? false }
        state.onFingerprintSheetClose = { [weak self] in self?.fingerprintSheetClosed() }
        states[key] = state
        orderedTabs.append(key)
        if selecting {
            selectedKey = key
            syncActiveConversation(showsNewMessages: false)
        }
        Task { [weak self] in
            await state.load()
            // The tab may have been deselected, closed or opened anew meanwhile.
            guard let self, state === selectedState else { return }
            syncActiveConversation(showsNewMessages: true)
        }
    }

    public func select(_ key: ConversationKey) {
        guard states[key] != nil else { return }
        revealRequests += 1
        guard selectedKey != key else { return }
        selectedKey = key
        syncActiveConversation(showsNewMessages: true)
    }

    public func selectNextTab() {
        selectTab(offsetBy: 1)
    }

    public func selectPreviousTab() {
        selectTab(offsetBy: -1)
    }

    private func selectTab(offsetBy offset: Int) {
        guard orderedTabs.count > 1, let selectedKey, let index = orderedTabs.firstIndex(of: selectedKey) else { return }
        select(orderedTabs[(index + offset + orderedTabs.count) % orderedTabs.count])
    }

    /// Moves a tab to its final `index`, or to the nearest end when there is no such place.
    func moveTab(_ key: ConversationKey, to index: Int) {
        guard let currentIndex = orderedTabs.firstIndex(of: key) else { return }
        var tabs = orderedTabs
        tabs.remove(at: currentIndex)
        tabs.insert(key, at: min(max(index, 0), tabs.count))
        // Assigning saves the tabs, so a move to the place the tab already has assigns nothing.
        guard tabs != orderedTabs else { return }
        orderedTabs = tabs
    }

    func moveTab(_ key: ConversationKey, by offset: Int) {
        guard let index = orderedTabs.firstIndex(of: key) else { return }
        moveTab(key, to: index + offset)
    }

    func canMoveTab(_ key: ConversationKey, by offset: Int) -> Bool {
        guard let index = orderedTabs.firstIndex(of: key) else { return false }
        return orderedTabs.indices.contains(index + offset)
    }

    public func moveSelectedTab(by offset: Int) {
        guard let selectedKey else { return }
        moveTab(selectedKey, by: offset)
        revealRequests += 1
    }

    /// False also while tab cycling pauses, since the menu command still reaches the window behind a sheet.
    public func canMoveSelectedTab(by offset: Int) -> Bool {
        guard canCycleTabs, let selectedKey else { return false }
        return canMoveTab(selectedKey, by: offset)
    }

    public func close(_ key: ConversationKey) {
        guard let index = orderedTabs.firstIndex(of: key) else { return }
        orderedTabs.remove(at: index)
        states.removeValue(forKey: key)?.close()

        guard selectedKey == key else { return }
        // Pick the tab that shifted into this slot, else the new last tab.
        selectedKey = orderedTabs.indices.contains(index) ? orderedTabs[index] : orderedTabs.last
        syncActiveConversation(showsNewMessages: true)
    }

    public func closeAll() {
        orderedTabs.removeAll()
        let closedStates = states.values
        states.removeAll()
        for state in closedStates {
            state.close()
        }
        selectedKey = nil
        scheduleDeactivation()
    }

    /// Shows an empty New Chat sheet, or leaves one that is already up as the user filled it in.
    public func newChat() {
        guard newChatRequest == nil else { return }
        newChatRequest = NewChatRequest()
    }

    /// Shows a New Chat sheet that starts with `address`. The chat it opens gets `draft` as `open` does.
    public func newChat(address: String, draft: RedactedText?) {
        newChatRequest = NewChatRequest(address: address, draft: draft)
    }

    /// The tabs of an account whose chats the app does not show, such as one that was disabled or removed. Also those whose
    /// conversation the app no longer shows, such as a deleted room's. A tab that is still loading or failed to load has
    /// no conversation and goes only with its account.
    private var staleTabs: [ConversationKey] {
        guard !orderedTabs.isEmpty else { return [] }
        let accountService = environment.accountService
        let shownAccounts = Dictionary(
            environment.chatService.shownConversations.map { ($0.id, $0.accountID) }, uniquingKeysWith: { first, _ in first }
        )
        return orderedTabs.filter { key in
            if let accountID = key.accountID, !accountService.showsChats(of: accountID) { return true }
            guard let conversation = states[key]?.conversation else { return false }
            return shownAccounts[conversation.id] != conversation.accountID
        }
    }

    // MARK: - Restoring After a Relaunch

    private struct SavedTabs: Codable {
        let orderedTabs: [ConversationKey]
        let selectedKey: ConversationKey?
        let isWindowOpen: Bool
    }

    private enum Keys {
        static let savedTabs = "chatSavedTabs"
    }

    private var hasRestoredTabs = false
    private var isQuitting = false

    /// Reopens the tabs that were open when the app last ran, leaving out those of an account that is gone or
    /// disabled. Returns whether the chat window was open then and has a tab to show. Call after the accounts have
    /// loaded: before that, every tab counts as belonging to no account and is left out.
    public func restoreTabs() -> Bool {
        guard !hasRestoredTabs else { return false }
        // What is open now replaces the last session's record, whether or not there was one to restore.
        defer {
            hasRestoredTabs = true
            saveTabs()
        }
        guard let data = defaults.data(forKey: Keys.savedTabs),
              let saved = try? JSONDecoder().decode(SavedTabs.self, from: data) else { return false }

        let enabledAccountIDs = Set(environment.accountService.enabledAccounts.map(\.id))
        let tabs = saved.orderedTabs.filter { key in
            guard let accountID = key.accountID else { return false }
            return enabledAccountIDs.contains(accountID)
        }
        let savedSelection = saved.selectedKey.flatMap { tabs.contains($0) ? $0 : nil }
        // A chat opened before this ran is the one the user asked for, so it stays selected.
        let selected = selectedKey ?? savedSelection ?? tabs.first
        for key in tabs where states[key] == nil {
            addTab(key, selecting: key == selected)
        }
        return saved.isWindowOpen && hasTabs
    }

    /// Call when the app starts to quit. Its windows close on the way out, which is not the user closing the chat
    /// window, so what is saved stays as it was at that moment.
    public func stopSavingTabs() {
        isQuitting = true
    }

    private func saveTabs() {
        // Until the last session's tabs are back, saving would replace them with a launch's empty window.
        guard hasRestoredTabs, !isQuitting else { return }
        let saved = SavedTabs(orderedTabs: orderedTabs, selectedKey: selectedKey, isWindowOpen: isWindowOpen)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        defaults.set(data, forKey: Keys.savedTabs)
    }

    // MARK: - Activation

    /// Bumped on every activation request. A stale activation still mid-`await` when the
    /// user selects a newer tab finds its generation no longer current and discards itself,
    /// rather than re-pointing the active conversation (and marking it read) behind the
    /// now-visible tab.
    @ObservationIgnored private var activationGeneration = 0

    private func scheduleActivation(of state: ChatWindowState, showsNewMessages: Bool) {
        activationGeneration += 1
        let generation = activationGeneration
        Task { await activate(state, generation: generation, showsNewMessages: showsNewMessages) }
    }

    /// Clears `ChatService.activeConversationID` while nobody is looking at a conversation. Otherwise
    /// it keeps pointing at one, which `ChatService` treats as active — auto-marking its incoming
    /// messages read and suppressing their unread count.
    private func scheduleDeactivation() {
        activationGeneration += 1
        let generation = activationGeneration
        Task {
            guard generation == activationGeneration else { return }
            await environment.chatService.selectConversation(nil)
        }
    }

    /// Re-points `ChatService.activeConversationID` at the now-visible tab and refreshes
    /// its messages. `selectConversation` reloads `ChatService.messages` and marks read but
    /// does not touch the tab's retained `ChatWindowState.messages`, so we refresh it
    /// directly rather than relying on the order/equality-fragile `.onChange` observers —
    /// otherwise a freshly-activated hidden tab could be marked read while showing stale
    /// messages received while it was hidden.
    private func activate(_ state: ChatWindowState, generation: Int, showsNewMessages: Bool) async {
        func isCurrent() -> Bool {
            generation == activationGeneration && isSelectedChatSeen
        }
        guard isCurrent() else { return }
        let chatService = environment.chatService
        let conversation = state.conversation
        if chatService.activeConversationID != conversation?.id {
            // Until this tab is activated, the chat shown before must not stay active, or its incoming messages are marked
            // read behind this tab, and for good if this one fails to load.
            await chatService.selectConversation(nil)
        }
        // A tab still loading is activated once it has loaded.
        guard let conversation, isCurrent() else { return }
        // Looked up first: a catch-up that ends while the new messages are shown leaves its own out of them.
        let wasCatchingUp = chatService.isCatchingUp(on: conversation)
        if showsNewMessages {
            await state.showNewMessages()
            // The transcript now puts the new messages in view, and the chat is activated once its newest one is seen.
            guard isCurrent() else { return }
        }
        // Catch-up may still find messages, which show once it ends and must not be read before that.
        let waitedForCatchUp = await chatService.finishCatchUp(of: conversation)
        if waitedForCatchUp || wasCatchingUp {
            guard isCurrent() else { return }
            await state.showNewMessages()
            guard isCurrent() else { return }
        }
        state.scroller.releaseNewMessages()
        await chatService.selectConversation(conversation.id, accountID: state.resolvedAccountID)
        guard generation == activationGeneration else { return }
        await state.refreshMessages()
    }
}
