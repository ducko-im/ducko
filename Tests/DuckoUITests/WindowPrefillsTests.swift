import AppKit
import DuckoTestSupport
import DuckoXMPP
import SwiftUI
import Testing
@testable import DuckoCore
@testable import DuckoUI

/// Add Contact and Join Room as a link fills them in.
@MainActor
struct WindowPrefillsTests {
    private static let bob = ContactPrefill(address: "bob@example.com", name: "Bob", group: "Ducks", accountID: nil)
    private static let pond = RoomPrefill(
        address: "pond@conference.example.com", nickname: "ally", password: RedactedText("edelweiss"), accountID: nil, draft: RedactedText("Quack")
    )
    private static let lake = RoomPrefill(
        address: "lake@conference.example.com", nickname: nil, password: nil, accountID: nil, draft: RedactedText("Splash")
    )

    /// A room the app was told to open once it was joined.
    private struct JoinedRoom: Equatable {
        let address: String
        let draft: RedactedText?
        let inBackground: Bool
    }

    /// A window with the content of one of the app's scenes, and what it is given there.
    @MainActor
    private final class Shown {
        let prefills = WindowPrefills()
        let contactList = ContactListWindowState()
        private(set) var joined: [JoinedRoom] = []
        private var window: NSWindow?
        private var tree: AccessibilityTree?

        func show(_ view: some View, in environment: AppEnvironment) -> AccessibilityTree {
            let openChat = OpenChatAction(prefills: prefills) { _, _ in } joinedRoomHandler: { [weak self] room, _, draft in
                self?.joined.append(JoinedRoom(address: room, draft: draft, inBackground: false))
            } backgroundHandler: { [weak self] room, _, draft in
                self?.joined.append(JoinedRoom(address: room, draft: draft, inBackground: true))
            }
            let window = showInWindow(
                view.environment(environment).environment(contactList).environment(prefills).environment(\.openChat, openChat)
            )
            let tree = AccessibilityTree(of: window)
            self.window = window
            self.tree = tree
            return tree
        }

        /// Takes the content out of its window, which SwiftUI sees as the window closing.
        func close() {
            window?.contentView = nil
            tree?.close()
            window?.close()
            (window, tree) = (nil, nil)
        }
    }

    /// An account connected with the modules a join needs, and the server's side of the connection.
    private static func makeConnected() async throws -> (ChatWindowFixture, MockServerSession) {
        let transport = MockTransport()
        let fixture = try await ChatWindowFixture.make(
            clientFactory: MockXMPPClientFactory(transport: transport, modules: [MUCModule(), ServiceDiscoveryModule()])
        )
        let session = MockServerSession(transport: transport)
        try await session.connect(fixture.environment, accountID: fixture.accountID)
        try await eventually { fixture.environment.bookmarksService.isBookmarkListSettled(accountID: fixture.accountID) }
        return (fixture, session)
    }

    @Test func `both windows start with the prefill's account, and with the first one when it names none`() async throws {
        let fixture = try await ChatContainerStateTests.makeFixture()
        for (accountID, title) in [(nil, "alice@example.com"), (fixture.accountID2, "alice@other.example")] {
            let shown = Shown()
            shown.prefills.contact = ContactPrefill(address: "bob@example.com", name: nil, group: nil, accountID: accountID)
            let contact = shown.show(AddContactWindow(), in: fixture.environment)
            try await eventually { contact.value(of: "add-contact-account-picker") == title }
            shown.close()

            shown.prefills.room = RoomPrefill(
                address: "pond@conference.example.com", nickname: nil, password: nil, accountID: accountID, draft: nil
            )
            let room = shown.show(JoinRoomWindow(), in: fixture.environment)
            try await eventually { room.value(of: "room-join-account-picker") == title }
            shown.close()
        }
    }

    @Test func `the printed form of a prefill holds neither its password nor its draft`() {
        for printed in [String(describing: Self.pond), String(reflecting: Self.pond)] {
            #expect(printed.contains("pond@conference.example.com"))
            #expect(!printed.contains("edelweiss") && !printed.contains("Quack"))
        }
    }

    // MARK: - Add Contact

    @Test func `Add Contact starts with the prefill, a newer one replaces the form, and closing the window clears it`() async throws {
        let environment = try await ChatWindowFixture.make().environment
        let shown = Shown()
        shown.prefills.contact = Self.bob
        let content = shown.show(AddContactWindow(), in: environment)
        try await eventually { content.isEnabled("add-contact-button") == true }
        #expect(content.value(of: "add-contact-jid-field") == "bob@example.com")
        #expect(content.value(of: "add-contact-name-field") == "Bob")
        #expect(content.value(of: "add-contact-group-picker") == "Ducks")

        let carol = ContactPrefill(address: "carol@example.com", name: nil, group: nil, accountID: nil)
        shown.prefills.contact = carol
        try await eventually { content.value(of: "add-contact-jid-field") == "carol@example.com" }
        #expect(content.value(of: "add-contact-name-field")?.isEmpty != false)
        #expect(content.value(of: "add-contact-group-picker") == "None")
        await leaveTimeForUnwantedWork()
        #expect(shown.prefills.contact?.id == carol.id)

        shown.close()
        try await eventually { shown.prefills.contact == nil }
    }

    @Test func `a request refused after a newer link came reports in Contacts, not in the new form`() async throws {
        let fixture = try await RosterUIFixture.connected()
        let shown = Shown()
        defer { shown.close() }
        shown.prefills.contact = ContactPrefill(address: "carol@example.com", name: nil, group: nil, accountID: nil)
        let content = shown.show(AddContactWindow(), in: fixture.environment)
        try await eventually { content.isEnabled("add-contact-button") == true }
        #expect(content.press("add-contact-button"))
        let request = try await fixture.server.next("type=\"set\"")
        #expect(request.contains("carol@example.com"))

        let dave = ContactPrefill(address: "dave@example.com", name: nil, group: nil, accountID: nil)
        shown.prefills.contact = dave
        try await eventually { content.value(of: "add-contact-jid-field") == "dave@example.com" }
        await fixture.server.reply(
            to: request, type: "error",
            contents: "<error type='cancel'><not-allowed xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error>"
        )

        try await eventually { shown.contactList.rosterNotice?.contains("carol@example.com") == true }
        #expect(!content.holds("add-contact-error"))
        #expect(shown.prefills.contact?.id == dave.id)
        await fixture.tearDown()
    }

    // MARK: - Join Room

    @Test func `joining a newer link's room doesn't send it the older one's password`() async throws {
        let (fixture, session) = try await Self.makeConnected()
        await session.transport.answerDiscoInfo(of: Self.lake.address)
        let shown = Shown()
        defer { shown.close() }
        shown.prefills.room = Self.pond
        let content = shown.show(JoinRoomWindow(), in: fixture.environment)
        try await eventually { content.isEnabled("join-room-button") == true }

        shown.prefills.room = Self.lake
        try await eventually { content.value(of: "room-nickname-field") == "alice" }
        #expect(content.press("join-room-button"))

        let join = try await session.next("to=\"lake@conference.example.com/alice\"")
        #expect(!join.contains("<password"))
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
    }

    @Test func `Join Room starts with the prefill and without its room list, which is back once the prefill is gone`() async throws {
        let environment = try await ChatWindowFixture.make().environment
        let shown = Shown()
        shown.prefills.room = Self.pond
        let content = shown.show(JoinRoomWindow(), in: environment)
        try await eventually { content.isEnabled("join-room-button") == true }
        #expect(content.value(of: "room-jid-field") == "pond@conference.example.com")
        #expect(content.isEnabled("room-jid-field") == true)
        #expect(content.value(of: "room-nickname-field") == "ally")
        #expect(!content.holds("channel-search-field"))

        shown.prefills.room = Self.lake
        try await eventually { content.value(of: "room-jid-field") == "lake@conference.example.com" }
        // Without a nickname in the prefill, the account's own is filled in.
        try await eventually { content.value(of: "room-nickname-field") == "alice" }
        await leaveTimeForUnwantedWork()
        #expect(shown.prefills.room?.id == Self.lake.id)

        shown.prefills.room = nil
        try await eventually { content.holds("channel-search-field") }
        #expect(content.value(of: "room-jid-field")?.isEmpty != false)

        shown.prefills.room = Self.pond
        shown.close()
        try await eventually { shown.prefills.room == nil }
    }

    @Test func `a join still running when a newer link comes opens its room in the background, with its own draft`() async throws {
        let (fixture, session) = try await Self.makeConnected()
        await session.transport.answerDiscoInfo(of: Self.pond.address)
        let shown = Shown()
        defer { shown.close() }
        shown.prefills.room = Self.pond
        let content = shown.show(JoinRoomWindow(), in: fixture.environment)
        try await eventually { content.isEnabled("join-room-button") == true }
        #expect(content.press("join-room-button"))
        let join = try await session.next("to=\"pond@conference.example.com/ally\"")
        #expect(join.contains("<password>edelweiss</password>"))

        shown.prefills.room = Self.lake
        shown.prefills.noteOpenedLink()
        try await eventually { content.value(of: "room-jid-field") == "lake@conference.example.com" }
        await session.admit("pond@conference.example.com/ally")

        try await eventually { !shown.joined.isEmpty }
        #expect(shown.joined == [JoinedRoom(address: Self.pond.address, draft: RedactedText("Quack"), inBackground: true)])
        #expect(shown.prefills.room?.id == Self.lake.id)

        await session.transport.answerDiscoInfo(of: Self.lake.address)
        try await eventually { content.value(of: "room-nickname-field") == "alice" }
        #expect(content.press("join-room-button"))
        _ = try await session.next("to=\"lake@conference.example.com/alice\"")
        await session.admit("lake@conference.example.com/alice")
        try await eventually { shown.joined.count == 2 }
        #expect(shown.joined.last == JoinedRoom(address: Self.lake.address, draft: RedactedText("Splash"), inBackground: false))
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
    }

    /// What the user does around a join.
    private enum Meanwhile: CaseIterable {
        case waits, closesWindow, opensContactLink, openedContactLinkBefore
    }

    @Test(arguments: Meanwhile.allCases)
    private func `a joined room's chat only gets a tab once any newer link was opened during the join`(_ meanwhile: Meanwhile) async throws {
        let (fixture, session) = try await Self.makeConnected()
        await session.transport.answerDiscoInfo(of: Self.pond.address)
        let shown = Shown()
        defer { shown.close() }
        shown.prefills.room = Self.pond
        let content = shown.show(JoinRoomWindow(), in: fixture.environment)
        try await eventually { content.isEnabled("join-room-button") == true }
        if meanwhile == .openedContactLinkBefore {
            shown.prefills.contact = Self.bob
            shown.prefills.noteOpenedLink()
        }
        #expect(content.press("join-room-button"))
        _ = try await session.next("to=\"pond@conference.example.com/ally\"")

        switch meanwhile {
        case .waits, .openedContactLinkBefore:
            break
        case .closesWindow:
            shown.close()
            try await eventually { shown.prefills.room == nil }
        case .opensContactLink:
            shown.prefills.contact = Self.bob
            shown.prefills.noteOpenedLink()
        }
        await session.admit("pond@conference.example.com/ally")

        try await eventually { !shown.joined.isEmpty }
        #expect(shown.joined == [JoinedRoom(address: Self.pond.address, draft: RedactedText("Quack"), inBackground: meanwhile == .opensContactLink)])
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
    }

    @Test(arguments: [false, true])
    func `the room of an accepted invitation only gets a tab once a newer link was opened`(_ opensLink: Bool) async throws {
        let (fixture, session) = try await Self.makeConnected()
        let room = try #require(BareJID.parse(Self.pond.address))
        let inviter = try #require(BareJID.parse("bob@example.com"))
        await session.transport.answerDiscoInfo(of: Self.pond.address)
        await fixture.environment.chatService.handleEvent(
            .roomInviteReceived(RoomInvite(room: room, from: .bare(inviter))), accountID: fixture.accountID
        )
        let shown = Shown()
        defer { shown.close() }
        let content = shown.show(RoomInviteBanner(isEditingNickname: .constant(false)), in: fixture.environment)
        try await eventually { content.isEnabled("room-invite-accept") == true }
        #expect(content.press("room-invite-accept"))
        _ = try await session.next("to=\"pond@conference.example.com/alice\"")

        if opensLink { shown.prefills.noteOpenedLink() }
        await session.admit("pond@conference.example.com/alice")

        try await eventually { !shown.joined.isEmpty }
        #expect(shown.joined == [JoinedRoom(address: Self.pond.address, draft: nil, inBackground: opensLink)])
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
    }

    @Test func `a join refused after a newer link came reports in Contacts, not in the new form`() async throws {
        let (fixture, session) = try await Self.makeConnected()
        await session.transport.answerDiscoInfo(of: Self.pond.address)
        let shown = Shown()
        defer { shown.close() }
        shown.prefills.room = Self.pond
        let content = shown.show(JoinRoomWindow(), in: fixture.environment)
        try await eventually { content.isEnabled("join-room-button") == true }
        #expect(content.press("join-room-button"))
        _ = try await session.next("to=\"pond@conference.example.com/ally\"")

        shown.prefills.room = Self.lake
        try await eventually { content.value(of: "room-jid-field") == "lake@conference.example.com" }
        await session.transport.simulateReceive(
            "<presence from='pond@conference.example.com/ally' type='error'><error type='auth'>"
                + "<not-authorized xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></presence>"
        )

        try await eventually { shown.contactList.rosterNotice?.contains("pond@conference.example.com") == true }
        #expect(!content.holds("join-room-error"))
        #expect(content.isEnabled("join-room-button") == true)
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
    }

    @Test func `a prefilled form asks for the room service only once Join is pressed`() async throws {
        let (fixture, session) = try await Self.makeConnected()
        let shown = Shown()
        defer { shown.close() }
        shown.prefills.room = RoomPrefill(address: "pond", nickname: "ally", password: nil, accountID: nil, draft: nil)
        await session.transport.clearSentBytes()

        let content = shown.show(JoinRoomWindow(), in: fixture.environment)
        try await eventually { content.isEnabled("join-room-button") == true }
        await leaveTimeForUnwantedWork()
        #expect(await session.transport.sentBytes.isEmpty)

        #expect(content.press("join-room-button"))
        let services = try await session.next(XMPPNamespaces.discoItems)
        await session.reply(to: services, from: "example.com", contents: "<query xmlns='\(XMPPNamespaces.discoItems)'/>")
        try await eventually { content.value(of: "join-room-error") == "No MUC service found on server" }
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
    }
}
