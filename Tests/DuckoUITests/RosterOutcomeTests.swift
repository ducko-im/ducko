import AppKit
import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoUI

@MainActor
struct RosterOutcomeTests {
    @Test func `the contact info removal preserves a partial notice with account and contact context`() async throws {
        let fixture = try await RosterUIFixture.connected()
        let state = ContactInfoWindowState(ref: ContactInfoRef(accountID: fixture.accountID, jid: "bob@example.com"), environment: fixture.environment)
        await state.load()
        let action = Task { await state.remove() }

        try await fixture.completeRemovalWithFailedReadback()

        await action.value
        #expect(state.contact == nil)
        #expect(!state.isRemoving)
        #expect(state.rosterNotice?.contains("alice@example.com") == true)
        #expect(state.rosterNotice?.contains("bob@example.com") == true)
        #expect(state.rosterNotice?.contains("sync") == true)
        await fixture.tearDown()
    }

    /// A failed room action, and a failed bookmark update after a room action that worked, each name the account and
    /// the room in the notice. One that worked entirely shows none.
    @Test(arguments: [RoomActionResult.failed, .bookmarkFailed, .succeeded])
    func `a room action's failure or failed bookmark update shows a notice naming the account and the room`(result: RoomActionResult) async throws {
        let fixture = try await RosterUIFixture.connected()
        let room = try #require(BareJID.parse("room@conference.example.com"))
        let conversation = Conversation(
            id: UUID(), accountID: fixture.accountID, jid: room, type: .groupchat, isMuted: false, unreadCount: 0, createdAt: Date()
        )
        let error = ChatService.ChatServiceError.roomBusy(room)
        let windowState = ContactListWindowState()

        await windowState.runRoomAction(on: conversation, accountID: fixture.accountID, environment: fixture.environment) {
            switch result {
            case .failed: throw error
            case .bookmarkFailed: return RoomActionOutcome(bookmarkError: error)
            case .succeeded: return RoomActionOutcome(bookmarkError: nil)
            }
        }

        if result == .succeeded {
            #expect(windowState.rosterNotice == nil)
        } else {
            #expect(windowState.rosterNotice == "alice@example.com: room@conference.example.com: \(error.localizedDescription)")
        }
        await fixture.tearDown()
    }

    enum RoomActionResult {
        case failed, bookmarkFailed, succeeded
    }

    @Test func `the contact list removal confirms first and preserves a partial notice`() async throws {
        let fixture = try await RosterUIFixture.connected()
        let contact = try #require(fixture.environment.rosterService.contact(jidString: "bob@example.com", accountID: fixture.accountID))
        let windowState = ContactListWindowState()
        let builder = ContactListMenuBuilder(
            openChat: OpenChatAction { _, _ in }, openWindow: nil, transcriptScope: nil, presentRowAction: { _ in },
            requestRemoval: { windowState.requestRemoval(of: $0) }, requestBlock: { _ in }, unblock: { _ in }, requestRoomRemoval: { _ in },
            runRoomAction: { _, _, _ in }, regroup: { _, _ in }, openNewGroup: { _ in }, target: NSView(), action: Selector(("unused:"))
        )
        let menu = try #require(builder.menu(for: .contact(section: .group("Ungrouped"), contact: contact, conversationID: nil), pinnedMove: nil, environment: fixture.environment))
        let item = try #require(menu.items.first { $0.accessibilityIdentifier() == "contact-context-remove" })
        try #require(item.representedObject as? MenuCommand).run()

        // The context item only asks for confirmation; nothing reaches the server yet.
        let requested = try #require(windowState.pendingRemoval)
        #expect(requested.jid == contact.jid)
        #expect(requested.accountID == contact.accountID)
        let sent = await fixture.transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
        #expect(!sent.contains { $0.contains("jabber:iq:roster") })

        // Dismissing the confirmation dialog clears the pending removal before the confirmed removal runs.
        windowState.pendingRemoval = nil
        let action = Task { await windowState.confirmRemoval(requested, environment: fixture.environment) }

        try await fixture.completeRemovalWithFailedReadback()

        await action.value
        #expect(windowState.rosterNotice?.contains("alice@example.com") == true)
        #expect(windowState.rosterNotice?.contains("bob@example.com") == true)
        // Only the confirmed removal reached the server, not a second one started by the context item itself.
        let rosterSets = await fixture.transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            .filter { $0.contains("jabber:iq:roster") && $0.contains("type=\"set\"") }
        #expect(rosterSets.count == 1)
        await fixture.tearDown()
    }

    private static let groupedBob = "<item jid='bob@example.com' subscription='both' name='Bob'><group>Friends</group><group>Work</group></item>"

    @Test func `a move keeps the contact's roster name and private alias`() async throws {
        let fixture = try await RosterUIFixture.connected(item: Self.groupedBob, alias: "Bobby")
        let bob = try #require(fixture.bob)
        let windowState = ContactListWindowState()

        let action = Task {
            await windowState.regroupReporting(bob, change: .edit(add: ["Family"], remove: ["Friends"]), environment: fixture.environment)
        }
        let set = try await fixture.completeMutation(
            readingBack: "<item jid='bob@example.com' subscription='both' name='Bob'><group>Work</group><group>Family</group></item>"
        )
        await action.value

        #expect(set.contains("name=\"Bob\""))
        #expect(set.contains("<group>Work</group><group>Family</group>"))
        #expect(!set.contains("<group>Friends</group>"))
        #expect(windowState.rosterNotice == nil)
        #expect(fixture.bob?.localAlias == "Bobby")
        #expect(fixture.bob.map { Set($0.groups) } == ["Work", "Family"])
        await fixture.tearDown()
    }

    @Test(arguments: [
        (true, "The contact was removed or replaced in the meantime. Start the change again"),
        (false, "The contact changed in the meantime. Check it and try again")
    ])
    func `a regroup of a contact that changed since the action began sends nothing and says so`(replaced: Bool, detail: String) async throws {
        let fixture = try await RosterUIFixture.connected(item: Self.groupedBob)
        var snapshot = try #require(fixture.bob)
        if replaced {
            snapshot.id = UUID()
        } else {
            snapshot.groups = ["Friends"]
        }
        let windowState = ContactListWindowState()

        await windowState.regroupReporting(snapshot, change: .edit(add: ["Family"], remove: ["Friends"]), environment: fixture.environment)

        #expect(windowState.rosterNotice?.hasPrefix("alice@example.com: bob@example.com: ") == true)
        #expect(windowState.rosterNotice?.hasSuffix(detail) == true)
        #expect(await fixture.sentRosterSets().isEmpty)
        await fixture.tearDown()
    }

    @Test func `a regroup the read-back contradicts says so in the notice`() async throws {
        let fixture = try await RosterUIFixture.connected(item: Self.groupedBob)
        let bob = try #require(fixture.bob)
        let windowState = ContactListWindowState()

        let action = Task { await windowState.regroupReporting(bob, change: .clear, environment: fixture.environment) }
        _ = try await fixture.completeMutation(readingBack: Self.groupedBob)
        await action.value

        let expected = RosterCommandOutcome(
            operation: .update, accountID: fixture.accountID, jid: "bob@example.com", localStatus: .different, subscriptionStatus: .notRequested
        )
        #expect(windowState.rosterNotice == "alice@example.com: \(expected.message)")
        await fixture.tearDown()
    }
}

@MainActor
private final class RosterUIFixture {
    let transport: MockTransport
    let environment: AppEnvironment
    let accountID: UUID
    private let server: MockServerSession

    private init(server: MockServerSession, environment: AppEnvironment, accountID: UUID) {
        self.transport = server.transport
        self.server = server
        self.environment = environment
        self.accountID = accountID
    }

    /// Connects with a roster holding `item`, Bob, and gives him the private alias `alias` when one is passed.
    static func connected(item: String = "<item jid='bob@example.com'/>", alias: String? = nil) async throws -> RosterUIFixture {
        let transport = MockTransport()
        let store = MockPersistenceStore()
        let environment = AppEnvironment(
            store: store, transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore(),
            clientFactory: MockXMPPClientFactory(transport: transport, modules: [RosterModule()])
        )
        let id = try await environment.accountService.createAccount(jidString: "alice@example.com")
        let server = MockServerSession(transport: transport)
        try await server.connect(environment, accountID: id) { server in
            let initial = try await server.next("jabber:iq:roster")
            await server.reply(to: initial, contents: "<query xmlns='jabber:iq:roster'>\(item)</query>")
        }
        try await eventually { environment.rosterService.contact(jidString: "bob@example.com", accountID: id) != nil }
        if let alias, let bob = environment.rosterService.contact(jidString: "bob@example.com", accountID: id) {
            try await store.updateContactIfExists(bob.id, accountID: id, update: .alias(alias))
            try await environment.rosterService.loadContacts(for: id)
        }
        await transport.clearSentBytes()
        return RosterUIFixture(server: server, environment: environment, accountID: id)
    }

    var bob: Contact? {
        environment.rosterService.contact(jidString: "bob@example.com", accountID: accountID)
    }

    /// Acknowledges the next roster set and answers its read-back with a roster holding `item`. Returns the set.
    func completeMutation(readingBack item: String) async throws -> String {
        let mutation = try await server.next("type=\"set\"")
        await server.reply(to: mutation)
        let readback = try await server.next("type=\"get\"")
        await server.reply(to: readback, contents: "<query xmlns='jabber:iq:roster'>\(item)</query>")
        return mutation
    }

    func sentRosterSets() async -> [String] {
        await transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            .filter { $0.contains("jabber:iq:roster") && $0.contains("type=\"set\"") }
    }

    /// Acknowledges the removal, then removes the contact by push while its readback is still pending, so the
    /// confirmed removal ends with an incomplete outcome.
    func completeRemovalWithFailedReadback() async throws {
        let mutation = try await server.next("type=\"set\"")
        await server.reply(to: mutation)
        let readback = try await server.next("type=\"get\"")
        await transport.simulateReceive("<iq type='set' id='removed'><query xmlns='jabber:iq:roster'><item jid='bob@example.com' subscription='remove'/></query></iq>")
        try await eventually { self.environment.rosterService.contact(jidString: "bob@example.com", accountID: self.accountID) == nil }
        await server.reply(to: readback)
    }

    func tearDown() async {
        await environment.accountService.disconnect(accountID: accountID)
        await environment.shutdown(within: .seconds(2))
    }
}
