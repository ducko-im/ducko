import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoUI

@MainActor
struct ChatTabMoveTests {
    private struct Fixture {
        let container: ChatContainerState
        let chat: ChatWindowFixture
        let preferences: PreferencesFixture

        /// The local parts of the open tabs' addresses, in tab order.
        @MainActor var order: [String] {
            ChatTabMoveTests.order(of: container)
        }

        func key(_ name: String) -> ConversationKey {
            ConversationKey(accountID: chat.accountID, jid: "\(name)@example.com")
        }
    }

    /// Opens a tab per name in a focused chat window, which leaves the last one selected.
    private static func makeFixture(tabs: [String] = []) async throws -> Fixture {
        let chat = try await ChatWindowFixture.make(loads: false)
        let preferences = PreferencesFixture()
        let container = ChatContainerState(environment: chat.environment, defaults: preferences.defaults)
        // Nothing is saved until the last session's tabs have been restored, as the app does at launch.
        _ = container.restoreTabs()
        container.isWindowFocused = true
        let fixture = Fixture(container: container, chat: chat, preferences: preferences)
        for name in tabs {
            container.open(fixture.key(name).jid, accountID: chat.accountID)
        }
        return fixture
    }

    private static func order(of container: ChatContainerState) -> [String] {
        container.orderedTabs.map { String($0.jid.prefix { $0 != "@" }) }
    }

    // MARK: - Moving

    @Test(arguments: [
        ("a", 2, ["b", "c", "a", "d"]),
        ("d", 1, ["a", "d", "b", "c"]),
        ("b", 1, ["a", "b", "c", "d"]),
        ("c", -1, ["c", "a", "b", "d"]),
        ("b", 9, ["a", "c", "d", "b"]),
        ("unknown", 0, ["a", "b", "c", "d"])
    ])
    func `a tab moves to its final index, or to the nearest end`(name: String, index: Int, expected: [String]) async throws {
        let fixture = try await Self.makeFixture(tabs: ["a", "b", "c", "d"])

        fixture.container.moveTab(fixture.key(name), to: index)

        #expect(fixture.order == expected)
    }

    @Test(arguments: [
        ("b", -1, true, ["b", "a", "c"]),
        ("b", 1, true, ["a", "c", "b"]),
        ("a", -1, false, ["a", "b", "c"]),
        ("c", 1, false, ["a", "b", "c"]),
        ("unknown", 1, false, ["a", "b", "c"])
    ])
    func `a tab moves one place unless it is at that end`(name: String, offset: Int, canMove: Bool, expected: [String]) async throws {
        let fixture = try await Self.makeFixture(tabs: ["a", "b", "c"])

        #expect(fixture.container.canMoveTab(fixture.key(name), by: offset) == canMove)
        fixture.container.moveTab(fixture.key(name), by: offset)

        #expect(fixture.order == expected)
    }

    @Test func `a relaunch brings back the tabs in the order they were moved to`() async throws {
        let fixture = try await Self.makeFixture(tabs: ["a", "b", "c"])

        fixture.container.moveTab(fixture.key("c"), to: 0)

        let relaunched = ChatContainerState(environment: fixture.chat.environment, defaults: fixture.preferences.defaults)
        _ = relaunched.restoreTabs()
        #expect(Self.order(of: relaunched) == ["c", "a", "b"])
        #expect(relaunched.selectedKey == fixture.key("c"))
    }

    @Test func `a move to the place the tab already has saves nothing`() async throws {
        let fixture = try await Self.makeFixture(tabs: ["a", "b"])
        // Another container over the same preferences saves other tabs, which a save by the first would replace.
        let other = ChatContainerState(environment: fixture.chat.environment, defaults: fixture.preferences.defaults)
        _ = other.restoreTabs()
        other.open(fixture.key("c").jid, accountID: fixture.chat.accountID)

        fixture.container.moveTab(fixture.key("a"), to: 0)

        let relaunched = ChatContainerState(environment: fixture.chat.environment, defaults: fixture.preferences.defaults)
        _ = relaunched.restoreTabs()
        #expect(Self.order(of: relaunched) == ["a", "b", "c"])
    }

    @Test func `moving a tab keeps the selected chat active and the moved chat unread`() async throws {
        let fixture = try await Self.makeFixture(tabs: ["bob", "carol"])
        let container = fixture.container
        let chatService = fixture.chat.environment.chatService
        let bob = try #require(container.state(for: fixture.key("bob")))
        let carol = try #require(container.state(for: fixture.key("carol")))
        try await eventually { bob.conversation != nil && !bob.isLoading }
        try await eventually { carol.conversation != nil && chatService.activeConversationID == carol.conversation?.id }
        var message = try XMPPMessage(type: .chat, to: .bare(#require(BareJID.parse("alice@example.com"))), id: "in-1")
        message.from = try .bare(#require(BareJID.parse("bob@example.com")))
        message.body = "while another chat is selected"
        await chatService.handleEvent(.messageReceived(message), accountID: fixture.chat.accountID)
        #expect(bob.unreadCount == 1)

        container.moveTab(fixture.key("bob"), to: 1)
        // Gives an activation the move might have scheduled the turns it needs.
        for _ in 0 ..< 200 {
            await Task.yield()
        }

        #expect(fixture.order == ["carol", "bob"])
        #expect(container.selectedKey == fixture.key("carol"))
        #expect(chatService.activeConversationID == carol.conversation?.id)
        #expect(bob.unreadCount == 1)
    }

    // MARK: - The selected tab

    @Test func `the selected tab moves by command and is asked back into view`() async throws {
        let fixture = try await Self.makeFixture(tabs: ["a", "b", "c"])
        let container = fixture.container
        #expect(container.canMoveSelectedTab(by: -1))
        #expect(!container.canMoveSelectedTab(by: 1))
        let requests = container.revealRequests

        container.moveSelectedTab(by: -1)

        #expect(fixture.order == ["a", "c", "b"])
        #expect(container.selectedKey == fixture.key("c"))
        #expect(container.revealRequests > requests)
        #expect(container.canMoveSelectedTab(by: 1))
    }

    @Test func `the selected tab can't be moved by command while the New Chat sheet is up`() async throws {
        let fixture = try await Self.makeFixture(tabs: ["a", "b"])

        fixture.container.newChat()

        #expect(!fixture.container.canMoveSelectedTab(by: -1))
    }

    @Test func `opening the selected chat again asks for its tab to be brought into view`() async throws {
        let fixture = try await Self.makeFixture(tabs: ["a", "b"])
        let container = fixture.container
        let requests = container.revealRequests

        container.open(fixture.key("b").jid, accountID: fixture.chat.accountID)

        #expect(container.selectedKey == fixture.key("b"))
        #expect(container.revealRequests > requests)
    }

    @Test func `moving a tab that is not picked by command leaves the bar where it is`() async throws {
        let fixture = try await Self.makeFixture(tabs: ["a", "b", "c"])
        let requests = fixture.container.revealRequests

        fixture.container.moveTab(fixture.key("a"), by: 1)

        #expect(fixture.container.revealRequests == requests)
    }

    // MARK: - Addresses

    @Test func `another spelling of a contact's address opens the same tab under the contact's name`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let accountID = fixture.chat.accountID
        try await fixture.chat.store.upsertContact(Contact(
            id: UUID(), accountID: accountID, jid: #require(BareJID.parse("bob@example.com")), name: "Bob",
            subscription: .both, groups: [], isBlocked: false, createdAt: Date()
        ))
        try await fixture.chat.environment.rosterService.loadContacts(for: accountID)

        container.open("Bob@example.com", accountID: accountID)
        container.open("bob@example.com", accountID: accountID)

        #expect(container.orderedTabs == [fixture.key("bob")])
        #expect(container.selectedState?.displayName == "Bob")
    }

    @Test func `a private chat keeps the nickname as it was given`() async throws {
        let fixture = try await Self.makeFixture()
        let address = "room@conference.example.com/Nick"

        fixture.container.open(address, accountID: fixture.chat.accountID)

        #expect(fixture.container.orderedTabs == [ConversationKey(accountID: fixture.chat.accountID, jid: address)])
    }
}
