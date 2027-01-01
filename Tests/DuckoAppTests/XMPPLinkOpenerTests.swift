import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoApp
@testable import DuckoUI

private enum Shown: Equatable {
    case window(String)
    case chatWindow
    case alert(XMPPLinkAlert)
}

@MainActor
private final class LinkFixture {
    let store = MockPersistenceStore()
    let environment: AppEnvironment
    let container: ChatContainerState
    let prefills = WindowPrefills()
    let opener: XMPPLinkOpener
    private(set) var shown: [Shown] = []
    private let preferences = PreferencesFixture()

    init() {
        self.environment = AppEnvironment(store: store, transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
        self.container = ChatContainerState(environment: environment, defaults: preferences.defaults)
        var alert: (XMPPLinkAlert) -> Void = { _ in }
        self.opener = XMPPLinkOpener(environment: environment, chatContainer: container, prefills: prefills) { alert($0) }
        alert = { [weak self] in self?.shown.append(.alert($0)) }
        opener.openWindow = { [weak self] in self?.shown.append(.window($0)) }
        opener.openChatWindow = { [weak self] in self?.shown.append(.chatWindow) }
    }

    /// Adds `count` accounts and loads them, as Contacts does.
    @discardableResult
    func loadAccounts(_ count: Int = 1, isEnabled: Bool = true) async throws -> [UUID] {
        var ids: [UUID] = []
        for index in 0 ..< count {
            let jid = try #require(BareJID(localPart: "user\(index)", domainPart: "example.com"))
            let account = Account(id: UUID(), jid: jid, isEnabled: isEnabled, connectOnLaunch: false, createdAt: Date())
            await store.addAccount(account)
            ids.append(account.id)
        }
        try await environment.accountService.loadAccounts()
        return ids
    }

    func removeAccounts() async throws {
        for account in environment.accountService.accounts {
            try await store.deleteAccount(account.id)
        }
        try await environment.accountService.loadAccounts()
    }

    /// Holds the next link that is opened while it reads what the accounts know. Returns what lets it go on.
    func holdNextLink() async -> (entered: AsyncSemaphore, release: AsyncSemaphore) {
        let gate = (entered: AsyncSemaphore(), release: AsyncSemaphore())
        await store.installFetchConversationsGate(entered: gate.entered, release: gate.release)
        return gate
    }

    var openChats: [String] {
        container.orderedTabs.map(\.jid)
    }
}

private func link(to name: String, _ query: String = "") throws -> XMPPLink {
    try #require(XMPPLink("xmpp:\(name)@example.org\(query)"))
}

private func url(_ text: String) throws -> URL {
    try #require(URL(string: text))
}

@MainActor
struct XMPPLinkOpenerTests {
    // MARK: - What a link opens

    @Test
    func `A link opens the person's chat with its text, and no other window`() async throws {
        let fixture = LinkFixture()
        let accountID = try await fixture.loadAccounts()[0]

        try fixture.opener.open(link(to: "bob", "?message;body=Hello"), clickedIn: accountID)

        try await eventually { !fixture.shown.isEmpty }
        #expect(fixture.shown == [.chatWindow])
        let key = ConversationKey(accountID: accountID, jid: "bob@example.org")
        #expect(fixture.container.selectedKey == key)
        #expect(fixture.container.state(for: key)?.draftText == "Hello")
    }

    @Test
    func `A link clicked in an account's chat opens with that account`() async throws {
        let fixture = LinkFixture()
        let accountID = try await fixture.loadAccounts(2)[1]

        try fixture.opener.open(link(to: "bob"), clickedIn: accountID)

        try await eventually { !fixture.shown.isEmpty }
        #expect(fixture.container.selectedKey == ConversationKey(accountID: accountID, jid: "bob@example.org"))
    }

    @Test
    func `A link from elsewhere that no account fits opens New Chat filled in`() async throws {
        let fixture = LinkFixture()
        try await fixture.loadAccounts(2)

        try fixture.opener.receive([url("xmpp:bob@example.org?message;body=Hello")])

        try await eventually { !fixture.shown.isEmpty }
        #expect(fixture.shown == [.chatWindow])
        #expect(fixture.openChats.isEmpty)
        #expect(fixture.container.newChatRequest?.address == "bob@example.org")
        #expect(fixture.container.newChatRequest?.draft == RedactedText("Hello"))
    }

    @Test
    func `A contact link opens Add Contact filled in`() async throws {
        let fixture = LinkFixture()
        let accountID = try await fixture.loadAccounts()[0]

        try fixture.opener.open(link(to: "bob", "?roster;name=Bob;group=Friends"), clickedIn: accountID)

        try await eventually { !fixture.shown.isEmpty }
        #expect(fixture.shown == [.window("add-contact")])
        let prefill = try #require(fixture.prefills.contact)
        #expect(prefill.address == "bob@example.org")
        #expect(prefill.name == "Bob")
        #expect(prefill.group == "Friends")
        #expect(prefill.accountID == accountID)
    }

    @Test
    func `A join link opens Join Room with its password and the stored nickname`() async throws {
        let fixture = LinkFixture()
        let accountID = try await fixture.loadAccounts()[0]
        let jid = try #require(BareJID(localPart: "team", domainPart: "example.org"))
        await fixture.store.addConversation(Conversation(
            id: UUID(), accountID: accountID, jid: jid, type: .groupchat, isMuted: false, unreadCount: 0,
            roomNickname: "ally", createdAt: Date()
        ))

        try fixture.opener.open(link(to: "team", "?join;password=secret"), clickedIn: nil)

        try await eventually { !fixture.shown.isEmpty }
        #expect(fixture.shown == [.window("join-room")])
        let prefill = try #require(fixture.prefills.room)
        #expect(prefill.address == "team@example.org")
        #expect(prefill.nickname == "ally")
        #expect(prefill.password == RedactedText("secret"))
        #expect(prefill.accountID == accountID)
    }

    @Test
    func `A link's text for a room not joined yet goes to Join Room`() async throws {
        let fixture = LinkFixture()
        let accountID = try await fixture.loadAccounts()[0]
        let jid = try #require(BareJID(localPart: "other", domainPart: "example.org"))
        await fixture.store.addConversation(Conversation(
            id: UUID(), accountID: accountID, jid: jid, type: .groupchat, isMuted: false, unreadCount: 0, createdAt: Date()
        ))

        try fixture.opener.open(link(to: "team", "?message;body=Hello"), clickedIn: nil)

        try await eventually { !fixture.shown.isEmpty }
        #expect(fixture.shown == [.window("join-room")])
        #expect(fixture.prefills.room?.draft == RedactedText("Hello"))
    }

    // MARK: - Links from other apps

    @Test
    func `Of several links, only the last usable one opens`() async throws {
        let fixture = LinkFixture()
        try await fixture.loadAccounts()

        try fixture.opener.receive([
            url("xmpp:bob@example.org"), url("xmpp:carol@example.org"), url("xmpp:example.org"), url("https://example.org")
        ])

        try await eventually { !fixture.shown.isEmpty }
        await leaveTimeForUnwantedWork()
        #expect(fixture.shown == [.chatWindow])
        #expect(fixture.openChats == ["carol@example.org"])
    }

    @Test
    func `A link without a usable address shows an alert and opens nothing`() async throws {
        let fixture = LinkFixture()
        try await fixture.loadAccounts()

        try fixture.opener.receive([url("xmpp:example.org")])

        #expect(fixture.shown == [.alert(.unusableLink)])
    }

    @Test
    func `A launch by a link without a usable address still opens Contacts`() throws {
        let fixture = LinkFixture()

        try fixture.opener.receive([url("xmpp:example.org")])

        #expect(fixture.shown == [.window("contacts"), .alert(.unusableLink)])
    }

    @Test
    func `A link shows an alert while every account is disabled`() async throws {
        let fixture = LinkFixture()
        try await fixture.loadAccounts(isEnabled: false)

        try fixture.opener.receive([url("xmpp:bob@example.org")])

        try await eventually { !fixture.shown.isEmpty }
        #expect(fixture.shown == [.alert(.noEnabledAccount)])
        #expect(fixture.openChats.isEmpty)
    }

    // MARK: - Waiting for an account

    @Test
    func `A link without an account opens Contacts, waits, and opens once`() async throws {
        let fixture = LinkFixture()

        try fixture.opener.receive([url("xmpp:bob@example.org")])
        #expect(fixture.shown == [.window("contacts")])

        try await fixture.loadAccounts()
        fixture.opener.openWaitingLink()
        fixture.opener.openWaitingLink()
        try await eventually { fixture.shown.count > 1 }
        fixture.opener.openWaitingLink()
        await leaveTimeForUnwantedWork()

        #expect(fixture.shown == [.window("contacts"), .chatWindow])
        #expect(fixture.openChats == ["bob@example.org"])
    }

    @Test
    func `A waiting link keeps the account it was clicked in`() async throws {
        let fixture = LinkFixture()
        let accountID = try await fixture.loadAccounts(2)[1]
        let accounts = await fixture.store.accounts
        try await fixture.removeAccounts()

        try fixture.opener.open(link(to: "bob"), clickedIn: accountID)
        for account in accounts {
            await fixture.store.addAccount(account)
        }
        try await fixture.environment.accountService.loadAccounts()
        fixture.opener.openWaitingLink()

        try await eventually { fixture.shown.contains(.chatWindow) }
        #expect(fixture.container.selectedKey == ConversationKey(accountID: accountID, jid: "bob@example.org"))
    }

    @Test
    func `A newer link replaces a waiting one`() async throws {
        let fixture = LinkFixture()

        try fixture.opener.open(link(to: "bob"), clickedIn: nil)
        try fixture.opener.open(link(to: "carol"), clickedIn: nil)
        try await fixture.loadAccounts()
        fixture.opener.openWaitingLink()

        try await eventually { fixture.shown.contains(.chatWindow) }
        await leaveTimeForUnwantedWork()
        #expect(fixture.openChats == ["carol@example.org"])
    }

    @Test
    func `A newer link that opens at once drops a waiting one`() async throws {
        let fixture = LinkFixture()

        try fixture.opener.open(link(to: "bob"), clickedIn: nil)
        try await fixture.loadAccounts()
        try fixture.opener.open(link(to: "carol"), clickedIn: nil)
        fixture.opener.openWaitingLink()

        try await eventually { fixture.shown.contains(.chatWindow) }
        await leaveTimeForUnwantedWork()
        #expect(fixture.openChats == ["carol@example.org"])
    }

    // MARK: - Changes while a link is being opened

    @Test
    func `A link still opens when a newer one opens first`() async throws {
        let fixture = LinkFixture()
        try await fixture.loadAccounts()
        let gate = await fixture.holdNextLink()

        try fixture.opener.open(link(to: "bob"), clickedIn: nil)
        await gate.entered.wait()
        try fixture.opener.open(link(to: "carol"), clickedIn: nil)
        try await eventually { fixture.openChats == ["carol@example.org"] }
        await gate.release.signal()

        try await eventually { fixture.openChats.count == 2 }
        await leaveTimeForUnwantedWork()
        #expect(fixture.openChats == ["carol@example.org", "bob@example.org"])
        #expect(fixture.shown == [.chatWindow, .chatWindow])
    }

    @Test
    func `A link whose last account is removed while it is being opened says so and doesn't wait`() async throws {
        let fixture = LinkFixture()
        try await fixture.loadAccounts()
        let gate = await fixture.holdNextLink()

        try fixture.opener.open(link(to: "bob"), clickedIn: nil)
        await gate.entered.wait()
        try await fixture.removeAccounts()
        await gate.release.signal()
        try await eventually { !fixture.shown.isEmpty }
        #expect(fixture.shown == [.alert(.noEnabledAccount)])

        try await fixture.loadAccounts()
        fixture.opener.openWaitingLink()
        await leaveTimeForUnwantedWork()
        #expect(fixture.openChats.isEmpty)
    }

    @Test
    func `Every link that opens something counts, whatever it opens`() async throws {
        let fixture = LinkFixture()
        try await fixture.loadAccounts()

        for (index, query) in ["", "?roster", "?join"].enumerated() {
            try fixture.opener.open(link(to: "bob", query), clickedIn: nil)
            try await eventually { fixture.prefills.openedLinks == index + 1 }
        }

        // With a second account, none fits, so New Chat asks for one.
        let withTwoAccounts = LinkFixture()
        try await withTwoAccounts.loadAccounts(2)
        try withTwoAccounts.opener.receive([url("xmpp:bob@example.org")])
        try await eventually { withTwoAccounts.prefills.openedLinks == 1 }
        #expect(withTwoAccounts.container.newChatRequest != nil)
    }
}
