import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoUI

@MainActor
struct ChatContainerStateTests {
    struct Fixture {
        let container: ChatContainerState
        let environment: AppEnvironment
        let store: MockPersistenceStore
        let preferences: PreferencesFixture
        let accountID: UUID
        let accountID2: UUID

        /// A container as the next launch builds it: the same accounts and preferences, and no tabs yet.
        @MainActor
        func relaunched() -> ChatContainerState {
            ChatContainerState(environment: environment, defaults: preferences.defaults)
        }
    }

    static func makeFixture() async throws -> Fixture {
        let store = MockPersistenceStore()
        let transcripts = MockTranscriptStore()
        let account = try Account(
            id: UUID(),
            jid: #require(BareJID.parse("alice@example.com")),
            isEnabled: true,
            connectOnLaunch: false,
            createdAt: Date()
        )
        let account2 = try Account(
            id: UUID(),
            jid: #require(BareJID.parse("alice@other.example")),
            isEnabled: true,
            connectOnLaunch: false,
            createdAt: Date()
        )
        await store.addAccount(account)
        await store.addAccount(account2)
        let environment = AppEnvironment(
            store: store,
            transcripts: transcripts,
            credentialStore: NullCredentialStore()
        )
        try await environment.accountService.loadAccounts()
        let preferences = PreferencesFixture()
        let container = ChatContainerState(environment: environment, defaults: preferences.defaults)
        // Nothing is saved until the last session's tabs have been restored, as the app does at launch.
        _ = container.restoreTabs()
        // Focused, as a chat window the user is working in is. The tests about an unfocused window clear it.
        container.isWindowFocused = true
        return Fixture(
            container: container,
            environment: environment,
            store: store,
            preferences: preferences,
            accountID: account.id,
            accountID2: account2.id
        )
    }

    func key(_ jid: String, _ accountID: UUID) -> ConversationKey {
        ConversationKey(accountID: accountID, jid: jid)
    }

    private struct RoomFixture {
        let container: ChatContainerState
        let environment: AppEnvironment
        let account: Account
        let roomJID: BareJID
        let roomJIDString = "room@conference.example.com"
        // periphery:ignore - Held only to keep the container's preferences until the test is over
        let preferences: PreferencesFixture
    }

    /// Builds a container with a single groupchat conversation seeded in the store.
    private static func makeRoomFixture() async throws -> RoomFixture {
        let store = MockPersistenceStore()
        let transcripts = MockTranscriptStore()
        let account = try Account(
            id: UUID(),
            jid: #require(BareJID.parse("alice@example.com")),
            isEnabled: true,
            connectOnLaunch: false,
            createdAt: Date()
        )
        await store.addAccount(account)
        let roomJID = try #require(BareJID.parse("room@conference.example.com"))
        await store.addConversation(Conversation(
            id: UUID(),
            accountID: account.id,
            jid: roomJID,
            type: .groupchat,
            isMuted: false,
            unreadCount: 0,
            createdAt: Date()
        ))
        let environment = AppEnvironment(store: store, transcripts: transcripts, credentialStore: NullCredentialStore())
        try await environment.accountService.loadAccounts()
        let preferences = PreferencesFixture()
        return RoomFixture(
            container: ChatContainerState(environment: environment, defaults: preferences.defaults),
            environment: environment,
            account: account,
            roomJID: roomJID,
            preferences: preferences
        )
    }

    /// Opens a tab and drains `open()`'s background load Task: it polls until the
    /// tab's conversation resolves, so a later deletion can't race the in-flight
    /// `findOrCreateConversation` (which would otherwise recreate the row).
    private func openAndAwaitLoad(_ container: ChatContainerState, _ jid: String, _ accountID: UUID) async {
        container.open(jid, accountID: accountID)
        for _ in 0 ..< 1000 {
            if container.state(for: key(jid, accountID))?.conversation != nil { return }
            await Task.yield()
        }
        Issue.record("tab \(jid) did not finish loading within budget")
    }

    @Test func `a tab's badge counts unread messages, none while its chat is muted or closed`() async throws {
        let fixture = try await Self.makeFixture()
        // The tab in a focused window would mark its chat as read.
        fixture.container.isWindowFocused = false
        for jid in ["bob@example.com", "carol@example.com"] {
            await openAndAwaitLoad(fixture.container, jid, fixture.accountID)
        }
        let carol = try #require(fixture.container.state(for: key("carol@example.com", fixture.accountID))?.conversation)
        for conversation in fixture.environment.chatService.openConversations {
            try await fixture.store.updateConversation(conversation.id) {
                $0.unreadCount = 3
                $0.isMuted = conversation.id == carol.id
            }
        }
        try await fixture.environment.chatService.loadConversations(for: fixture.accountID)

        #expect(fixture.container.badgedUnreadCount(of: key("bob@example.com", fixture.accountID)) == 3)
        #expect(fixture.container.state(for: key("carol@example.com", fixture.accountID))?.unreadCount == 3)
        #expect(fixture.container.badgedUnreadCount(of: key("carol@example.com", fixture.accountID)) == 0)
        #expect(fixture.container.badgedUnreadCount(of: key("dave@example.com", fixture.accountID)) == 0)
    }

    /// Each instance writes all its counts, so two would overwrite each other's.
    @Test
    func `All tabs share one set of emoji suggestions`() async throws {
        let fixture = try await Self.makeFixture()
        fixture.container.open("bob@example.com", accountID: fixture.accountID)
        let first = try #require(fixture.container.selectedState)
        fixture.container.open("carol@example.com", accountID: fixture.accountID)
        let second = try #require(fixture.container.selectedState)

        #expect(first !== second)
        #expect(first.reactions.suggestions === second.reactions.suggestions)
    }

    @Test func `open appends a tab and selects it`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let id = fixture.accountID

        container.open("bob@example.com", accountID: id)

        #expect(container.orderedTabs == [key("bob@example.com", id)])
        #expect(container.selectedKey == key("bob@example.com", id))
        #expect(container.hasTabs)
    }

    @Test func `opening an already-open chat selects its existing tab without duplicating`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let id = fixture.accountID

        container.open("bob@example.com", accountID: id)
        container.open("carol@example.com", accountID: id)
        container.open("bob@example.com", accountID: id)

        #expect(container.orderedTabs == [key("bob@example.com", id), key("carol@example.com", id)])
        #expect(container.selectedKey == key("bob@example.com", id))
    }

    @Test func `close removes a tab and selects a neighbor`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let id = fixture.accountID
        container.open("a@example.com", accountID: id)
        container.open("b@example.com", accountID: id)
        container.open("c@example.com", accountID: id)

        // Closing the middle tab while it is selected picks the tab that shifts into its slot.
        container.select(key("b@example.com", id))
        container.close(key("b@example.com", id))
        #expect(container.orderedTabs == [key("a@example.com", id), key("c@example.com", id)])
        #expect(container.selectedKey == key("c@example.com", id))

        // Closing the last tab picks the new last.
        container.select(key("c@example.com", id))
        container.close(key("c@example.com", id))
        #expect(container.orderedTabs == [key("a@example.com", id)])
        #expect(container.selectedKey == key("a@example.com", id))
    }

    @Test func `closing the final tab yields an empty container`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let id = fixture.accountID
        container.open("solo@example.com", accountID: id)

        container.close(key("solo@example.com", id))

        #expect(container.orderedTabs.isEmpty)
        #expect(container.selectedKey == nil)
        #expect(!container.hasTabs)
        #expect(container.selectedState == nil)
    }

    @Test func `next and previous tab wrap at both ends`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let id = fixture.accountID
        container.open("a@example.com", accountID: id)
        container.open("b@example.com", accountID: id)
        container.open("c@example.com", accountID: id)

        container.selectNextTab()
        #expect(container.selectedKey == key("a@example.com", id))
        container.selectNextTab()
        #expect(container.selectedKey == key("b@example.com", id))

        container.selectPreviousTab()
        #expect(container.selectedKey == key("a@example.com", id))
        container.selectPreviousTab()
        #expect(container.selectedKey == key("c@example.com", id))
    }

    @Test func `tab cycling is a no-op with one tab`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let id = fixture.accountID
        container.open("solo@example.com", accountID: id)

        container.selectNextTab()
        container.selectPreviousTab()

        #expect(container.selectedKey == key("solo@example.com", id))
    }

    @Test func `closeAll empties the tabs and clears the selection`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let id = fixture.accountID
        container.open("a@example.com", accountID: id)
        container.open("b@example.com", accountID: id)

        container.closeAll()

        #expect(container.orderedTabs.isEmpty)
        #expect(container.selectedKey == nil)
        #expect(container.state(for: key("a@example.com", id)) == nil)
    }

    @Test func `tab cycling pauses while the New Chat sheet or the file importer is up`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let id = fixture.accountID
        container.open("a@example.com", accountID: id)
        #expect(!container.canCycleTabs)
        container.open("b@example.com", accountID: id)
        #expect(container.canCycleTabs)

        container.newChat()
        #expect(!container.canCycleTabs)
        container.newChatRequest = nil

        container.selectedState?.showFileImporter()
        #expect(!container.canCycleTabs)
    }

    @Test func `switching tabs drops the outgoing tab's file importer request`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let id = fixture.accountID
        container.open("a@example.com", accountID: id)
        let stateA = try #require(container.state(for: key("a@example.com", id)))
        stateA.showFileImporter()

        // Opening another chat from outside the chat window moves the selection past the open picker.
        container.open("b@example.com", accountID: id)

        #expect(!stateA.isShowingFileImporter)
    }

    /// What takes a tab out of view while its fingerprint sheet is up, as a link or a notification can.
    enum SheetEnd: CaseIterable {
        case otherTabSelected, windowClosed, tabClosed
    }

    @Test(arguments: SheetEnd.allCases)
    func `a tab that goes out of view closes its fingerprint sheet`(_ end: SheetEnd) async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let id = fixture.accountID
        container.isWindowOpen = true
        container.open("a@example.com", accountID: id)
        let state = try #require(container.selectedState)
        state.isShowingDeviceFingerprints = true

        switch end {
        case .otherTabSelected: container.open("b@example.com", accountID: id)
        case .windowClosed: container.isWindowOpen = false
        case .tabClosed: container.close(key("a@example.com", id))
        }

        #expect(!state.isShowingDeviceFingerprints)
    }

    @Test func `a background tab finishing its load leaves the selected tab active`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let chatService = fixture.environment.chatService
        let id = fixture.accountID

        // Hold A's load in its conversation upsert while B opens, loads, and activates.
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await fixture.store.installConversationWriteGate(entered: entered, release: release)
        container.open("a@example.com", accountID: id)
        let stateA = try #require(container.state(for: key("a@example.com", id)))
        await entered.wait()
        await openAndAwaitLoad(container, "b@example.com", id)
        let conversationB = try #require(container.state(for: key("b@example.com", id))?.conversation)
        try await eventually { chatService.activeConversationID == conversationB.id }

        await release.signal()
        try await eventually { stateA.conversation != nil && !stateA.isLoading }

        #expect(chatService.activeConversationID == conversationB.id)
    }

    @Test func `a tab re-selected while loading becomes active once its load finishes`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let chatService = fixture.environment.chatService
        let id = fixture.accountID

        // Hold A's load in its conversation upsert, then move on to B, which loads and activates.
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await fixture.store.installConversationWriteGate(entered: entered, release: release)
        container.open("a@example.com", accountID: id)
        let stateA = try #require(container.state(for: key("a@example.com", id)))
        await entered.wait()
        await openAndAwaitLoad(container, "b@example.com", id)
        let conversationB = try #require(container.state(for: key("b@example.com", id))?.conversation)
        try await eventually { chatService.activeConversationID == conversationB.id }

        // Back on A before its conversation exists: `select` can't activate it, so A's own load must.
        container.select(key("a@example.com", id))
        await release.signal()
        try await eventually { stateA.conversation != nil && chatService.activeConversationID == stateA.conversation?.id }
    }

    @Test func `a tab closed while loading never becomes the active conversation`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let chatService = fixture.environment.chatService
        let id = fixture.accountID
        await openAndAwaitLoad(container, "a@example.com", id)
        let conversationA = try #require(container.state(for: key("a@example.com", id))?.conversation)
        try await eventually { chatService.activeConversationID == conversationA.id }

        // Hold B's load in its conversation upsert.
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await fixture.store.installConversationWriteGate(entered: entered, release: release)
        container.open("b@example.com", accountID: id)
        let stateB = try #require(container.state(for: key("b@example.com", id)))
        await entered.wait()

        container.closeAll()
        try await eventually { chatService.activeConversationID == nil }

        await release.signal()
        try await eventually { stateB.conversation != nil && !stateB.isLoading }

        #expect(chatService.activeConversationID == nil)
    }

    @Test(arguments: [false, true])
    func `the chat shown before stops being active while the selected tab loads`(openedInBackground: Bool) async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let chatService = fixture.environment.chatService
        let id = fixture.accountID
        await openAndAwaitLoad(container, "a@example.com", id)
        let conversationA = try #require(container.state(for: key("a@example.com", id))?.conversation)
        try await eventually { chatService.activeConversationID == conversationA.id }

        // Hold B's load in its conversation upsert.
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await fixture.store.installConversationWriteGate(entered: entered, release: release)
        if openedInBackground {
            container.openInBackground("b@example.com", accountID: id)
            container.select(key("b@example.com", id))
        } else {
            container.open("b@example.com", accountID: id)
        }
        let stateB = try #require(container.state(for: key("b@example.com", id)))
        await entered.wait()

        try await eventually { chatService.activeConversationID == nil }

        await release.signal()
        try await eventually { stateB.conversation != nil && chatService.activeConversationID == stateB.conversation?.id }
    }

    @Test func `the selected tab is the active conversation only while the chat window is focused`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let chatService = fixture.environment.chatService
        let id = fixture.accountID
        await openAndAwaitLoad(container, "a@example.com", id)
        let conversationA = try #require(container.state(for: key("a@example.com", id))?.conversation)
        try await eventually { chatService.activeConversationID == conversationA.id }

        container.isWindowFocused = false
        try await eventually { chatService.activeConversationID == nil }

        container.isWindowFocused = true
        try await eventually { chatService.activeConversationID == conversationA.id }
    }

    @Test func `closing the selected tab of an unfocused chat window activates no other`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let chatService = fixture.environment.chatService
        let id = fixture.accountID
        await openAndAwaitLoad(container, "a@example.com", id)
        await openAndAwaitLoad(container, "b@example.com", id)
        let conversationB = try #require(container.state(for: key("b@example.com", id))?.conversation)
        try await eventually { chatService.activeConversationID == conversationB.id }
        container.isWindowFocused = false
        try await eventually { chatService.activeConversationID == nil }

        container.close(key("b@example.com", id))
        // Armed: the neighbor took the selection, so only the window's focus stands between it and activation.
        #expect(container.selectedKey == key("a@example.com", id))
        await leaveTimeForUnwantedWork()

        #expect(chatService.activeConversationID == nil)
    }

    @Test func `a tab opened in an unfocused chat window becomes active once the window is focused`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let chatService = fixture.environment.chatService
        let id = fixture.accountID
        container.isWindowFocused = false

        await openAndAwaitLoad(container, "a@example.com", id)
        let stateA = try #require(container.state(for: key("a@example.com", id)))
        try await eventually { !stateA.isLoading }
        #expect(chatService.activeConversationID == nil)

        container.isWindowFocused = true
        try await eventually { chatService.activeConversationID == stateA.conversation?.id }
    }

    @Test func `a tab opened in the background leaves the selected tab and the active conversation alone`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let chatService = fixture.environment.chatService
        let id = fixture.accountID
        await openAndAwaitLoad(container, "a@example.com", id)
        let conversationA = try #require(container.state(for: key("a@example.com", id))?.conversation)
        try await eventually { chatService.activeConversationID == conversationA.id }

        container.openInBackground("b@example.com", accountID: id)
        let stateB = try #require(container.state(for: key("b@example.com", id)))
        try await eventually { stateB.conversation != nil && !stateB.isLoading }

        #expect(container.orderedTabs == [key("a@example.com", id), key("b@example.com", id)])
        #expect(container.selectedKey == key("a@example.com", id))
        #expect(chatService.activeConversationID == conversationA.id)
    }

    @Test func `a tab opened in the background is selected when it is the only one`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let id = fixture.accountID

        container.openInBackground("a@example.com", accountID: id)
        container.openInBackground("a@example.com", accountID: id)

        #expect(container.orderedTabs == [key("a@example.com", id)])
        #expect(container.selectedKey == key("a@example.com", id))
    }

    @Test func `a further message for a tab open in the background leaves the selection alone`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let id = fixture.accountID
        await openAndAwaitLoad(container, "a@example.com", id)
        container.openInBackground("b@example.com", accountID: id)

        container.openInBackground("b@example.com", accountID: id)

        #expect(container.orderedTabs == [key("a@example.com", id), key("b@example.com", id)])
        #expect(container.selectedKey == key("a@example.com", id))
    }

    @Test func `a chat window opening on its own is not in view, even while it has the keyboard`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let chatService = fixture.environment.chatService
        let id = fixture.accountID
        container.isWindowFocused = false
        container.isOpeningQuietly = true

        // The window has the keyboard for a moment, both while its tab loads and after.
        container.isWindowFocused = true
        container.openInBackground("a@example.com", accountID: id)
        let stateA = try #require(container.state(for: key("a@example.com", id)))
        try await eventually { stateA.conversation != nil && !stateA.isLoading }
        container.isWindowFocused = false
        container.isWindowFocused = true
        // Armed: the tab is selected and loaded in a focused window, so only the quiet opening keeps it inactive.
        #expect(container.selectedKey == key("a@example.com", id))
        await leaveTimeForUnwantedWork()
        #expect(chatService.activeConversationID == nil)

        // The user goes to the window, which ends the quiet opening.
        container.isOpeningQuietly = false
        try await eventually { chatService.activeConversationID == stateA.conversation?.id }
    }

    @Test func `a quiet opening that ends behind another window leaves the chat inactive`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let chatService = fixture.environment.chatService
        let id = fixture.accountID
        container.isWindowFocused = false
        container.isOpeningQuietly = true
        container.openInBackground("a@example.com", accountID: id)
        let stateA = try #require(container.state(for: key("a@example.com", id)))
        try await eventually { stateA.conversation != nil && !stateA.isLoading }

        container.isOpeningQuietly = false
        await leaveTimeForUnwantedWork()

        #expect(chatService.activeConversationID == nil)
    }

    @Test func `draft text is retained per tab across switches`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let id = fixture.accountID
        container.open("bob@example.com", accountID: id)
        container.state(for: key("bob@example.com", id))?.draftText = "half-typed"

        container.open("carol@example.com", accountID: id)
        #expect(container.state(for: key("carol@example.com", id))?.draftText == "")

        container.select(key("bob@example.com", id))
        #expect(container.state(for: key("bob@example.com", id))?.draftText == "half-typed")
    }

    @Test func `a relaunch brings back the tabs in their order with the same one selected`() async throws {
        let fixture = try await Self.makeFixture()
        let id = fixture.accountID
        let container = fixture.container
        container.open("a@example.com", accountID: id)
        container.open("b@example.com", accountID: id)
        container.open("room@conference.example.com/nick", accountID: id)
        container.select(key("b@example.com", id))
        container.isWindowOpen = true

        let relaunched = fixture.relaunched()
        let reopensWindow = relaunched.restoreTabs()

        #expect(reopensWindow)
        #expect(relaunched.orderedTabs == [key("a@example.com", id), key("b@example.com", id), key("room@conference.example.com/nick", id)])
        #expect(relaunched.selectedKey == key("b@example.com", id))
    }

    @Test func `a chat window closed before quitting stays closed and keeps its tabs`() async throws {
        let fixture = try await Self.makeFixture()
        let id = fixture.accountID
        let container = fixture.container
        container.open("a@example.com", accountID: id)
        container.isWindowOpen = true
        container.isWindowOpen = false

        let relaunched = fixture.relaunched()
        let reopensWindow = relaunched.restoreTabs()

        #expect(!reopensWindow)
        #expect(relaunched.orderedTabs == [key("a@example.com", id)])
    }

    @Test func `the chat window closing as the app quits does not count as closed`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        container.open("a@example.com", accountID: fixture.accountID)
        container.isWindowOpen = true

        container.stopSavingTabs()
        container.isWindowOpen = false

        #expect(fixture.relaunched().restoreTabs())
    }

    @Test func `a relaunch leaves out the tabs of an account that is disabled or gone`() async throws {
        let fixture = try await Self.makeFixture()
        let id = fixture.accountID
        let container = fixture.container
        container.open("a@example.com", accountID: id)
        container.open("b@example.com", accountID: UUID())
        container.open("c@example.com", accountID: fixture.accountID2)
        container.isWindowOpen = true
        try await fixture.environment.accountService.applySetting(.isEnabled(false), to: fixture.accountID2)
        try await fixture.environment.accountService.loadAccounts()

        let relaunched = fixture.relaunched()
        let reopensWindow = relaunched.restoreTabs()

        #expect(reopensWindow)
        #expect(relaunched.orderedTabs == [key("a@example.com", id)])
        #expect(relaunched.selectedKey == key("a@example.com", id))
    }

    @Test func `a chat opened before the tabs are back stays selected and is kept`() async throws {
        let fixture = try await Self.makeFixture()
        let id = fixture.accountID
        let container = fixture.container
        container.open("a@example.com", accountID: id)

        let relaunched = fixture.relaunched()
        relaunched.open("b@example.com", accountID: id)
        _ = relaunched.restoreTabs()

        #expect(relaunched.orderedTabs == [key("b@example.com", id), key("a@example.com", id)])
        #expect(relaunched.selectedKey == key("b@example.com", id))
        let relaunchedAgain = fixture.relaunched()
        _ = relaunchedAgain.restoreTabs()
        #expect(relaunchedAgain.orderedTabs == [key("b@example.com", id), key("a@example.com", id)])
    }

    @Test func `restored tabs are not looked at until the chat window is in view`() async throws {
        let fixture = try await Self.makeFixture()
        let chatService = fixture.environment.chatService
        let id = fixture.accountID
        let container = fixture.container
        await openAndAwaitLoad(container, "a@example.com", id)
        container.isWindowFocused = false
        try await eventually { chatService.activeConversationID == nil }

        let relaunched = fixture.relaunched()
        _ = relaunched.restoreTabs()
        let state = try #require(relaunched.state(for: key("a@example.com", id)))
        try await eventually { state.conversation != nil && !state.isLoading }
        await leaveTimeForUnwantedWork()
        #expect(chatService.activeConversationID == nil)

        relaunched.isWindowFocused = true
        try await eventually { chatService.activeConversationID == state.conversation?.id }
    }

    @Test func `a MUC PM is a distinct tab from its room`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let id = fixture.accountID

        container.open("room@conference.example.com", accountID: id)
        container.open("room@conference.example.com/nick", accountID: id)

        #expect(container.orderedTabs.count == 2)
        #expect(container.orderedTabs.contains(key("room@conference.example.com", id)))
        #expect(container.orderedTabs.contains(key("room@conference.example.com/nick", id)))
        #expect(container.state(for: key("room@conference.example.com", id))
            !== container.state(for: key("room@conference.example.com/nick", id)))
    }

    @Test func `same JID under two accounts opens two distinct tabs`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let id1 = fixture.accountID
        let id2 = fixture.accountID2

        container.open("bob@example.com", accountID: id1)
        container.open("bob@example.com", accountID: id2)

        #expect(container.orderedTabs.count == 2)
        #expect(container.orderedTabs.contains(key("bob@example.com", id1)))
        #expect(container.orderedTabs.contains(key("bob@example.com", id2)))
        #expect(container.state(for: key("bob@example.com", id1))
            !== container.state(for: key("bob@example.com", id2)))
    }

    @Test func `same JID opened twice under the same account is one tab`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let id = fixture.accountID

        container.open("bob@example.com", accountID: id)
        container.open("bob@example.com", accountID: id)

        #expect(container.orderedTabs == [key("bob@example.com", id)])
    }

    @Test func `a tab closes once its conversation is deleted`() async throws {
        let fixture = try await Self.makeRoomFixture()
        let container = fixture.container
        let id = fixture.account.id
        let peerJIDString = "bob@example.com"
        await openAndAwaitLoad(container, fixture.roomJIDString, id)
        await openAndAwaitLoad(container, peerJIDString, id)
        #expect(container.orderedTabs.count == 2)

        try await fixture.environment.chatService.deleteRoomConversation(jid: fixture.roomJID, accountID: id)

        try await eventually { container.orderedTabs == [key(peerJIDString, id)] }
        #expect(container.state(for: key(fixture.roomJIDString, id)) == nil)
    }

    @Test func `the selected tab closing with its conversation selects a neighbor`() async throws {
        let fixture = try await Self.makeRoomFixture()
        let container = fixture.container
        let id = fixture.account.id
        let peerJIDString = "bob@example.com"
        await openAndAwaitLoad(container, fixture.roomJIDString, id)
        await openAndAwaitLoad(container, peerJIDString, id)
        container.select(key(fixture.roomJIDString, id))
        #expect(container.selectedKey == key(fixture.roomJIDString, id))

        try await fixture.environment.chatService.deleteRoomConversation(jid: fixture.roomJID, accountID: id)

        try await eventually { container.orderedTabs == [key(peerJIDString, id)] }
        #expect(container.selectedKey == key(peerJIDString, id))
    }

    /// Adding the account again finds its kept conversations, under the same IDs and the new account.
    @Test func `the tab of a removed account stays closed when the account is added again`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let peerJIDString = "bob@example.com"
        await openAndAwaitLoad(container, peerJIDString, fixture.accountID)
        await openAndAwaitLoad(container, peerJIDString, fixture.accountID2)
        let environment = fixture.environment
        let conversationID = try #require(container.state(for: key(peerJIDString, fixture.accountID))?.conversation?.id)

        await environment.removeAccount(fixture.accountID, includeHistory: false)
        let newID = try await environment.accountService.createAccount(jidString: "alice@example.com")
        try await environment.chatService.loadConversations(for: newID)
        #expect(environment.chatService.shownConversations.first { $0.id == conversationID }?.accountID == newID)

        try await eventually { container.orderedTabs == [key(peerJIDString, fixture.accountID2)] }
    }

    /// The chat window is closed in these tests, so nothing but the container itself closes the tabs.
    @Test(arguments: [true, false])
    func `the tabs of an account that is disabled or removed close without a chat window`(isRemoved: Bool) async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let peerJIDString = "bob@example.com"
        await openAndAwaitLoad(container, peerJIDString, fixture.accountID)
        await openAndAwaitLoad(container, peerJIDString, fixture.accountID2)

        if isRemoved {
            await fixture.environment.removeAccount(fixture.accountID, includeHistory: false)
        } else {
            try await fixture.environment.accountService.applySetting(.isEnabled(false), to: fixture.accountID)
        }

        try await eventually { container.orderedTabs == [key(peerJIDString, fixture.accountID2)] }
    }

    /// A loading tab has no conversation yet, which is no reason to close it.
    @Test(.timeLimit(.minutes(1)))
    func `a tab still loading stays open`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await fixture.store.installFetchConversationsGate(entered: entered, release: release)
        container.open("bob@example.com", accountID: fixture.accountID)
        let reached = try await boundedOutcome { await entered.wait() }
        try #require(reached != nil, "The tab's load never reached the store")

        try await fixture.environment.chatService.loadConversations(for: fixture.accountID2)
        await leaveTimeForUnwantedWork()

        #expect(container.orderedTabs == [key("bob@example.com", fixture.accountID)])
        await release.signal()
    }

    @Test(.timeLimit(.minutes(1)))
    func `a tab still loading when its account is disabled closes at once`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await fixture.store.installFetchConversationsGate(entered: entered, release: release)
        container.open("bob@example.com", accountID: fixture.accountID)
        let reached = try await boundedOutcome { await entered.wait() }
        try #require(reached != nil, "The tab's load never reached the store")

        try await fixture.environment.accountService.applySetting(.isEnabled(false), to: fixture.accountID)

        try await eventually { !container.hasTabs }
        await release.signal()
    }

    /// Preferences can connect a disabled account by hand, and a failed reconnect must not cost the tab its draft.
    @Test func `a disabled account connected by hand keeps its tabs until it is disconnected`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let accountService = fixture.environment.accountService
        try await accountService.applySetting(.isEnabled(false), to: fixture.accountID)
        accountService.connectionResources[fixture.accountID] = AccountService.AccountConnectionResources()
        await openAndAwaitLoad(container, "bob@example.com", fixture.accountID)

        accountService.connectionStates[fixture.accountID] = .error("Temporary sign-in failure")
        await leaveTimeForUnwantedWork()
        #expect(container.orderedTabs == [key("bob@example.com", fixture.accountID)])

        await accountService.disconnect(accountID: fixture.accountID)
        try await eventually { !container.hasTabs }
    }

    // MARK: - Reading position

    /// Attaches a list to the tab's scroller and has it report a position among earlier messages, as the list does
    /// when the reader scrolls up.
    private func scrollUp(_ state: ChatWindowState) -> StandInTranscriptList {
        let list = StandInTranscriptList(attachedTo: state.scroller)
        list.arrive(at: .reading(id: UUID(), offset: 40))
        return list
    }

    @Test func `a chat scrolled up into earlier messages is not looked at until the view is back at the newest message`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let chatService = fixture.environment.chatService
        let id = fixture.accountID
        await openAndAwaitLoad(container, "a@example.com", id)
        let stateA = try #require(container.state(for: key("a@example.com", id)))
        let conversationA = try #require(stateA.conversation)
        try await eventually { chatService.activeConversationID == conversationA.id }

        let list = scrollUp(stateA)
        try await eventually { chatService.activeConversationID == nil }

        // What arrives meanwhile is below what is being read, so it counts as unread.
        var message = try XMPPMessage(type: .chat, to: .bare(#require(BareJID.parse("alice@example.com"))), id: "in-1")
        message.from = try .bare(#require(BareJID.parse("a@example.com")))
        message.body = "while scrolled up"
        await chatService.handleEvent(.messageReceived(message), accountID: id)
        #expect(chatService.openConversations.first { $0.id == conversationA.id }?.unreadCount == 1)

        // Asking for the newest message is not being there yet.
        stateA.scroller.scrollToNewest()
        await leaveTimeForUnwantedWork()
        #expect(chatService.activeConversationID == nil)

        list.arrive(at: .newest)
        try await eventually { chatService.activeConversationID == conversationA.id }
        try await eventually { chatService.openConversations.first { $0.id == conversationA.id }?.unreadCount == 0 }
    }

    @Test func `a chat sent back to its newest message while no list shows it is looked at again`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let chatService = fixture.environment.chatService
        let id = fixture.accountID
        await openAndAwaitLoad(container, "a@example.com", id)
        let stateA = try #require(container.state(for: key("a@example.com", id)))
        let conversationA = try #require(stateA.conversation)
        let list = scrollUp(stateA)
        try await eventually { chatService.activeConversationID == nil }

        // With no list attached there is no view to arrive anywhere, so the scroller is at the newest message at once.
        stateA.scroller.detach(list)
        stateA.scroller.scrollToNewest()

        try await eventually { chatService.activeConversationID == conversationA.id }
    }

    @Test func `selecting a scrolled-up tab leaves no conversation active and still shows what arrived`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        container.isWindowOpen = true
        let chatService = fixture.environment.chatService
        let id = fixture.accountID
        await openAndAwaitLoad(container, "a@example.com", id)
        let stateA = try #require(container.state(for: key("a@example.com", id)))
        let conversationA = try #require(stateA.conversation)
        _ = scrollUp(stateA)
        await openAndAwaitLoad(container, "b@example.com", id)
        let conversationB = try #require(container.state(for: key("b@example.com", id))?.conversation)
        try await eventually { chatService.activeConversationID == conversationB.id }
        let arrival = ChatMessage(
            id: UUID(), conversationID: conversationA.id, fromJID: "a@example.com", body: "while on the other tab", timestamp: Date(),
            isOutgoing: false, isDelivered: true, isEdited: false, type: "chat"
        )
        try await fixture.environment.transcripts.appendMessage(arrival)

        container.select(key("a@example.com", id))

        try await eventually { stateA.messages.contains { $0.id == arrival.id } }
        try await eventually { chatService.activeConversationID == nil }
        await leaveTimeForUnwantedWork()
        #expect(chatService.activeConversationID == nil)
    }

    @Test func `closing the selected tab onto a scrolled-up neighbor still shows what arrived there`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        container.isWindowOpen = true
        let chatService = fixture.environment.chatService
        let id = fixture.accountID
        await openAndAwaitLoad(container, "a@example.com", id)
        let stateA = try #require(container.state(for: key("a@example.com", id)))
        let conversationA = try #require(stateA.conversation)
        _ = scrollUp(stateA)
        await openAndAwaitLoad(container, "b@example.com", id)
        let arrival = ChatMessage(
            id: UUID(), conversationID: conversationA.id, fromJID: "a@example.com", body: "while on the other tab", timestamp: Date(),
            isOutgoing: false, isDelivered: true, isEdited: false, type: "chat"
        )
        try await fixture.environment.transcripts.appendMessage(arrival)

        container.close(key("b@example.com", id))

        #expect(container.selectedKey == key("a@example.com", id))
        try await eventually { stateA.messages.contains { $0.id == arrival.id } }
        try await eventually { chatService.activeConversationID == nil }
    }

    @Test func `closing the chat window returns every tab to its newest message`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let id = fixture.accountID
        container.isWindowOpen = true
        await openAndAwaitLoad(container, "a@example.com", id)
        await openAndAwaitLoad(container, "b@example.com", id)
        let stateA = try #require(container.state(for: key("a@example.com", id)))
        let stateB = try #require(container.state(for: key("b@example.com", id)))
        // The unselected tab has no list, and the selected one's list stays attached while the window is closed.
        let listA = scrollUp(stateA)
        stateA.scroller.detach(listA)
        let listB = scrollUp(stateB)

        container.isWindowOpen = false

        #expect(stateA.isAtNewest)
        #expect(listB.settledPositions == [.newest])
    }

    @Test func `closing the last tab of a focused chat window leaves no conversation active`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let chatService = fixture.environment.chatService
        let id = fixture.accountID
        await openAndAwaitLoad(container, "a@example.com", id)
        let conversationA = try #require(container.state(for: key("a@example.com", id))?.conversation)
        try await eventually { chatService.activeConversationID == conversationA.id }

        container.close(key("a@example.com", id))

        try await eventually { chatService.activeConversationID == nil }
    }
}
