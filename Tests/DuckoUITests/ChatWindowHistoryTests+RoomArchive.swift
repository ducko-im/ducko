import AppKit
import DuckoTestSupport
import DuckoXMPP
import SwiftUI
import Testing
@testable import DuckoCore
@testable import DuckoUI

// MARK: - A room's archive around the join

extension ChatWindowHistoryTests {
    static let room = "room@conference.example.com"
    private static let refusalText = "You must be joined to access the message archive"

    /// A loaded tab of a room the user has not joined, with one stored message.
    private static func roomTab(featureSource: FixedFeatureSource = .archiving()) async throws -> (ChatWindowFixture, MockServerSession) {
        let (fixture, server) = try await connected(jidString: room, type: .groupchat, featureSource: featureSource)
        await fixture.transcripts.addMessage(message(fixture, at: 0))
        await fixture.windowState.load()
        return (fixture, server)
    }

    /// Joins the room and has it confirm the join. Returns once the tab shows the room as joined.
    static func joinRoom(_ fixture: ChatWindowFixture, _ server: MockServerSession, occupantID: String? = nil) async throws {
        await server.transport.answerDiscoInfo(of: room)
        try await fixture.environment.chatService.joinRoom(jidString: room, nickname: "alice", accountID: fixture.accountID)
        let ownOccupantID = occupantID.map { "<occupant-id xmlns='urn:xmpp:occupant-id:0' id='\($0)'/>" } ?? ""
        await server.transport.simulateReceive(
            "<presence from='\(room)/alice'>\(ownOccupantID)<x xmlns='http://jabber.org/protocol/muc#user'>"
                + "<item affiliation='member' role='participant'/><status code='110'/></x></presence>"
        )
        try await eventually { fixture.windowState.roomMembership == .joined }
    }

    private static func leaveRoom(_ fixture: ChatWindowFixture, _ server: MockServerSession) async throws {
        await server.transport.simulateReceive(
            "<presence from='\(room)/alice' type='unavailable'><x xmlns='http://jabber.org/protocol/muc#user'>"
                + "<item affiliation='member' role='none'/><status code='110'/></x></presence>"
        )
        try await eventually { fixture.windowState.roomMembership == .notJoined }
    }

    /// Refuses the next query for an older page, as a room does that lets only its occupants read.
    private static func refuseArchiveQuery(_ server: MockServerSession, from archive: String = room) async throws {
        try await server.reply(
            to: nextPageQuery(server), from: archive, type: "error",
            contents: "<error type='auth'><forbidden xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/>"
                + "<text xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'>\(refusalText)</text></error>"
        )
    }

    static func pageQueryCount(_ server: MockServerSession) async -> Int {
        await server.transport.sentBytes.count { String(decoding: $0, as: UTF8.self).contains("var=\"end\"") }
    }

    private static func loadRefusedPage(_ fixture: ChatWindowFixture, _ server: MockServerSession) async throws {
        let paging = Task { await fixture.windowState.loadOlderMessages() }
        try await refuseArchiveQuery(server)
        await paging.value
    }

    @Test func `a page refused before the join shows no error and is not asked for again until then, while stored pages load`() async throws {
        let (fixture, server) = try await Self.roomTab()
        let windowState = fixture.windowState
        let list = Self.scrolledUpList(fixture)

        try await Self.loadRefusedPage(fixture, server)
        #expect(windowState.lastLoadHistoryError == nil)
        #expect(!windowState.hasReachedEnd)
        #expect(!windowState.isLoadingOlder)
        #expect(!windowState.canLoadAwaitedOlderPage)

        // A row change asks for a page while the list may still be scrolling.
        list.isAtRest = false
        // Bounded: a load that asked the room again would wait for an answer that never comes.
        try #require(try await boundedOutcome { await windowState.loadOlderMessages() } != nil)
        #expect(!windowState.isLoadingOlder)
        list.comeToRest()

        let older = Self.message(fixture, at: -10, body: "older")
        await fixture.transcripts.addMessage(older)
        await windowState.loadOlderMessages()
        #expect(windowState.messages.first?.id == older.id)
        try #require(try await boundedOutcome { await windowState.loadOlderMessages() } != nil)
        #expect(await Self.pageQueryCount(server) == 1)

        try await Self.joinRoom(fixture, server)
        #expect(windowState.canLoadAwaitedOlderPage)
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
    }

    @Test func `a joined room's refusal shows, and the next scroll asks again`() async throws {
        let (fixture, server) = try await Self.roomTab()
        let windowState = fixture.windowState
        _ = Self.scrolledUpList(fixture)
        try await Self.loadRefusedPage(fixture, server)
        try await Self.joinRoom(fixture, server)

        try await Self.loadRefusedPage(fixture, server)
        #expect(windowState.lastLoadHistoryError?.contains(Self.refusalText) == true)
        #expect(!windowState.hasReachedEnd)
        // Otherwise the list would ask again by itself, without end.
        #expect(!windowState.canLoadAwaitedOlderPage)

        let paging = Task { await windowState.loadOlderMessages() }
        _ = try await Self.answerArchiveQuery(server, with: [], room: Self.room)
        await paging.value
        #expect(windowState.hasReachedEnd)
        #expect(windowState.lastLoadHistoryError == nil)
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
    }

    @Test func `a contact's chat shows that the account's archive refused`() async throws {
        let (fixture, server) = try await Self.connected()
        await fixture.transcripts.addMessage(Self.message(fixture, at: 0))
        await fixture.windowState.load()

        let paging = Task { await fixture.windowState.loadOlderMessages() }
        try await Self.refuseArchiveQuery(server, from: "alice@example.com")
        await paging.value

        #expect(fixture.windowState.lastLoadHistoryError?.contains(Self.refusalText) == true)
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
    }

    @Test func `a join that completes while the room refuses the page lets the page load`() async throws {
        let (fixture, server) = try await Self.roomTab()
        _ = Self.scrolledUpList(fixture)
        let paging = Task { await fixture.windowState.loadOlderMessages() }
        try await eventually { await Self.pageQueryCount(server) == 1 }

        try await Self.joinRoom(fixture, server)
        try await Self.refuseArchiveQuery(server)
        await paging.value

        #expect(fixture.windowState.canLoadAwaitedOlderPage)
        #expect(fixture.windowState.lastLoadHistoryError == nil)
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
    }

    /// The room sends its recent history with the join, which stores what the archive then answers.
    @Test func `a page whose entries the join's history stored first shows, and does not end the history`() async throws {
        let (fixture, server) = try await Self.roomTab()
        let windowState = fixture.windowState
        _ = Self.scrolledUpList(fixture)

        let paging = Task { await windowState.loadOlderMessages() }
        try await eventually { await Self.pageQueryCount(server) == 1 }
        var older = Self.message(fixture, at: -60, body: "older")
        older.serverID = "arch-older-0"
        await fixture.transcripts.addMessage(older)
        _ = try await Self.answerArchiveQuery(server, with: [("older", Self.stamp(-60))], room: Self.room)
        await paging.value

        #expect(windowState.messages.map(\.body) == ["older", "text"])
        #expect(!windowState.hasReachedEnd)
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
    }

    /// The join's history waits for the room's catch-up, so the chat shows no gap.
    @Test func `a page whose entries wait for the room's catch-up shows once that ends, and does not end the history`() async throws {
        let (fixture, server) = try await Self.roomTab()
        let (windowState, chatService) = (fixture.windowState, fixture.environment.chatService)
        _ = Self.scrolledUpList(fixture)
        try await Self.joinRoom(fixture, server)
        let paging = Task { await windowState.loadOlderMessages() }
        try await eventually { await Self.pageQueryCount(server) == 1 }

        await server.transport.simulateReceive(
            "<message from='\(Self.room)/bob' to='alice@example.com' type='groupchat' id='older'><body>older</body>"
                + "<delay xmlns='urn:xmpp:delay' from='\(Self.room)' stamp='\(Self.stamp(-60))'/>"
                + "<stanza-id xmlns='urn:xmpp:sid:0' by='\(Self.room)' id='arch-older-0'/></message>"
        )
        try await eventually { await fixture.transcripts.messages.contains { $0.body == "older" } }
        try #require(chatService.messagesWaitingForCatchUp(in: fixture.conversationID).count == 1)
        _ = try await Self.answerArchiveQuery(server, with: [("older", Self.stamp(-60))], room: Self.room)
        await leaveTimeForUnwantedWork()
        #expect(windowState.messages.map(\.body) == ["text"])
        #expect(!windowState.hasReachedEnd)

        let catchUp = Task { await chatService.syncRecentHistory(accountID: fixture.accountID) }
        for archive in [nil, Self.room] {
            try await server.reply(to: server.next("urn:xmpp:mam:2"), from: archive, contents: "<fin xmlns='urn:xmpp:mam:2' complete='true'/>")
        }
        await catchUp.value
        try #require(try await boundedOutcome { await paging.value } != nil)

        #expect(windowState.messages.map(\.body) == ["older", "text"])
        #expect(!windowState.hasReachedEnd)
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
    }

    @Test func `a room that lets others read its archive pages without a join`() async throws {
        let (fixture, server) = try await Self.roomTab()
        _ = Self.scrolledUpList(fixture)

        let paging = Task { await fixture.windowState.loadOlderMessages() }
        _ = try await Self.answerArchiveQuery(server, with: [("fromserver", Self.stamp(-60))], room: Self.room)
        await paging.value

        #expect(fixture.windowState.roomMembership == .notJoined)
        #expect(fixture.windowState.messages.map(\.body) == ["fromserver", "text"])
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
    }

    @Test func `a joined room whose features were not told once pages on the next scroll`() async throws {
        let (fixture, server) = try await Self.roomTab(featureSource: FixedFeatureSource())
        let windowState = fixture.windowState
        _ = Self.scrolledUpList(fixture)
        try await Self.joinRoom(fixture, server)

        await windowState.loadOlderMessages()
        #expect(windowState.lastLoadHistoryError == nil)
        #expect(!windowState.hasReachedEnd)
        // Otherwise the list would ask again by itself, without end.
        #expect(!windowState.canLoadAwaitedOlderPage)

        fixture.environment.chatService.featureSource = FixedFeatureSource.archiving()
        let paging = Task { await windowState.loadOlderMessages() }
        _ = try await Self.answerArchiveQuery(server, with: [], room: Self.room)
        await paging.value
        #expect(windowState.hasReachedEnd)
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
    }

    /// The rows stay as they are until the page, since the list also asks when they change.
    @Test func `the chat's list asks a room that refused a page again after each join`() async throws {
        let (fixture, server) = try await Self.roomTab()
        let windowState = fixture.windowState
        let window = showInWindow(MessageListView(windowState: windowState).environment(fixture.environment))
        defer { window.close() }
        let listAsks = { (count: Int) in
            try await eventually {
                window.layoutIfNeeded()
                return await Self.pageQueryCount(server) == count
            }
        }

        // The one message is shorter than the window, so the list asks at once.
        try await listAsks(1)
        try await Self.refuseArchiveQuery(server)
        try await eventually { !windowState.isLoadingOlder }

        try await Self.joinRoom(fixture, server)
        try await listAsks(2)
        try await Self.refuseArchiveQuery(server)
        try await eventually { windowState.lastLoadHistoryError != nil }

        try await Self.leaveRoom(fixture, server)
        // As a scroll to the top does.
        try await Self.loadRefusedPage(fixture, server)
        #expect(await Self.pageQueryCount(server) == 3)
        #expect(windowState.lastLoadHistoryError == nil)
        #expect(windowState.messages.map(\.body) == ["text"])

        try await Self.joinRoom(fixture, server)
        try await listAsks(4)
        _ = try await Self.answerArchiveQuery(server, with: [("fromserver", Self.stamp(-60))], room: Self.room)
        try await eventually {
            window.layoutIfNeeded()
            return windowState.messages.map(\.body) == ["fromserver", "text"]
        }
        #expect(windowState.lastLoadHistoryError == nil)
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
    }
}
