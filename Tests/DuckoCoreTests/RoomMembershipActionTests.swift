import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let room = BareJID(localPart: "room", domainPart: "conference.example.com")!
private let otherRoom = BareJID(localPart: "other", domainPart: "conference.example.com")!

/// The room's answer, listing no features, to the disco#info request `request`.
private func roomFeatures(of room: BareJID, answering request: String) -> String {
    "<iq type='result' id='\(extractIQID(from: request) ?? "")' from='\(room)'><query xmlns='\(XMPPNamespaces.discoInfo)'/></iq>"
}

@MainActor
struct RoomMembershipActionTests {
    @Test
    func `Leave turns the bookmark's auto-join off and stops the room rejoining on connect`() async throws {
        let harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: true)])
        await harness.addRoom(room, rejoinsOnConnect: true)
        try await harness.connect()
        try await harness.completeJoin(of: room)
        try await harness.awaitSettled()

        let outcome = try await harness.environment.leaveRoom(room, accountID: harness.accountID)

        #expect(outcome.bookmarkError == nil)
        #expect(harness.serverAutojoin(room) == false)
        #expect(try await harness.storedRoom(room)?.rejoinsOnConnect == false)
        #expect(harness.membership(of: room) == .notJoined)
        await harness.close()
    }

    @Test
    func `Join turns the bookmark's auto-join on and makes the room rejoin on connect`() async throws {
        let harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID

        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        try await harness.completeJoin(of: room)
        let outcome = try await join.value

        #expect(outcome.bookmarkError == nil)
        #expect(harness.serverAutojoin(room) == true)
        #expect(try await harness.storedRoom(room)?.rejoinsOnConnect == true)
        await harness.close()
    }

    @Test
    func `A Join waits until the account's bookmark list has settled, then joins`() async throws {
        var script = ScriptedBookmarkServer.Script(ownInfo: privatePEPInfo)
        script.answersListFetch = false
        let harness = await ActionHarness(script: script)
        let environment = harness.environment
        let accountID = harness.accountID
        let transport = harness.transports[0]
        await transport.blockSends { $0.hasPrefix("<presence") && !$0.contains("to=") }
        // The connect returns only once initial presence is out.
        let connection = Task { try await harness.connect() }

        // Initial presence is held, so the first bookmark fetch has not started.
        await transport.waitForBlockedSend()
        try await eventually { harness.membership(of: room) != nil }
        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        await transport.releaseBlockedSends()
        try await connection.value
        // The fetch is held.
        let fetch = try await sentStanza(on: transport, containing: XMPPNamespaces.bookmarks2)
        #expect(await harness.joins(of: room, on: transport) == 0)

        let id = try #require(extractIQID(from: fetch))
        await transport.simulateReceive("""
        <iq type='result' id='\(id)'>\
        <pubsub xmlns='http://jabber.org/protocol/pubsub'><items node='urn:xmpp:bookmarks:1'>\(bookmarkItem(room, autojoin: false))</items></pubsub>\
        </iq>
        """)
        try await harness.completeJoin(of: room)
        _ = try await join.value

        #expect(harness.serverAutojoin(room) == true)
        await harness.close()
    }

    @Test
    func `A requested disconnect ends a room action's wait for the bookmark list`() async throws {
        var script = ScriptedBookmarkServer.Script(ownInfo: privatePEPInfo)
        script.answersListFetch = false
        let harness = await ActionHarness(script: script)
        try await harness.connect()
        _ = try await sentStanza(on: harness.transport, containing: XMPPNamespaces.bookmarks2)
        let environment = harness.environment
        let accountID = harness.accountID
        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID, timeout: .seconds(30)) }
        // Let the join start waiting.
        for _ in 0 ..< 10 {
            await Task.yield()
        }

        await environment.accountService.disconnect(accountID: accountID)

        let outcome = try #require(try await boundedOutcome { _ = try await join.value })
        guard case let .failure(error) = outcome, case .notConnected? = error as? ChatService.ChatServiceError else {
            Issue.record("Expected the join to fail with notConnected, got \(outcome)")
            return
        }
        await harness.close()
    }

    @Test
    func `Join enters under the room's stored nickname`() async throws {
        let harness = await ActionHarness()
        await harness.addRoom(room, rejoinsOnConnect: false, nickname: "Alice in Rooms")
        try await harness.connect()
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID

        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }

        _ = try await sentStanza(on: harness.transport) { $0.hasPrefix("<presence") && $0.contains("to=\"\(room)/Alice in Rooms\"") }
        await harness.close()
        _ = await join.result
    }

    @Test
    func `A room action whose bookmark list does not settle in time throws roomBusy and changes nothing`() async throws {
        var script = ScriptedBookmarkServer.Script(ownInfo: privatePEPInfo)
        script.answersListFetch = false
        let harness = await ActionHarness(script: script)
        try await harness.connect()
        _ = try await sentStanza(on: harness.transport, containing: XMPPNamespaces.bookmarks2)
        let environment = harness.environment
        let accountID = harness.accountID

        await expectRoomBusy { _ = try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID, timeout: .milliseconds(100)) }

        #expect(await harness.joins(of: room, on: harness.transport) == 0)
        #expect(try await harness.storedRoom(room) == nil)
        await harness.close()
    }

    @Test
    func `A Leave's bookmark update waits for the Join's, and a late notification of the Join's does not join the room again`() async throws {
        var script = ScriptedBookmarkServer.Script(ownInfo: privatePEPInfo)
        script.publishAnswer = .none
        let harness = await ActionHarness(script: script, bookmarks: [bookmarkItem(room, autojoin: false)], connections: 2)
        try await harness.connect()
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID
        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        try await harness.completeJoin(of: room)
        let joinPublish = try await sentStanza(on: harness.transport, containing: "<publish ")

        // The Leave leaves at once. Its bookmark update goes out only once the Join's is answered.
        let leave = Task { try await environment.leaveRoom(room, accountID: accountID) }
        try await eventually { harness.membership(of: room) == .notJoined }
        #expect(await harness.publishes(on: harness.transport) == 1)
        // The Join's notification arrives while both updates are on their way. It waits for them, then the server's copy
        // decides.
        let joinsAfterLeave = await harness.joins(of: room, on: harness.transport)
        try await eventually { harness.queuedBookmarkOperations(room) == 2 }
        let earlyNotification = Task { try await harness.deliverBookmarkPush(room, autojoin: true) }
        try await eventually { harness.queuedBookmarkOperations(room) == 3 }
        try await harness.transport.simulateReceive("<iq type='result' id='\(#require(extractIQID(from: joinPublish)))'/>")
        let leavePublish = try await sentStanza(on: harness.transport) { $0.contains("<publish ") && $0 != joinPublish }
        try await harness.transport.simulateReceive("<iq type='result' id='\(#require(extractIQID(from: leavePublish)))'/>")
        _ = try await join.value
        _ = try await leave.value
        try await earlyNotification.value
        #expect(harness.serverAutojoin(room) == false)
        #expect(await harness.joins(of: room, on: harness.transport) == joinsAfterLeave)

        // The same notification arriving after both is read back too, so the room stays left.
        try await harness.deliverBookmarkPush(room, autojoin: true)
        #expect(await harness.joins(of: room, on: harness.transport) == joinsAfterLeave)
        #expect(harness.membership(of: room) == .notJoined)
        await harness.environment.accountService.disconnect(accountID: accountID)
        try await harness.connect()
        try await harness.awaitSignInPass()
        #expect(await harness.joins(of: room, on: harness.transports[1]) == 0)
        await harness.close()
    }

    /// With a stored nickname other than the one joined under, the held write is the room's answer being stored, before
    /// the Join decides on the rejoin. With the same one, it is the Join storing the room's rejoin itself.
    @Test(arguments: ["earlier", "alice"])
    func `A Leave made while a Join still stores the room's answer stands, on the server's bookmark and on the next sign-in`(storedNickname: String) async throws {
        let harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: false)], connections: 2)
        try await harness.connect()
        try await harness.awaitSettled()
        await harness.addRoom(room, rejoinsOnConnect: false, nickname: storedNickname)
        let environment = harness.environment
        let accountID = harness.accountID
        let join = Task { try await environment.joinRoom(room, nickname: "alice", password: nil, accountID: accountID) }
        _ = try await sentStanza(on: harness.transport, matching: isJoin(of: room))

        // The room's answer marks the room joined, so Leave is offered, while the Join still stores what follows from it.
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await harness.store.installConversationWriteGate(entered: entered, release: release)
        await harness.transport.simulateReceive(selfPresence(in: room))
        await entered.wait()
        #expect(harness.membership(of: room) == .joined)
        _ = try await environment.leaveRoom(room, accountID: accountID)
        await release.signal()
        _ = try await join.value

        #expect(harness.membership(of: room) == .notJoined)
        #expect(harness.serverAutojoin(room) == false)
        #expect(try await harness.storedRoom(room)?.rejoinsOnConnect == false)
        await harness.environment.accountService.disconnect(accountID: accountID)
        try await harness.connect()
        try await harness.awaitSignInPass()
        #expect(await harness.joins(of: room, on: harness.transports[1]) == 0)
        await harness.close()
    }

    @Test
    func `After a Leave turned auto-join off without a fetched list, another device turning it back on joins the room`() async throws {
        var script = ScriptedBookmarkServer.Script(ownInfo: privatePEPInfo)
        script.listFetchCondition = "internal-server-error"
        let harness = await ActionHarness(script: script, bookmarks: [bookmarkItem(room, autojoin: true)])
        try await harness.connect()
        try await harness.awaitSettled()
        _ = try await harness.environment.leaveRoom(room, accountID: harness.accountID)
        #expect(harness.serverAutojoin(room) == false)
        let joinsBefore = await harness.joins(of: room, on: harness.transport)

        harness.server.store(bookmarkItem(room, autojoin: true))
        try await harness.deliverBookmarkPush(room, autojoin: true)

        #expect(await harness.joins(of: room, on: harness.transport) == joinsBefore + 1)
        await harness.close()
    }

    @Test
    func `After a bookmark update whose outcome is unknown, a Leave turns auto-join off though the kept bookmark already reads it off`() async throws {
        var script = ScriptedBookmarkServer.Script(ownInfo: privatePEPInfo)
        script.publishAnswer = .errorAfterApplying
        let harness = await ActionHarness(script: script, bookmarks: [bookmarkItem(room, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID
        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        try await harness.completeJoin(of: room)
        #expect(try await join.value.bookmarkError != nil)
        #expect(harness.serverAutojoin(room) == true)
        #expect(environment.bookmarksService.bookmarks(accountID: accountID).first?.autojoin == false)

        _ = try await environment.leaveRoom(room, accountID: accountID)

        #expect(harness.serverAutojoin(room) == false)
        await harness.close()
    }

    @Test
    func `Join takes no password from another room's bookmark that the server answers with`() async throws {
        var script = ScriptedBookmarkServer.Script(ownInfo: privatePEPInfo)
        script.listFetchCondition = "internal-server-error"
        // The scripted server answers an item request with every item it holds, here only the other room's.
        let harness = await ActionHarness(script: script, bookmarks: [bookmarkItem(otherRoom, autojoin: false, password: "other-secret")])
        try await harness.connect()
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID

        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        let presence = try await sentStanza(on: harness.transport, matching: isJoin(of: room))
        try await harness.completeJoin(of: room)
        _ = try await join.value

        #expect(!presence.contains("other-secret"))
        await harness.close()
    }

    @Test
    func `Auto-joins start together, so a room slow to answer holds up none of the others`() async throws {
        let harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: true), bookmarkItem(otherRoom, autojoin: true)], answeringDiscoOf: [])
        try await harness.connect()
        let transport = harness.transport

        // Neither room answers its features, so a join waiting for one room's answer would hold up the other's for its timeout.
        let both = try await boundedOutcome(timeout: .seconds(1)) {
            for joined in [room, otherRoom] {
                _ = try await sentStanza(on: transport) { $0.contains(XMPPNamespaces.discoInfo) && $0.contains("to=\"\(joined)\"") }
            }
        }
        #expect(both != nil)
        await harness.close()
    }

    @Test(arguments: [true, false])
    func `Join uses the bookmark's password, kept or fetched from the server`(listFetched: Bool) async throws {
        var script = ScriptedBookmarkServer.Script(ownInfo: privatePEPInfo)
        script.listFetchCondition = listFetched ? nil : "internal-server-error"
        let harness = await ActionHarness(script: script, bookmarks: [bookmarkItem(room, autojoin: false, password: "secret")])
        try await harness.connect()
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID

        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        let presence = try await sentStanza(on: harness.transport, matching: isJoin(of: room))
        try await harness.completeJoin(of: room)
        _ = try await join.value

        #expect(presence.contains("<password>secret</password>"))
        await harness.close()
    }

    @Test
    func `A failed bookmark update after a confirmed join is reported with the room joined`() async throws {
        var script = ScriptedBookmarkServer.Script(ownInfo: privatePEPInfo)
        script.publishAnswer = .error
        let harness = await ActionHarness(script: script, bookmarks: [bookmarkItem(room, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID

        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        try await harness.completeJoin(of: room)
        let outcome = try await join.value

        #expect(outcome.bookmarkError != nil)
        #expect(harness.membership(of: room) == .joined)
        #expect(try await harness.storedRoom(room)?.rejoinsOnConnect == true)
        await harness.close()
    }

    @Test
    func `Remove with Keep History hides the row though its bookmark update fails`() async throws {
        var script = ScriptedBookmarkServer.Script(ownInfo: privatePEPInfo)
        script.publishAnswer = .error
        let harness = await ActionHarness(script: script, bookmarks: [bookmarkItem(room, autojoin: true)])
        await harness.addRoom(room, rejoinsOnConnect: true)
        try await harness.connect()
        try await harness.completeJoin(of: room)
        try await harness.awaitSettled()

        let outcome = try await harness.environment.removeRoomFromList(room, accountID: harness.accountID, includeHistory: false)

        #expect(outcome.bookmarkError != nil)
        let stored = try #require(try await harness.storedRoom(room))
        #expect(!stored.isListed)
        #expect(!stored.rejoinsOnConnect)
        #expect(harness.membership(of: room) == .notJoined)
        _ = try await sentStanza(on: harness.transport) { $0.contains("to=\"\(room)/alice\"") && $0.contains("type=\"unavailable\"") }
        await harness.close()
    }

    @Test
    func `Remove with Keep History of a room the user was kicked from keeps a fresh connect from joining it`() async throws {
        let harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: true)], connections: 2)
        await harness.addRoom(room, rejoinsOnConnect: true)
        try await harness.connect()
        try await harness.completeJoin(of: room)
        try await harness.awaitSettled()
        await harness.transport.simulateReceive(selfPresence(in: room, statusCodes: [110, 307], type: "unavailable"))
        try await eventually { if case .removed = harness.membership(of: room) { true } else { false } }

        _ = try await harness.environment.removeRoomFromList(room, accountID: harness.accountID, includeHistory: false)

        let stored = try #require(try await harness.storedRoom(room))
        #expect(!stored.isListed)
        #expect(!stored.rejoinsOnConnect)
        #expect(harness.serverAutojoin(room) == false)
        await harness.environment.accountService.disconnect(accountID: harness.accountID)
        try await harness.connect()
        try await harness.awaitSignInPass()
        #expect(await harness.joins(of: room, on: harness.transports[1]) == 0)
        await harness.close()
    }

    @Test
    func `A Remove made while the rejoin loop waits on another room's join keeps the removed room from being joined`() async throws {
        let harness = await ActionHarness(answeringDiscoOf: [room])
        await harness.addRoom(otherRoom, rejoinsOnConnect: true)
        await harness.addRoom(room, rejoinsOnConnect: true)
        try await harness.connect()
        // The other room's join waits for its features, which are held.
        let disco = try await sentStanza(on: harness.transport) { $0.contains(XMPPNamespaces.discoInfo) && $0.contains("to=\"\(otherRoom)\"") }
        try await harness.awaitSettled()

        _ = try await harness.environment.removeRoomFromList(room, accountID: harness.accountID, includeHistory: false)
        await harness.transport.simulateReceive(roomFeatures(of: otherRoom, answering: disco))
        try await harness.awaitSignInPass()

        #expect(await harness.joins(of: otherRoom, on: harness.transport) == 1)
        #expect(await harness.joins(of: room, on: harness.transport) == 0)
        await harness.close()
    }

    @Test
    func `Offline, room actions throw notConnected and change nothing`() async throws {
        let harness = await ActionHarness()
        await harness.addRoom(room, rejoinsOnConnect: true)
        let environment = harness.environment
        let accountID = harness.accountID

        await expectNotConnected { _ = try await environment.leaveRoom(room, accountID: accountID) }
        await expectNotConnected { _ = try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        await expectNotConnected { _ = try await environment.removeRoomFromList(room, accountID: accountID, includeHistory: false) }
        await expectNotConnected { _ = try await environment.destroyRoom(room, reason: nil, accountID: accountID, includeHistory: true) }

        let stored = try #require(try await harness.storedRoom(room))
        #expect(stored.rejoinsOnConnect)
        #expect(stored.isListed)
        await harness.close()
    }

    @Test
    func `While the room's join is in flight, room actions throw roomBusy and change nothing`() async throws {
        let harness = await ActionHarness()
        await harness.addRoom(room, rejoinsOnConnect: true)
        try await harness.connect()
        // The sign-in pass rejoins the remembered room, which never answers.
        _ = try await sentStanza(on: harness.transport, matching: isJoin(of: room))
        try await harness.awaitSettled()
        try #require(harness.membership(of: room) == .joining)
        let environment = harness.environment
        let accountID = harness.accountID

        await expectRoomBusy { _ = try await environment.leaveRoom(room, accountID: accountID) }
        await expectRoomBusy { _ = try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        await expectRoomBusy { _ = try await environment.removeRoomFromList(room, accountID: accountID, includeHistory: true) }
        await expectRoomBusy { _ = try await environment.destroyRoom(room, reason: nil, accountID: accountID, includeHistory: true) }

        let stored = try #require(try await harness.storedRoom(room))
        #expect(stored.rejoinsOnConnect)
        #expect(stored.isListed)
        await harness.close()
    }

    @Test
    func `A destroyed room reads destroyed again after a join the room refused`() async throws {
        let harness = await ActionHarness()
        let destruction = RoomDestruction(reason: "Moved", replacement: otherRoom)
        await harness.addRoom(room, rejoinsOnConnect: false, destruction: destruction)
        try await harness.environment.chatService.loadConversations(for: harness.accountID)
        try await harness.connect()
        try await harness.awaitSettled()
        #expect(harness.membership(of: room) == .destroyed(destruction))
        let environment = harness.environment
        let accountID = harness.accountID

        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        _ = try await sentStanza(on: harness.transport, matching: isJoin(of: room))
        #expect(harness.membership(of: room) == .joining)
        await harness.transport.simulateReceive(
            "<presence from='\(room)/alice' type='error'><x xmlns='http://jabber.org/protocol/muc'/><error type='cancel'>"
                + "<not-allowed xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></presence>"
        )

        let error = await #expect(throws: ChatService.ChatServiceError.self) { try await join.value }
        guard case .roomJoinRefused? = error else {
            Issue.record("Expected roomJoinRefused, got \(String(describing: error))")
            return
        }
        #expect(harness.membership(of: room) == .destroyed(destruction))
        #expect(try await harness.storedRoom(room)?.roomDestruction == destruction)
        await harness.close()
    }

    @Test
    func `Remove with Delete History deletes the transcript and the record`() async throws {
        let harness = await ActionHarness()
        await harness.addRoom(room, rejoinsOnConnect: false)
        let id = try await harness.addHistory(to: room)
        try await harness.connect()
        try await harness.awaitSettled()

        _ = try await harness.environment.removeRoomFromList(room, accountID: harness.accountID, includeHistory: true)

        #expect(await harness.transcripts.messages.isEmpty)
        #expect(try await harness.storedRoom(room) == nil)
        #expect(!harness.environment.chatService.openConversations.contains { $0.id == id })
        await harness.close()
    }

    @Test
    func `A failed transcript delete leaves the record and its row and is reported`() async throws {
        struct DeleteFailure: Error {}
        let harness = await ActionHarness()
        await harness.addRoom(room, rejoinsOnConnect: false)
        let id = try #require(try await harness.storedRoom(room)?.id)
        try await harness.connect()
        try await harness.awaitSettled()
        try await harness.environment.chatService.loadConversations(for: harness.accountID)
        await harness.transcripts.setDeleteTranscriptsError(DeleteFailure())

        await #expect(throws: DeleteFailure.self) {
            _ = try await harness.environment.removeRoomFromList(room, accountID: harness.accountID, includeHistory: true)
        }

        #expect(try await harness.storedRoom(room) != nil)
        #expect(harness.environment.chatService.openConversations.contains { $0.id == id })
        await harness.close()
    }

    @Test
    func `Remove with Keep History leaves a destroyed room's mark`() async throws {
        let harness = await ActionHarness()
        let destruction = RoomDestruction(reason: "Moved", replacement: otherRoom)
        await harness.addRoom(room, rejoinsOnConnect: false, destruction: destruction)
        try await harness.connect()
        try await harness.awaitSettled()

        _ = try await harness.environment.removeRoomFromList(room, accountID: harness.accountID, includeHistory: false)

        let stored = try #require(try await harness.storedRoom(room))
        #expect(!stored.isListed)
        #expect(stored.roomDestruction == destruction)
        await harness.close()
    }

    private func expectNotConnected(_ action: @MainActor () async throws -> Void) async {
        let error = await #expect(throws: ChatService.ChatServiceError.self) { try await action() }
        guard case .notConnected? = error else {
            Issue.record("Expected notConnected, got \(String(describing: error))")
            return
        }
    }

    private func expectRoomBusy(_ action: @MainActor () async throws -> Void) async {
        let error = await #expect(throws: ChatService.ChatServiceError.self) { try await action() }
        guard case .roomBusy? = error else {
            Issue.record("Expected roomBusy, got \(String(describing: error))")
            return
        }
    }
}

extension RoomMembershipActionTests {
    /// The room's owner destroys it, and chooses what happens to its history on this Mac.
    @MainActor
    struct Destroy {
        private struct StoreFailure: Error {}

        /// When the room's own event is handled, seen from the room's answer to the request.
        enum EventOrder: CaseIterable {
            case beforeAnswer
            case afterCleanup
            /// The connection drops before it comes.
            case never
        }

        private let harness: ActionHarness
        private let destruction = RoomDestruction(reason: "Moved", replacement: nil)

        init() async {
            self.harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: true)])
        }

        @Test(arguments: EventOrder.allCases, [false, true])
        func `Destroying a joined room keeps or deletes its history as chosen, whenever its event comes`(order: EventOrder, includeHistory: Bool) async throws {
            try await joinStoredRoom()

            let destroy = startDestroy(includeHistory: includeHistory)
            let request = try await sentDestroy()
            #expect(request.contains("<reason>Moved</reason>"))
            if order == .beforeAnswer { await deliverDestroyed() }
            try await answer(request)
            if order == .never { await harness.transport.simulateDisconnect() }
            let outcome = try await destroy.value
            if order == .afterCleanup { await deliverDestroyed() }

            #expect(outcome.historyError == nil)
            try await expectDestroyed(includeHistory: includeHistory)
            if order != .never {
                #expect(outcome.bookmarkError == nil)
                #expect(harness.serverAutojoin(room) == false)
                #expect(harness.membership(of: room) == (includeHistory ? .notJoined : .destroyed(destruction)))
            }
            await harness.close()
        }

        @Test(arguments: [false, true])
        func `Destroying a room the owner is not in keeps or deletes its history as chosen, without an event`(includeHistory: Bool) async throws {
            try await joinStoredRoom()
            // The room's service shut down, so the owner is out of a room that is still joined on connect.
            await harness.transport.simulateReceive(selfPresence(in: room, statusCodes: [110, 332], type: "unavailable"))
            try await eventually { harness.membership(of: room) == .notJoined }
            try #require(try await harness.storedRoom(room)?.rejoinsOnConnect == true)

            let destroy = startDestroy(includeHistory: includeHistory)
            try await answer(sentDestroy())
            let outcome = try await destroy.value

            #expect(outcome.bookmarkError == nil)
            #expect(outcome.historyError == nil)
            try await expectDestroyed(includeHistory: includeHistory)
            #expect(harness.serverAutojoin(room) == false)
            #expect(harness.membership(of: room) == (includeHistory ? .notJoined : .destroyed(destruction)))
            await harness.close()
        }

        @Test(arguments: [false, true])
        func `A room joined anew while the destroy updates the bookmark stays`(includeHistory: Bool) async throws {
            try await joinStoredRoom()
            await harness.transport.blockSends { $0.contains("<publish ") }

            let destroy = startDestroy(includeHistory: includeHistory)
            let request = try await sentDestroy()
            // From the room itself, so the account's connection knows too that the user is out.
            await harness.transport.simulateReceive(
                "<presence from='\(room)/alice' type='unavailable'><x xmlns='http://jabber.org/protocol/muc#user'>"
                    + "<item affiliation='none' role='none'/><destroy><reason>Moved</reason></destroy></x></presence>"
            )
            try await eventually { harness.membership(of: room) == .destroyed(destruction) }
            try await answer(request)
            try await harness.awaitBlockedSend()
            try await harness.joinLeavingBookmark(room)
            try await eventually {
                let stored = try await harness.storedRoom(room)
                return stored?.isListed == true && stored?.roomDestruction == nil
            }
            await harness.transport.releaseBlockedSends()
            _ = try await destroy.value

            let stored = try #require(try await harness.storedRoom(room))
            #expect(stored.isListed)
            #expect(stored.roomDestruction == nil)
            #expect(harness.membership(of: room) == .joined)
            await harness.close()
        }

        @Test
        func `A refused destroy changes nothing on this Mac`() async throws {
            try await joinStoredRoom()

            let destroy = startDestroy(includeHistory: true)
            let id = try #require(try await extractIQID(from: sentDestroy()))
            await harness.transport.simulateReceive(
                "<iq type='error' id='\(id)' from='\(room)'><error type='auth'><forbidden xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
            )

            let error = await #expect(throws: XMPPStanzaError.self) { try await destroy.value }
            #expect(error?.condition == .forbidden)
            try await expectUnchanged()
            #expect(harness.serverAutojoin(room) == true)
            #expect(harness.membership(of: room) == .joined)
            await harness.close()
        }

        @Test
        func `A destroy whose answer never comes throws, and the room's later event marks it and keeps its history`() async throws {
            try await joinStoredRoom()

            let destroy = startDestroy(includeHistory: true)
            _ = try await sentDestroy()
            await harness.transport.simulateDisconnect()

            await #expect(throws: XMPPClientError.self) { try await destroy.value }
            try await expectUnchanged()

            await deliverDestroyed()

            let stored = try #require(try await harness.storedRoom(room))
            #expect(stored.roomDestruction == destruction)
            #expect(!stored.rejoinsOnConnect)
            #expect(stored.isListed)
            #expect(await harness.transcripts.messages.map(\.body) == ["history"])
            await harness.close()
        }

        @Test
        func `A failed history deletion rides in the outcome, and the room is marked`() async throws {
            try await joinStoredRoom()
            await harness.transcripts.setDeleteTranscriptsError(StoreFailure())

            let destroy = startDestroy(includeHistory: true)
            try await answer(sentDestroy())
            let outcome = try await destroy.value

            #expect(outcome.historyError is StoreFailure)
            #expect(outcome.bookmarkError == nil)
            let stored = try #require(try await harness.storedRoom(room))
            #expect(stored.roomDestruction == destruction)
            #expect(!stored.rejoinsOnConnect)
            await harness.close()
        }

        @Test
        func `A failure to hide the row rides in the outcome`() async throws {
            try await joinStoredRoom()
            await harness.store.setUpdateConversationError(StoreFailure())

            let destroy = startDestroy(includeHistory: false)
            try await answer(sentDestroy())
            let outcome = try await destroy.value

            #expect(outcome.historyError is StoreFailure)
            #expect(outcome.bookmarkError == nil)
            await harness.close()
        }

        /// Joins the stored room, which has one message and an auto-join bookmark.
        private func joinStoredRoom() async throws {
            await harness.addRoom(room, rejoinsOnConnect: true)
            try await harness.addHistory(to: room)
            try await harness.environment.chatService.loadConversations(for: harness.accountID)
            try await harness.connect()
            try await harness.completeJoin(of: room)
            try await harness.awaitSettled()
        }

        private func startDestroy(includeHistory: Bool) -> Task<RoomActionOutcome, any Error> {
            let environment = harness.environment
            let accountID = harness.accountID
            return Task {
                try await environment.destroyRoom(jidString: room.description, reason: "Moved", accountID: accountID, includeHistory: includeHistory)
            }
        }

        private func sentDestroy() async throws -> String {
            try await sentStanza(on: harness.transport, containing: "<destroy")
        }

        private func answer(_ request: String) async throws {
            let id = try #require(extractIQID(from: request))
            await harness.transport.simulateReceive("<iq type='result' id='\(id)' from='\(room)'/>")
        }

        /// Hands the account the room's own notice of its destruction, and waits until it is handled.
        private func deliverDestroyed() async {
            await harness.environment.chatService.handleEvent(
                .roomDestroyed(room: room, reason: "Moved", alternateVenue: nil), accountID: harness.accountID
            )
        }

        private func expectDestroyed(includeHistory: Bool) async throws {
            let stored = try await harness.storedRoom(room)
            let messages = await harness.transcripts.messages.map(\.body)
            guard !includeHistory else {
                #expect(stored == nil)
                #expect(messages.isEmpty)
                #expect(harness.environment.chatService.openConversations.isEmpty)
                return
            }
            let kept = try #require(stored)
            #expect(kept.roomDestruction == destruction)
            #expect(!kept.rejoinsOnConnect)
            #expect(!kept.isListed)
            #expect(messages == ["history"])
        }

        private func expectUnchanged() async throws {
            let stored = try #require(try await harness.storedRoom(room))
            #expect(stored.roomDestruction == nil)
            #expect(stored.rejoinsOnConnect)
            #expect(stored.isListed)
            #expect(await harness.transcripts.messages.map(\.body) == ["history"])
        }
    }
}
