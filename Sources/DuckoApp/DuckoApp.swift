import AppKit
import DuckoCore
import DuckoData
import DuckoMedia
import DuckoUI
import Logging
import SwiftData
import SwiftUI

private let log = Logger(label: "im.ducko.app.lifecycle")

@main
struct DuckoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var environment: AppEnvironment
    @State private var chatContainer: ChatContainerState
    @State private var transcriptScope = TranscriptScope()
    @State private var windowPrefills: WindowPrefills
    @State private var linkOpener: XMPPLinkOpener
    @State private var generalPreferences = GeneralPreferences()
    @State private var statusBarPreferences: StatusBarPreferences
    @State private var contactList = ContactListWindowState()
    @State private var updateManager = UpdateManager()
    @State private var notificationManager: NotificationManager
    @State private var dockStatusIcon: DockStatusIcon
    @State private var callMenuBar: CallMenuBarModel
    @State private var ringingPanel: RingingPanel
    @State private var callSounds: CallSounds
    @State private var callVideo: CallVideoModel
    @State private var screenBorder: ScreenBorder
    @State private var importActivity = ImportActivity()
    @FocusedValue(\.chatWindowState) private var focusedChatWindowState
    @FocusedValue(\.contactListWindowState) private var focusedContactListWindowState
    @FocusedValue(\.transcriptViewerState) private var focusedTranscriptViewerState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    init() {
        LoggingConfiguration.bootstrap()
        NSApplication.shared.setActivationPolicy(.regular)
        do {
            let container = try ModelContainerFactory.makeContainer()
            let store = SwiftDataPersistenceStore(modelContainer: container)
            let omemoStore = SwiftDataOMEMOStore(modelContainer: container)
            let transcripts = FileTranscriptStore.makeDefault()
            let env = AppEnvironment(
                store: store, transcripts: transcripts, omemoStore: omemoStore, linkPreviewFetcher: LPLinkPreviewFetcher(), networkPath: .system,
                browserAuthorizer: WebAuthenticationSessionAuthorizer(), callEngine: WebRTCCallEngine()
            )
            self.environment = env
            let chatContainer = ChatContainerState(environment: env, defaults: PreferencesDefaults.store)
            self.chatContainer = chatContainer
            let windowPrefills = WindowPrefills()
            self.windowPrefills = windowPrefills
            let linkOpener = XMPPLinkOpener(environment: env, chatContainer: chatContainer, prefills: windowPrefills)
            self.linkOpener = linkOpener
            let statusBarPreferences = StatusBarPreferences()
            self.statusBarPreferences = statusBarPreferences
            self.dockStatusIcon = DockStatusIcon(
                environment: env, preferences: statusBarPreferences, helpers: Bundle.main.bundleURL.appending(path: "Contents/Helpers")
            )
            self.notificationManager = NotificationManager(environment: env)
            self.callMenuBar = CallMenuBarModel(environment: env)
            self.ringingPanel = RingingPanel(model: IncomingCallModel(environment: env))
            self.callSounds = CallSounds(calls: env.callService)
            self.callVideo = CallVideoModel(environment: env) { AnyView(CallPictureView($0, isMirrored: $1)) }
            self.screenBorder = ScreenBorder(environment: env)
            AppStateObserver.observe(accountService: env.accountService)
            AppDelegate.environment = env
            AppDelegate.chatContainer = chatContainer
            AppDelegate.linkOpener = linkOpener
        } catch {
            fatalError("Failed to create model container: \(error)")
        }
    }

    /// Built from the app-owned container + `openWindow` so every scene shares one
    /// open-chat behavior: create/select the tab, then surface the single chat window.
    /// The chat of a room the join created comes up behind that room's Room Settings. A join that ends after the user
    /// opened a newer link only adds a tab.
    private var openChatAction: OpenChatAction {
        OpenChatAction(prefills: windowPrefills) { jidString, accountID in
            chatContainer.open(jidString, accountID: accountID)
            openChatWindow()
        } joinedRoomHandler: { roomJIDString, accountID, draft in
            chatContainer.open(roomJIDString, accountID: accountID, draft: draft)
            if environment.chatService.isRoomNewlyCreated(jidString: roomJIDString, accountID: accountID) {
                showChatWindowQuietly(behind: "room-settings")
            } else {
                openChatWindow()
            }
        } backgroundHandler: { roomJIDString, accountID, draft in
            chatContainer.openInBackground(roomJIDString, accountID: accountID, draft: draft)
        } callHandler: { jidString, accountID in
            chatContainer.open(jidString, accountID: accountID)
            openChatWindow()
            Task { await chatContainer.state(for: ConversationKey(accountID: accountID, jid: jidString))?.placeCall() }
        }
    }

    private var openXMPPLinkAction: OpenXMPPLinkAction {
        OpenXMPPLinkAction { [linkOpener] link, accountID in
            linkOpener.open(link, clickedIn: accountID)
        }
    }

    /// Brings the chat window up because the user asked for it. One that is just opening behind another window stays in
    /// front from here on.
    private func openChatWindow() {
        QuietWindow.stopWatching()
        openWindow(id: "chat")
    }

    /// Shows the chat window behind the window the user is in, or right behind `group`, as `QuietWindow.show` does.
    private func showChatWindowQuietly(behind group: String? = nil) {
        QuietWindow.show(identifier: "chat", behind: group) {
            openWindow(id: "chat")
        } settling: {
            chatContainer.isOpeningQuietly = $0
        }
    }

    private func editProfile(of account: Account) {
        openWindow(id: "profile", value: ProfileWindowRef(accountID: account.id))
    }

    var body: some Scene {
        // Here, because the link that launches the app arrives before any window appears.
        linkOpener.openWindow = { openWindow(id: $0) }
        linkOpener.openChatWindow = openChatWindow
        return scenes
    }

    /// `AppDelegate` takes the links other apps open, so no `Window` or `WindowGroup` matches an external event. SwiftUI
    /// would otherwise open or rebuild a window for each link.
    @SceneBuilder private var scenes: some Scene {
        Window("Welcome", id: "welcome") {
            WelcomeView()
                .environment(environment)
                .environment(importActivity)
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 400, height: 520)
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        // Opened only while no account exists, so the Window menu doesn't list it.
        .commandsRemoved()

        Window("Contacts", id: "contacts") {
            ContentView()
                .environment(environment)
                .environment(chatContainer)
                .environment(transcriptScope)
                .environment(statusBarPreferences)
                .environment(contactList)
                .environment(\.openChat, openChatAction)
                .task {
                    notificationManager.requestAuthorization()
                    wireNotifications()
                    wireCallVideo()
                }
                .onChange(of: environment.accountService.accounts.isEmpty, initial: true) { _, isEmpty in
                    if !isEmpty { linkOpener.openWaitingLink() }
                }
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 280, height: 320)
        .defaultPosition(.topLeading)
        .defaultLaunchBehavior(.presented)
        // The coordinator owns the frame; the `windowWillResize` gate vetoes
        // user drags on the auto-size axes. `.automatic` resolves to
        // `.contentMinSize` for a `Window`, so the matched `.frame(minWidth:
        // minHeight:)` must track the coordinator's lower bound — otherwise
        // SwiftUI snaps the window when the chrome grows.
        .windowResizability(.automatic)

        Window("Chat", id: "chat") {
            ChatContainerView()
                .environment(environment)
                .environment(chatContainer)
                .environment(transcriptScope)
                .environment(callVideo)
                .environment(contactList)
                .environment(\.openChat, openChatAction)
                .environment(\.openXMPPLink, openXMPPLinkAction)
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 500, height: 450)
        .windowResizability(.contentMinSize)

        Window("Video", id: CallVideoWindow.id) {
            CallVideoWindow()
                .environment(environment)
                .environment(callVideo)
        }
        .handlesExternalEvents(matching: [])
        .windowToolbarStyle(.unifiedCompact)
        .windowResizability(.contentMinSize)
        .defaultWindowPlacement { _, _ in
            CallWindowPlacement.initial(for: environment.callService.current)
        }
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        // It opens with a picture to show, so the Window menu doesn't offer to open it.
        .commandsRemoved()

        WindowGroup("Contact Info", id: "contact-info", for: ContactInfoRef.self) { $ref in
            ContactInfoWindow(ref: $ref)
                .environment(environment)
                .environment(contactList)
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 400, height: 640)
        // Opened only for a contact, so File ▸ New offers no empty Contact Info window.
        .commandsRemoved()

        Window("Import from Adium", id: "import-adium") {
            ImportFromAdiumWindow()
                .environment(environment)
                .environment(importActivity)
        }
        .handlesExternalEvents(matching: [])
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        // Opened only from the File menu, so the Window menu doesn't list it.
        .commandsRemoved()

        WindowGroup("My Profile", id: "profile", for: ProfileWindowRef.self) { $ref in
            if let ref {
                ProfileWindow(ref: ref)
                    .environment(environment)
            }
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 400, height: 600)
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        // Opened only for an account, so File ▸ New offers no empty My Profile window.
        .commandsRemoved()

        // Add Contact, Join Room and Bookmarks open from the File and Contact menus, which turn them off without an
        // account, so the Window menu doesn't list them.
        Window("Add Contact", id: "add-contact") {
            AddContactWindow()
                .environment(environment)
                .environment(contactList)
                .environment(windowPrefills)
        }
        .handlesExternalEvents(matching: [])
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Window("Join Room", id: "join-room") {
            JoinRoomWindow()
                .environment(environment)
                .environment(contactList)
                .environment(windowPrefills)
                .environment(\.openChat, openChatAction)
        }
        .handlesExternalEvents(matching: [])
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Window("Bookmarks", id: "bookmarks") {
            BookmarksWindow()
                .environment(environment)
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 400, height: 300)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Window("Custom Status", id: "custom-status") {
            CustomStatusWindow()
                .environment(environment)
                .environment(statusBarPreferences)
        }
        .handlesExternalEvents(matching: [])
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)

        WindowGroup("Invite to Room", id: "invite", for: RoomInviteRef.self) { $ref in
            if let ref {
                InviteWindow(ref: ref)
                    .environment(environment)
                    .environment(contactList)
            }
        }
        .handlesExternalEvents(matching: [])
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        // Opened only for a room, so File ▸ New offers no empty Invite window.
        .commandsRemoved()

        WindowGroup("New Group", id: "new-group", for: NewGroupRef.self) { $ref in
            if let ref {
                NewGroupWindow(ref: ref)
                    .environment(environment)
                    .environment(contactList)
            }
        }
        .handlesExternalEvents(matching: [])
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        // Opened only for a contact, so File ▸ New offers no empty New Group window.
        .commandsRemoved()

        WindowGroup("Room Settings", id: "room-settings", for: RoomSettingsRef.self) { $ref in
            if let ref {
                RoomSettingsWindow(ref: ref)
                    .environment(environment)
                    .environment(contactList)
            }
        }
        .handlesExternalEvents(matching: [])
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        // Opened only for a room, so File ▸ New offers no empty Room Settings window.
        .commandsRemoved()

        Window("Chat History", id: "transcripts") {
            TranscriptViewerWindow()
                .environment(environment)
                .environment(transcriptScope)
                .environment(\.openXMPPLink, openXMPPLinkAction)
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 900, height: 600)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    updateManager.checkForUpdates()
                }
                .disabled(!updateManager.canCheckForUpdates)

                Button("Install Command Line Tools…") {
                    CLIInstaller.installCLITools()
                }
            }

            CommandGroup(after: .newItem) {
                Button("New Chat") {
                    openChatWindow()
                    chatContainer.newChat()
                }
                .keyboardShortcut("n")

                Button("Join Room…") {
                    openWindow(id: "join-room")
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(environment.accountService.accounts.isEmpty)

                Button("Bookmarks…") {
                    openWindow(id: "bookmarks")
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(environment.accountService.accounts.isEmpty)

                Divider()

                Button("Chat History") {
                    openWindow(id: "transcripts")
                }
                .keyboardShortcut("t", modifiers: [.command, .option])

                Divider()

                Button("Import from Adium…") {
                    openWindow(id: "import-adium")
                }
            }

            // Replaces the default Close / Close All pair: its Option-alternate Close All claims ⌥⌘W, which SwiftUI
            // then drops from any later item.
            CommandGroup(replacing: .saveItem) {
                Button("Close") {
                    NSApp.keyWindow?.performClose(nil)
                }
                .keyboardShortcut("w")

                Button("Close All Chats") {
                    chatContainer.closeAll()
                    dismissWindow(id: "chat")
                }
                .keyboardShortcut("w", modifiers: [.command, .option])
                .accessibilityIdentifier("close-all-chats-menu")
                .disabled(!chatContainer.hasTabs)
            }

            CommandMenu("Contact") {
                Button("Add Contact…") {
                    openWindow(id: "add-contact")
                }
                .keyboardShortcut("d")
                .disabled(environment.accountService.accounts.isEmpty)

                Divider()

                Button("Get Info") {
                    if let contactInfoRef = contactCommandTarget?.contactInfoRef {
                        openWindow(id: "contact-info", value: contactInfoRef)
                    }
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .accessibilityIdentifier("contact-menu-get-info")
                .disabled(contactCommandTarget?.contactInfoRef == nil)

                Button("History") {
                    if let target = contactCommandTarget {
                        transcriptScope.request(target.transcriptRef)
                        openWindow(id: "transcripts")
                    }
                }
                .keyboardShortcut("l")
                .accessibilityIdentifier("contact-menu-history")
                .disabled(contactCommandTarget == nil)

                Button("Send File…") {
                    if let chat = focusedChatWindowState {
                        chat.showFileImporter()
                    } else if let target = contactCommandTarget {
                        openChatAction(target.chatKey.jid, accountID: target.chatKey.accountID)
                        chatContainer.state(for: target.chatKey)?.showFileImporter()
                    }
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .accessibilityIdentifier("contact-menu-send-file")
                .disabled(contactCommandTarget == nil)

                CallCommand(environment: environment, target: contactCommandTarget, openChat: openChatAction)

                Button("Remove Contact…") {
                    focusedContactListWindowState?.removeSelectedContact(in: environment)
                }
                .keyboardShortcut(.delete, modifiers: .command)
                .accessibilityIdentifier("contact-menu-remove")
                .disabled(!(focusedContactListWindowState?.canRemoveSelectedContact ?? false))

                Divider()

                let profileAccounts = environment.accountService.enabledAccounts
                if profileAccounts.count > 1 {
                    Menu("My Profile") {
                        ForEach(profileAccounts) { account in
                            Button(account.displayTitle) {
                                editProfile(of: account)
                            }
                        }
                    }
                } else {
                    Button("My Profile…") {
                        if let account = profileAccounts.first {
                            editProfile(of: account)
                        }
                    }
                    .disabled(profileAccounts.isEmpty)
                }
            }

            CommandMenu("Status") {
                StatusCommandsMenu(environment: environment, preferences: statusBarPreferences) {
                    openWindow(id: "custom-status")
                }
            }

            CommandGroup(after: .sidebar) {
                ContactListViewOptionsMenu(state: contactList)
                Divider()
            }

            CommandGroup(replacing: .textEditing) {
                Button("Find…") {
                    if let chat = focusedChatWindowState {
                        chat.toggleSearch()
                    } else if let history = focusedTranscriptViewerState {
                        history.toggleFind()
                    } else {
                        focusedContactListWindowState?.toggleSearch()
                    }
                }
                .keyboardShortcut("f")
                .disabled(focusedChatWindowState == nil && focusedTranscriptViewerState == nil && focusedContactListWindowState == nil)

                FindStepCommands()

                Button("Search All Conversations") {
                    focusedTranscriptViewerState?.focusSearchField()
                }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .accessibilityIdentifier("edit-menu-search-all-conversations")
                .disabled(focusedTranscriptViewerState == nil)
            }

            CommandGroup(before: .windowList) {
                // Titled "Contact List" so it doesn't read as a duplicate of the window list's own "Contacts" entry.
                Button(focusedContactListWindowState != nil ? "Hide Contact List" : "Show Contact List") {
                    if focusedContactListWindowState != nil {
                        dismissWindow(id: "contacts")
                    } else {
                        openWindow(id: "contacts")
                    }
                }
                .keyboardShortcut("/")
                .accessibilityIdentifier("contacts-window-menu")

                Divider()

                Button("Select Next Tab") {
                    chatContainer.selectNextTab()
                }
                .keyboardShortcut(.tab, modifiers: .control)
                .accessibilityIdentifier("next-tab-menu")
                .disabled(!canCycleChatTabs)

                Button("Select Previous Tab") {
                    chatContainer.selectPreviousTab()
                }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
                .accessibilityIdentifier("previous-tab-menu")
                .disabled(!canCycleChatTabs)

                Button("Move Tab Left") {
                    chatContainer.moveSelectedTab(by: -1)
                }
                .accessibilityIdentifier("move-tab-left-menu")
                .disabled(!canMoveChatTab(by: -1))

                Button("Move Tab Right") {
                    chatContainer.moveSelectedTab(by: 1)
                }
                .accessibilityIdentifier("move-tab-right-menu")
                .disabled(!canMoveChatTab(by: 1))

                Divider()
            }

            CommandGroup(after: .help) {
                Button("Export Logs…") {
                    exportLogs()
                }
            }
        }

        MenuBarExtra(isInserted: $generalPreferences.showInMenuBar) {
            MenuBarStatusView()
                .environment(environment)
                .environment(statusBarPreferences)
        } label: {
            MenuBarStatusLabel()
                .environment(environment)
                .environment(statusBarPreferences)
        }

        // Inserted during a call only, and then whether or not the user wants Ducko's own item.
        MenuBarExtra(isInserted: $callMenuBar.isInserted) {
            CallMenuBarPopover(model: callMenuBar)
                .environment(environment)
                .environment(callVideo)
        } label: {
            CallMenuBarLabel(model: callMenuBar)
        }
        .menuBarExtraStyle(.window)

        Settings {
            PreferencesView()
                .environment(environment)
                .environment(generalPreferences)
                .environment(statusBarPreferences)
                .environment(\.updateSettings, updateManager.settings)
                .environment(\.openXMPPLink, openXMPPLinkAction)
        }
    }

    /// The active conversation when the Chat window is focused, else the selected Contacts row.
    private var contactCommandTarget: ContactCommandTarget? {
        focusedChatWindowState?.commandTarget ?? focusedContactListWindowState?.commandTarget(in: environment)
    }

    private var canCycleChatTabs: Bool {
        focusedChatWindowState != nil && chatContainer.canCycleTabs
    }

    private func canMoveChatTab(by offset: Int) -> Bool {
        focusedChatWindowState != nil && chatContainer.canMoveSelectedTab(by: offset)
    }

    private func wireNotifications() {
        wireMessageAttention()
        wireFileOfferAttention()
        wireRoomCreation()
        wireRoomInviteBounces()
        notificationManager.onNotificationTapped = { [chatContainer, environment] jidString, accountID in
            // A notification can outlast its account, or the account's being enabled, and then opens nothing.
            guard accountID.map(environment.accountService.showsChats) ?? true else { return }
            chatContainer.open(jidString, accountID: accountID)
            openChatWindow()
        }
    }

    private func wireCallVideo() {
        callVideo.openWindow = { isAskedFor in
            if isAskedFor {
                QuietWindow.stopWatching()
                openWindow(id: CallVideoWindow.id)
                NSApp.activate()
            } else {
                QuietWindow.show(identifier: CallVideoWindow.id) {
                    openWindow(id: CallVideoWindow.id)
                } settling: { _ in }
            }
        }
        callVideo.closeWindow = { dismissWindow(id: CallVideoWindow.id) }
    }

    private func wireMessageAttention() {
        environment.chatService.onIncomingMessage = { message, conversation in
            let jidString = conversation.jid.description
            let rosterContact = conversation.accountID.flatMap { environment.rosterService.contact(jidString: jidString, accountID: $0) }
            let knownContact = conversation.accountID.flatMap { environment.rosterService.knownContact(jidString: jidString, accountID: $0) }
            let attention = IncomingAttention.forMessage(
                message, in: conversation,
                isFromRosterContact: rosterContact != nil,
                isInView: conversation.id == environment.chatService.activeConversationID
            )
            act(on: attention, with: .forMessage(message, in: conversation, contact: knownContact))
        }
    }

    /// A file offer waits in a banner inside the chat window, so without this it would go unseen whenever that window
    /// is closed.
    private func wireFileOfferAttention() {
        environment.fileTransferService.onIncomingOffer = { offer in
            let conversation = IncomingAttention.chat(
                withSender: offer.fromJIDString, accountID: offer.accountID, among: environment.chatService.openConversations
            )
            let rosterContact = environment.rosterService.contact(jidString: offer.fromJIDString, accountID: offer.accountID)
            let knownContact = environment.rosterService.knownContact(jidString: offer.fromJIDString, accountID: offer.accountID)
            let attention = IncomingAttention.forFileOffer(
                in: conversation,
                isFromRosterContact: rosterContact != nil,
                isInView: conversation.map { $0.id == environment.chatService.activeConversationID } ?? false
            )
            act(on: attention, with: .forFileOffer(offer, in: conversation, contact: knownContact))
        }
    }

    /// Whether the rooms created before Contacts first appeared, as by bookmark auto-joins on launch, got their windows.
    private static var hasOpenedEarlyCreatedRooms = false

    /// Opens the settings of each room a join creates, so a new room never stays locked unseen. A later reopening of
    /// Contacts installs the callback again without reopening the rooms already shown.
    private func wireRoomCreation() {
        let openRoomSettings = { (roomJID: String, accountID: UUID) in
            openWindow(id: "room-settings", value: RoomSettingsRef(accountID: accountID, roomJID: roomJID))
        }
        environment.chatService.onRoomCreated = openRoomSettings
        guard !Self.hasOpenedEarlyCreatedRooms else { return }
        Self.hasOpenedEarlyCreatedRooms = true
        for room in environment.chatService.newlyCreatedRooms {
            openRoomSettings(room.roomJID, room.accountID)
        }
    }

    /// Says in Contacts that an invitation came back, since the window that sent it has closed by then.
    private func wireRoomInviteBounces() {
        environment.chatService.onRoomInviteBounced = { [contactList, environment] bounce, accountID in
            contactList.presentRosterNoticeInContacts(bounce.displayText, accountID: accountID, environment: environment, openWindow: openWindow)
        }
    }

    private func act(on attention: IncomingAttention, with notice: IncomingNotice) {
        if attention.opensChatQuietly, let accountID = notice.accountID {
            openChatQuietly(withJIDString: notice.chatAddress, accountID: accountID)
        }
        guard attention.notifies else { return }
        notificationManager.post(notice)
        notificationManager.bounceDockIcon()
    }

    /// Gives the chat a tab, and a chat window to show it in, without interrupting: the tab is not switched to and the
    /// window does not take the keyboard.
    private func openChatQuietly(withJIDString jidString: String, accountID: UUID) {
        chatContainer.openInBackground(jidString, accountID: accountID)
        showChatWindowQuietly()
    }

    private func exportLogs() {
        let panel = NSSavePanel()
        let dateString = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        panel.nameFieldStringValue = "ducko-logs-\(dateString)"
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            _ = try LogExporter.export(to: url)
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }
}

// MARK: - App Lifecycle Observer

/// Tells the server whether anyone can see the app (XEP-0352 CSI). A server holds typing and presence updates back
/// from a client that says it is inactive. So the app says so only while none of its windows is on screen, since one
/// that is merely behind another app's still shows who is typing and who is online.
enum AppStateObserver {
    @MainActor
    static func observe(accountService: AccountService) {
        let changes = [
            NSApplication.didBecomeActiveNotification,
            NSApplication.didResignActiveNotification,
            NSWindow.didChangeOcclusionStateNotification
        ]
        for name in changes {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in
                    let windows = NSApp.windows.map {
                        (isTitled: $0.styleMask.contains(.titled), isOnScreen: $0.occlusionState.contains(.visible))
                    }
                    await accountService.setAppActive(Self.isAppVisible(isActive: NSApp.isActive, windows: windows))
                }
            }
        }
    }

    /// Checks each titled window rather than the app's own occlusion state, which counts the menu bar item's window,
    /// and that window is on screen whenever the menu bar is.
    static func isAppVisible(isActive: Bool, windows: [(isTitled: Bool, isOnScreen: Bool)]) -> Bool {
        isActive || windows.contains { $0.isTitled && $0.isOnScreen }
    }
}

// MARK: - App Delegate

/// Sends unavailable presence and `</stream:stream>` per RFC 6120 §4.4 before
/// the process exits. Without this, SIGTERM (or `app.terminate()` from the UI
/// integration test harness) leaves the server holding the resource bound for
/// 30-90 s, which collides with the next test's bind.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak static var environment: AppEnvironment?
    weak static var chatContainer: ChatContainerState?
    weak static var linkOpener: XMPPLinkOpener?

    /// Bound on `disconnectAll`. A stuck TCP/TLS write must not be allowed to
    /// hold AppKit's terminate-later reply forever — the user can already see
    /// the app refusing to quit, and AppKit's own (~60 s) failsafe is too long.
    static let disconnectDeadline: Duration = .seconds(3)

    /// Extracted so unit tests can exercise the disconnect path without an `NSApplication` host.
    static func performShutdown(_ environment: AppEnvironment) async {
        log.info("applicationShouldTerminate fired; awaiting disconnectAll")
        await environment.accountService.disconnectAll(within: disconnectDeadline)
        log.info("disconnectAll completed (or timed out); cancelling service tasks")
        await environment.shutdown(within: disconnectDeadline)
        // Last, since what still runs above can write there. A file written after this goes at the next launch.
        environment.sessionFiles.removeAll()
        log.info("service shutdown completed; replying terminate")
    }

    /// With automatic tabbing on, AppKit adds Show Next/Previous Tab (⌃⇥ / ⌃⇧⇥) to the Window menu once a tabbable
    /// window opens, which collides with the chat tab commands and mangles the SwiftUI Window menu group.
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        // Not awaited by the launch: runs that ended without quitting can have left much to delete.
        Task.detached(priority: .background) { SessionFiles.sweepAbandoned() }
    }

    /// Also called for the link that launched the app, before any window appears.
    func application(_ application: NSApplication, open urls: [URL]) {
        application.activate()
        Self.linkOpener?.receive(urls)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Self.chatContainer?.stopSavingTabs()
        guard let environment = Self.environment else { return .terminateNow }
        Task { @MainActor in
            await Self.performShutdown(environment)
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
