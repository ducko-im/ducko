import AppKit
import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct ContactListOwnersTests {
    private func room(name: String = "Room") -> Conversation {
        Conversation(
            id: UUID(), accountID: UUID(), jid: BareJID(localPart: "room", domainPart: "conference.example.com")!,
            type: .groupchat, displayName: name, isMuted: false, unreadCount: 0, createdAt: Date()
        )
    }

    private func environment() -> AppEnvironment {
        AppEnvironment(store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
    }

    @Test
    func `width measurement follows names compact rows bounds and manual width`() {
        let measurement = ContactListMeasurement()
        var inputs = ContactListTableInputs(environment: environment())
        inputs.maxWidthPreference = 800
        inputs.incomingRows = [.room(section: .rooms, room: room(name: "Short"))]
        let short = measurement.contentWidth(inputs: inputs, manualWidth: 300)
        inputs.incomingRows = [.room(section: .rooms, room: room(name: String(repeating: "W", count: 12)))]
        let fitted = measurement.contentWidth(inputs: inputs, manualWidth: 300)
        inputs.isCompact = true
        #expect(measurement.contentWidth(inputs: inputs, manualWidth: 300) == fitted - AvatarView.defaultSize)
        inputs.isCompact = false
        inputs.incomingRows = [.room(section: .rooms, room: room(name: String(repeating: "W", count: 35)))]
        let wide = measurement.contentWidth(inputs: inputs, manualWidth: 300)
        #expect(wide > short)
        inputs.maxWidthPreference = 320
        #expect(measurement.contentWidth(inputs: inputs, manualWidth: 300) <= 320)
        inputs.autoSizeHorizontal = false
        #expect(measurement.contentWidth(inputs: inputs, manualWidth: 407) == 407)
        #expect(measurement.contentWidth(inputs: inputs, manualWidth: 463) == 463)
    }

    @Test
    func `height measurement invalidates for caption width compact rows and row count`() {
        let environment = environment()
        let measurement = ContactListMeasurement()
        var conversation = room()
        var inputs = ContactListTableInputs(environment: environment, incomingRows: [.room(section: .rooms, room: conversation)])
        var measures = 0
        let content: (ContactListRow) -> ContactListCellContent? = { row in
            measures += 1
            return ContactListCellContent(row: row, environment: environment, isCompact: inputs.isCompact, openChat: OpenChatAction { _, _ in }, toggle: { _ in }, showMenu: {})
        }
        let first = measurement.heights(inputs: inputs, contentWidth: 320, maxListHeight: 600, cellContent: content)
        #expect(first.newHeights.count == 1)
        #expect(first.newHeights[0] > 0)
        _ = measurement.heights(inputs: inputs, contentWidth: 320, maxListHeight: 600, cellContent: content)
        #expect(measures == 1)
        conversation.roomSubject = "A second line"
        inputs.incomingRows = [.room(section: .rooms, room: conversation)]
        let caption = measurement.heights(inputs: inputs, contentWidth: 320, maxListHeight: 600, cellContent: content)
        #expect(measures == 2)
        #expect(caption.newHeights[0] >= first.newHeights[0])
        _ = measurement.heights(inputs: inputs, contentWidth: 420, maxListHeight: 600, cellContent: content)
        #expect(measures == 3)
        inputs.isCompact = true
        let compact = measurement.heights(inputs: inputs, contentWidth: 420, maxListHeight: 600, cellContent: content)
        #expect(measures == 4)
        #expect(compact.newHeights[0] < caption.newHeights[0])
        inputs.incomingRows.append(.room(section: .rooms, room: room(name: "Second room")))
        let two = measurement.heights(inputs: inputs, contentWidth: 420, maxListHeight: 600, cellContent: content)
        #expect(measures == 6)
        #expect(two.newHeights.count == 2)
    }

    @Test
    func `a compact room row is as tall with an unread badge as without`() {
        let environment = environment()
        let height = { (unreadCount: Int) -> CGFloat in
            var conversation = room()
            conversation.unreadCount = unreadCount
            let inputs = ContactListTableInputs(environment: environment, incomingRows: [.room(section: .rooms, room: conversation)], isCompact: true)
            return ContactListMeasurement().heights(inputs: inputs, contentWidth: 320, maxListHeight: 600) { row in
                ContactListCellContent(row: row, environment: environment, isCompact: true, openChat: OpenChatAction { _, _ in }, toggle: { _ in }, showMenu: {})
            }.newHeights[0]
        }

        #expect(height(3) == height(0))
    }

    @Test
    func `a mark beside a name widens the fitted width`() {
        let measurement = ContactListMeasurement()
        var inputs = ContactListTableInputs(environment: environment())
        inputs.maxWidthPreference = 800
        var conversation = room(name: String(repeating: "W", count: 20))
        inputs.incomingRows = [.room(section: .rooms, room: conversation)]
        let unmarked = measurement.contentWidth(inputs: inputs, manualWidth: 300)

        conversation.isMuted = true
        inputs.incomingRows = [.room(section: .rooms, room: conversation)]

        #expect(measurement.contentWidth(inputs: inputs, manualWidth: 300) == unmarked + ConversationMarks.markWidth)
    }

    @Test(arguments: [false, true])
    func `a muted room row is as tall as an unmuted one`(isCompact: Bool) {
        let environment = environment()
        let height = { (isMuted: Bool) -> CGFloat in
            var conversation = room()
            conversation.roomSubject = "Subject"
            conversation.isMuted = isMuted
            let inputs = ContactListTableInputs(environment: environment, incomingRows: [.room(section: .rooms, room: conversation)], isCompact: isCompact)
            return ContactListMeasurement().heights(inputs: inputs, contentWidth: 320, maxListHeight: 600) { row in
                ContactListCellContent(row: row, environment: environment, isCompact: isCompact, openChat: OpenChatAction { _, _ in }, toggle: { _ in }, showMenu: {})
            }.newHeights[0]
        }

        #expect(height(true) == height(false))
    }

    private func builder() -> ContactListMenuBuilder {
        ContactListMenuBuilder(
            openChat: OpenChatAction { _, _ in }, openWindow: nil, transcriptScope: nil, presentSheet: { _ in }, requestRemoval: { _ in },
            requestRoomRemoval: { _ in }, runRoomAction: { _, _, _ in }, target: NSView(), action: Selector(("unused:"))
        )
    }

    @Test
    func `a contact never chatted with is offered Pin and Mute`() throws {
        let contact = try Contact(id: UUID(), accountID: UUID(), jid: #require(BareJID(localPart: "peer", domainPart: "example.com")), subscription: .both, groups: [], isBlocked: false, createdAt: Date())

        let menu = try #require(builder().menu(for: .contact(section: .group("Friends"), contact: contact, conversationID: nil), pinnedMove: nil, environment: environment()))

        let identifiers = menu.items.compactMap { $0.accessibilityIdentifier() }
        #expect(identifiers.contains("contact-context-pin"))
        #expect(identifiers.contains("contact-context-mute"))
        #expect(menu.items.first { $0.accessibilityIdentifier() == "contact-context-pin" }?.title == "Pin")
    }

    @Test(arguments: [(false, false), (true, false), (false, true), (true, true)])
    func `Move Up and Move Down show exactly where the row has a neighbor`(hasPrevious: Bool, hasNext: Bool) throws {
        let conversation = room()
        let previous = hasPrevious ? UUID() : nil
        let next = hasNext ? UUID() : nil
        let move = PinnedMove(conversationID: conversation.id, visibleOrder: [previous, conversation.id, next].compactMap(\.self))

        let menu = try #require(builder().menu(for: .room(section: .pinned, room: conversation), pinnedMove: move, environment: environment()))

        let identifiers = Set(menu.items.compactMap { $0.accessibilityIdentifier() })
        #expect(identifiers.contains("room-context-move-up") == hasPrevious)
        #expect(identifiers.contains("room-context-move-down") == hasNext)
    }

    @Test
    func `menu actions preserve row identity across a reorder and retain accessibility identifiers`() throws {
        let environment = environment()
        let target = NSView()
        var opened: ConversationKey?
        var sheet: ContactListRowSheet?
        let builder = ContactListMenuBuilder(
            openChat: OpenChatAction { jid, accountID in opened = ConversationKey(accountID: accountID, jid: jid) },
            openWindow: nil, transcriptScope: nil, presentSheet: { sheet = $0 }, requestRemoval: { _ in }, requestRoomRemoval: { _ in },
            runRoomAction: { _, _, _ in }, target: target, action: Selector(("unused:"))
        )
        let selectedRoom = room()
        var rows: [ContactListRow] = [.room(section: .rooms, room: selectedRoom), .room(section: .rooms, room: room(name: "Other"))]
        let menu = try #require(builder.menu(for: rows[0], pinnedMove: nil, environment: environment))
        rows.reverse()
        try #require(menu.items.first?.representedObject as? MenuCommand).run()
        #expect(opened == ConversationKey(accountID: selectedRoom.accountID, jid: selectedRoom.jid.description))
        try #require(menu.items.first { $0.title == "Invite User…" }?.representedObject as? MenuCommand).run()
        if case let .invite(conversation) = sheet {
            #expect(conversation.id == selectedRoom.id)
        } else {
            Issue.record("Expected an invitation for the selected room")
        }
        let contact = try Contact(id: UUID(), accountID: UUID(), jid: #require(BareJID(localPart: "peer", domainPart: "example.com")), name: nil, subscription: .both, groups: [], isBlocked: false, createdAt: Date())
        let contactMenu = try #require(builder.menu(for: .contact(section: .group("Friends"), contact: contact, conversationID: nil), pinnedMove: nil, environment: environment))
        #expect(contactMenu.items.first { $0.title == "Get Info" }?.accessibilityIdentifier() == "contact-context-get-info")
        #expect(contactMenu.items.first { $0.title == "History" }?.accessibilityIdentifier() == "contact-context-history")
        #expect(contactMenu.items.allSatisfy { $0.isSeparatorItem || $0.target === target })
    }

    @Test
    func `a room's menu offers no leave, join or removal while its account is offline`() throws {
        let builder = ContactListMenuBuilder(
            openChat: OpenChatAction { _, _ in }, openWindow: nil, transcriptScope: nil, presentSheet: { _ in }, requestRemoval: { _ in },
            requestRoomRemoval: { _ in }, runRoomAction: { _, _, _ in }, target: NSView(), action: Selector(("unused:"))
        )

        let menu = try #require(builder.menu(for: .room(section: .rooms, room: room()), pinnedMove: nil, environment: environment()))

        let identifiers = Set(menu.items.compactMap { $0.accessibilityIdentifier() })
        #expect(identifiers.isDisjoint(with: ["room-leave-menu-item", "room-join-menu-item", "room-remove-menu-item"]))
        #expect(menu.items.last?.isSeparatorItem == false)
    }

    @Test
    func `a connected room's menu offers Leave Room while joined, Join once left, and neither while its join waits`() async throws {
        let room = "room@conference.example.com"
        let transport = MockTransport()
        let fixture = try await ChatWindowFixture.make(
            jidString: room, type: .groupchat, clientFactory: MockXMPPClientFactory(transport: transport, modules: [MUCModule()])
        )
        let session = MockServerSession(transport: transport)
        try await session.connect(fixture.environment, accountID: fixture.accountID)
        let environment = fixture.environment
        let accountID = fixture.accountID
        try await eventually { environment.bookmarksService.isBookmarkListSettled(accountID: accountID) }
        let conversation = try #require(environment.chatService.openConversations.first { $0.id == fixture.conversationID })
        let builder = ContactListMenuBuilder(
            openChat: OpenChatAction { _, _ in }, openWindow: nil, transcriptScope: nil, presentSheet: { _ in }, requestRemoval: { _ in },
            requestRoomRemoval: { _ in }, runRoomAction: { _, _, _ in }, target: NSView(), action: Selector(("unused:"))
        )
        let membershipIdentifiers: Set = ["room-leave-menu-item", "room-join-menu-item", "room-remove-menu-item"]
        func offered() throws -> Set<String> {
            let menu = try #require(builder.menu(for: .room(section: .rooms, room: conversation), pinnedMove: nil, environment: environment))
            return Set(menu.items.compactMap { $0.accessibilityIdentifier() }).intersection(membershipIdentifiers)
        }
        #expect(try offered() == ["room-join-menu-item", "room-remove-menu-item"])

        await transport.answerDiscoInfo(of: room)
        try await environment.chatService.joinRoom(jidString: room, nickname: "nick", accountID: accountID)
        _ = try await session.next("to=\"\(room)/nick\"")
        #expect(try offered().isEmpty)

        await transport.simulateReceive(
            "<presence from='\(room)/nick'><x xmlns='http://jabber.org/protocol/muc#user'>"
                + "<item affiliation='member' role='participant'/><status code='110'/></x></presence>"
        )
        try await eventually { (try? offered()) == ["room-leave-menu-item", "room-remove-menu-item"] }

        try await environment.chatService.leaveRoom(jid: #require(BareJID.parse(room)), accountID: accountID)
        #expect(try offered() == ["room-join-menu-item", "room-remove-menu-item"])
    }
}
