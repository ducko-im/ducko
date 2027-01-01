import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import SwiftUI
import Testing
@testable import DuckoUI

/// Which account a link counts as clicked in, by where the user clicks it.
@MainActor
struct OpenXMPPLinkTests {
    private struct Click: Equatable {
        let link: XMPPLink
        let accountID: UUID?
    }

    @MainActor
    private final class Clicks {
        private(set) var all: [Click] = []

        var action: OpenXMPPLinkAction {
            OpenXMPPLinkAction { [self] in all.append(Click(link: $0, accountID: $1)) }
        }
    }

    /// The account the rows of the list in `view` tell the app, once the list hosts one. The rows' links open through
    /// what the list hands to them, since a hosted cell gets nothing from the environment around the list.
    private static func accountOfRows(in view: some View, _ environment: AppEnvironment) async throws -> UUID? {
        let clicks = Clicks()
        let window = showInWindow(view.environment(environment).environment(\.openXMPPLink, clicks.action), size: CGSize(width: 800, height: 400))
        defer { window.close() }
        var cell: TranscriptListCell?
        try await eventually {
            window.layoutIfNeeded()
            cell = window.contentView.flatMap { descendants(of: $0, as: TranscriptListCell.self).first }
            return cell != nil
        }
        let link = try #require(XMPPLink("xmpp:room@conference.example.com?join"))
        cell?.content.openXMPPLink(link)
        let click = try #require(clicks.all.first)
        #expect(click.link == link)
        return click.accountID
    }

    @Test func `a link in a chat is clicked in the chat's account`() async throws {
        let fixture = try await ChatWindowFixture.make(loads: false)
        await fixture.transcripts.addMessage(ChatMessage(
            id: UUID(), conversationID: fixture.conversationID, fromJID: ChatWindowFixture.jidString, body: "Hi",
            timestamp: Date(timeIntervalSince1970: 1_700_000_000), isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
        ))
        await fixture.windowState.load()

        let accountID = try await Self.accountOfRows(in: MessageListView(windowState: fixture.windowState), fixture.environment)

        #expect(accountID == fixture.accountID)
    }

    @Test(arguments: [false, true])
    func `a link in Chat History is clicked in its conversation's account, and an imported log has none`(isImported: Bool) async throws {
        let library = try TranscriptLibraryFixture()
        await library.seed()
        await library.state.load()
        await library.state.select(.conversation(isImported ? library.dave.id : library.carol.id))?.value

        let accountID = try await Self.accountOfRows(in: TranscriptDetailView(state: library.state), library.environment)

        #expect(accountID == (isImported ? nil : library.work.id))
    }

    /// Presses the link to `address` in `view`, and returns what the app is asked to open.
    private static func press(_ address: String, in view: some View, _ environment: AppEnvironment) async throws -> [Click] {
        let clicks = Clicks()
        let window = showInWindow(view.environment(environment).environment(\.openXMPPLink, clicks.action))
        let tree = AccessibilityTree(of: window)
        defer {
            tree.close()
            window.close()
        }
        try await eventually { tree.pressLink(to: address) }
        try await eventually { !clicks.all.isEmpty }
        return clicks.all
    }

    @Test func `a server's contact address is clicked in the account shown, in Settings and in Server Info`() async throws {
        let transport = MockTransport()
        await transport.autoReply { stanza in
            guard stanza.contains(XMPPNamespaces.discoInfo), let id = extractIQID(from: stanza) else { return nil }
            return "<iq type='result' id='\(id)' from='example.com'><query xmlns='\(XMPPNamespaces.discoInfo)'>"
                + "<x xmlns='jabber:x:data' type='result'><field var='FORM_TYPE' type='hidden'><value>\(XMPPNamespaces.serverInfo)</value></field>"
                + "<field var='admin-addresses'><value>xmpp:help@example.com</value></field></x></query></iq>"
        }
        let fixture = try await ChatWindowFixture.make(clientFactory: MockXMPPClientFactory(transport: transport, modules: [ServiceDiscoveryModule()]))
        try await MockServerSession(transport: transport).connect(fixture.environment, accountID: fixture.accountID)
        let account = try #require(fixture.environment.accountService.accounts.first)
        let address = "xmpp:help@example.com"
        let expected = try [Click(link: #require(XMPPLink(address)), accountID: fixture.accountID)]

        let inSettings = try await Self.press(address, in: Form { AccountStatusCard(account: account) }, fixture.environment)
        let inServerInfo = try await Self.press(address, in: ServerInfoView(accountID: account.id), fixture.environment)

        #expect(inSettings == expected)
        #expect(inServerInfo == expected)
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
    }
}
