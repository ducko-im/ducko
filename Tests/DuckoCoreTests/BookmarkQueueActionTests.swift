import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let room = BareJID(localPart: "room", domainPart: "conference.example.com")!
private let otherRoom = BareJID(localPart: "other", domainPart: "conference.example.com")!

/// This device's bookmark writes against the server's notifications: each room's writes, read-backs and notifications
/// run one at a time, and only a read-back or bookmark edit with no later operation queued behind it joins or leaves
/// the room.
@MainActor
struct BookmarkQueueActionTests {
    @Test
    func `Without a fetched list, a Join's notification handled before its publish result does not join the room a Leave left`() async throws {
        var script = ScriptedBookmarkServer.Script(ownInfo: privatePEPInfo)
        script.listFetchCondition = "internal-server-error"
        script.publishAnswer = .none
        let harness = await ActionHarness(script: script, bookmarks: [bookmarkItem(room, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID
        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        try await harness.completeJoin(of: room)
        let joinPublish = try await sentStanza(on: harness.transport, containing: "<publish ")
        let leave = Task { try await environment.leaveRoom(room, accountID: accountID) }
        try await eventually { harness.membership(of: room) == .notJoined && harness.queuedBookmarkOperations(room) == 2 }
        let joinsAfterLeave = await harness.joins(of: room, on: harness.transport)

        // The Join's notification, with no kept bookmark to compare it with.
        let notification = Task { try await harness.deliverBookmarkPush(room, autojoin: true) }
        try await eventually { harness.queuedBookmarkOperations(room) == 3 }
        try await harness.transport.simulateReceive("<iq type='result' id='\(#require(extractIQID(from: joinPublish)))'/>")
        let leavePublish = try await sentStanza(on: harness.transport) { $0.contains("<publish ") && $0 != joinPublish }
        try await harness.transport.simulateReceive("<iq type='result' id='\(#require(extractIQID(from: leavePublish)))'/>")
        _ = try await join.value
        _ = try await leave.value
        try await notification.value

        #expect(await harness.joins(of: room, on: harness.transport) == joinsAfterLeave)
        #expect(harness.membership(of: room) == .notJoined)
        #expect(harness.serverAutojoin(room) == false)
        await harness.close()
    }

    @Test
    func `Another device turning auto-join off after this device's Join turned it on leaves the room, though the notification agrees with the kept bookmark`() async throws {
        var script = ScriptedBookmarkServer.Script(ownInfo: privatePEPInfo)
        script.publishAnswer = .none
        let harness = await ActionHarness(script: script, bookmarks: [bookmarkItem(room, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID
        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        try await harness.completeJoin(of: room)
        let joinPublish = try await sentStanza(on: harness.transport, containing: "<publish ")

        // The other device's write reaches the server after this device's, and its notification is handled first.
        harness.server.store(bookmarkItem(room, autojoin: false))
        let notification = Task { try await harness.deliverBookmarkPush(room, autojoin: false) }
        try await eventually { harness.queuedBookmarkOperations(room) == 2 }
        try await harness.transport.simulateReceive("<iq type='result' id='\(#require(extractIQID(from: joinPublish)))'/>")
        _ = try await join.value
        try await notification.value

        try await eventually { harness.membership(of: room) == .notJoined }
        #expect(harness.keptAutojoin(room) == false)
        #expect(harness.serverAutojoin(room) == false)
        await harness.close()
    }

    @Test
    func `A read-back overtaken by a Leave neither joins the room nor keeps the Leave from turning auto-join off`() async throws {
        var script = ScriptedBookmarkServer.Script(ownInfo: privatePEPInfo)
        script.publishAnswer = .errorAfterApplying
        let harness = await ActionHarness(script: script, bookmarks: [bookmarkItem(room, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID
        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        try await harness.completeJoin(of: room)
        // The write took effect, but its answer says it failed.
        #expect(try await join.value.bookmarkError != nil)
        #expect(harness.serverAutojoin(room) == true)

        // The write's notification is read back, and the read-back is held until a Leave queues its write behind it.
        await harness.transport.blockSends(where: isBookmarkReadBack)
        let notification = Task { try await harness.deliverBookmarkPush(room, autojoin: true) }
        try await harness.awaitBlockedSend()
        let joinsBeforeLeave = await harness.joins(of: room, on: harness.transport)
        let leave = Task { try await environment.leaveRoom(room, accountID: accountID) }
        try await eventually { harness.membership(of: room) == .notJoined && harness.queuedBookmarkOperations(room) == 2 }
        await harness.transport.releaseBlockedSends()
        try await notification.value
        _ = try await leave.value

        #expect(await harness.joins(of: room, on: harness.transport) == joinsBeforeLeave)
        #expect(harness.membership(of: room) == .notJoined)
        #expect(harness.serverAutojoin(room) == false)
        await harness.close()
    }

    @Test
    func `A Join that overtakes the read-back of another device's change publishes auto-join though the kept bookmark reads it on`() async throws {
        let harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID
        let firstJoin = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        try await harness.completeJoin(of: room)
        _ = try await firstJoin.value

        // Another device turns auto-join off. The read-back of its notification is held until a Join queues behind it.
        harness.server.store(bookmarkItem(room, autojoin: false))
        await harness.transport.blockSends(where: isBookmarkReadBack)
        let notification = Task { try await harness.deliverBookmarkPush(room, autojoin: false) }
        try await harness.awaitBlockedSend()
        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        try await eventually { harness.queuedBookmarkOperations(room) == 2 }
        await harness.transport.releaseBlockedSends()
        try await notification.value

        #expect(try await join.value.bookmarkError == nil)
        #expect(harness.membership(of: room) == .joined)
        #expect(harness.serverAutojoin(room) == true)
        await harness.close()
    }

    @Test
    func `A read-back that fails is made again once the stream resumes`() async throws {
        let harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID
        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        try await harness.completeJoin(of: room)
        _ = try await join.value

        // Another device turns auto-join off, and the read-back of its notification cannot be sent.
        harness.server.store(bookmarkItem(room, autojoin: false))
        await harness.transport.blockSends(where: isBookmarkReadBack)
        let notification = Task { try await harness.deliverBookmarkPush(room, autojoin: false) }
        try await harness.awaitBlockedSend()
        await harness.transport.failBlockedSends(with: XMPPClientError.notConnected)
        try await notification.value
        #expect(harness.membership(of: room) == .joined)

        try await harness.deliverStreamResumed()

        try await eventually { harness.membership(of: room) == .notJoined }
        await harness.close()
    }

    @Test
    func `A Leave made while a bookmark edit turning auto-join on is on its way stands`() async throws {
        var script = ScriptedBookmarkServer.Script(ownInfo: privatePEPInfo)
        script.publishAnswer = .none
        let harness = await ActionHarness(script: script, bookmarks: [bookmarkItem(room, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID
        let edit = Task {
            try await environment.bookmarksService.addBookmark(RoomBookmark(jidString: room.description, autojoin: true), accountID: accountID)
        }
        let editPublish = try await sentStanza(on: harness.transport, containing: "<publish ")

        let leave = Task { try await environment.leaveRoom(room, accountID: accountID) }
        try await eventually { harness.queuedBookmarkOperations(room) == 2 }
        try await harness.transport.simulateReceive("<iq type='result' id='\(#require(extractIQID(from: editPublish)))'/>")
        let leavePublish = try await sentStanza(on: harness.transport) { $0.contains("<publish ") && $0 != editPublish }
        try await harness.transport.simulateReceive("<iq type='result' id='\(#require(extractIQID(from: leavePublish)))'/>")
        try await edit.value
        _ = try await leave.value

        #expect(await harness.joins(of: room, on: harness.transport) == 0)
        #expect(harness.membership(of: room) == .notJoined)
        #expect(harness.serverAutojoin(room) == false)
        await harness.close()
    }

    @Test
    func `A Leave after a bookmark edit whose answer was lost publishes auto-join off`() async throws {
        var script = ScriptedBookmarkServer.Script(ownInfo: privatePEPInfo)
        script.publishAnswer = .errorAfterApplying
        let harness = await ActionHarness(script: script, bookmarks: [bookmarkItem(room, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        try await harness.joinLeavingBookmark(room)
        let environment = harness.environment
        let accountID = harness.accountID

        // The edit took effect, but its answer says it failed, so the kept bookmark still reads auto-join off.
        await #expect(throws: (any Error).self) {
            try await environment.bookmarksService.addBookmark(RoomBookmark(jidString: room.description, autojoin: true), accountID: accountID)
        }
        #expect(harness.serverAutojoin(room) == true)
        _ = try await environment.leaveRoom(room, accountID: accountID)

        #expect(harness.serverAutojoin(room) == false)
        await harness.close()
    }

    @Test(arguments: ["room@conference.example.com", "Room@conference.example.com"])
    func `A retraction handled behind this device's Join, whose write published the bookmark again, keeps the room and its bookmark`(itemID: String) async throws {
        var script = ScriptedBookmarkServer.Script(ownInfo: privatePEPInfo)
        script.publishAnswer = .none
        let harness = await ActionHarness(script: script, bookmarks: [bookmarkItem(room, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID
        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        try await harness.completeJoin(of: room)
        let joinPublish = try await sentStanza(on: harness.transport, containing: "<publish ")

        // Another device removed the bookmark before the Join's write reached the server, which holds it again. The
        // retraction's notification names the room in its own spelling.
        let notification = Task { try await harness.deliverBookmarkRetraction(itemID) }
        try await eventually { harness.queuedBookmarkOperations(room) == 2 }
        try await harness.transport.simulateReceive("<iq type='result' id='\(#require(extractIQID(from: joinPublish)))'/>")
        _ = try await join.value
        try await notification.value

        #expect(harness.membership(of: room) == .joined)
        #expect(harness.keptAutojoin(room) == true)
        #expect(harness.serverAutojoin(room) == true)
        await harness.close()
    }

    @Test
    func `A retraction handled behind this device's Join, with no copy left on the server, drops the bookmark and leaves the room`() async throws {
        var script = ScriptedBookmarkServer.Script(ownInfo: privatePEPInfo)
        script.publishAnswer = .none
        let harness = await ActionHarness(script: script, bookmarks: [bookmarkItem(room, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID
        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        try await harness.completeJoin(of: room)
        let joinPublish = try await sentStanza(on: harness.transport, containing: "<publish ")

        // Another device removed the bookmark after the Join's write reached the server.
        harness.server.remove(room.description)
        let notification = Task { try await harness.deliverBookmarkRetraction(room.description) }
        try await eventually { harness.queuedBookmarkOperations(room) == 2 }
        try await harness.transport.simulateReceive("<iq type='result' id='\(#require(extractIQID(from: joinPublish)))'/>")
        _ = try await join.value
        try await notification.value

        try await eventually { harness.membership(of: room) == .notJoined }
        #expect(harness.keptAutojoin(room) == nil)
        #expect(harness.serverAutojoin(room) == nil)
        await harness.close()
    }

    @Test
    func `A Leave overtaking the read-back of another device's edit turns auto-join off and keeps that edit`() async throws {
        let harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: false, password: "old")])
        try await harness.connect()
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID
        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        try await harness.completeJoin(of: room)
        _ = try await join.value

        // Another device changes the room's password. The read-back of its notification is held until a Leave queues
        // behind it.
        harness.server.store(bookmarkItem(room, autojoin: true, password: "new"))
        await harness.transport.blockSends(where: isBookmarkReadBack)
        let notification = Task { try await harness.deliverBookmarkPush(room, autojoin: true) }
        try await harness.awaitBlockedSend()
        let leave = Task { try await environment.leaveRoom(room, accountID: accountID) }
        try await eventually { harness.membership(of: room) == .notJoined && harness.queuedBookmarkOperations(room) == 2 }
        await harness.transport.releaseBlockedSends()
        try await notification.value

        #expect(try await leave.value.bookmarkError == nil)
        #expect(harness.serverAutojoin(room) == false)
        #expect(harness.server.item(room.description)?.contains("<password>new</password>") == true)
        await harness.close()
    }

    @Test
    func `A Leave overtaking the read-back of a bookmark another device added turns its auto-join off`() async throws {
        // The fetched list holds a bookmark of another room only.
        let harness = await ActionHarness(bookmarks: [bookmarkItem(otherRoom, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID
        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        try await harness.completeJoin(of: room)
        _ = try await join.value

        // Another device bookmarks the room with auto-join on. The read-back of its notification is held until a Leave
        // queues behind it.
        harness.server.store(bookmarkItem(room, autojoin: true))
        await harness.transport.blockSends(where: isBookmarkReadBack)
        let notification = Task { try await harness.deliverBookmarkPush(room, autojoin: true) }
        try await harness.awaitBlockedSend()
        let leave = Task { try await environment.leaveRoom(room, accountID: accountID) }
        try await eventually { harness.membership(of: room) == .notJoined && harness.queuedBookmarkOperations(room) == 2 }
        await harness.transport.releaseBlockedSends()
        try await notification.value

        #expect(try await leave.value.bookmarkError == nil)
        #expect(harness.membership(of: room) == .notJoined)
        #expect(harness.serverAutojoin(room) == false)
        await harness.close()
    }

    @Test
    func `A Leave after a read-back failed turns auto-join off though the kept bookmark reads it off`() async throws {
        let harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID
        // A Join and a Leave through room actions leave the kept bookmark and the server's copy with auto-join off. The
        // room is then joined without touching the bookmark.
        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        try await harness.completeJoin(of: room)
        _ = try await join.value
        _ = try await environment.leaveRoom(room, accountID: accountID)
        try await harness.joinLeavingBookmark(room)

        // Another device turns auto-join on, and the read-back of its notification cannot be sent.
        harness.server.store(bookmarkItem(room, autojoin: true))
        await harness.transport.blockSends(where: isBookmarkReadBack)
        let notification = Task { try await harness.deliverBookmarkPush(room, autojoin: true) }
        try await harness.awaitBlockedSend()
        await harness.transport.failBlockedSends(with: XMPPClientError.notConnected)
        try await notification.value
        #expect(harness.keptAutojoin(room) == false)
        _ = try await environment.leaveRoom(room, accountID: accountID)

        #expect(harness.serverAutojoin(room) == false)
        await harness.close()
    }

    @Test
    func `A kick while the Join stores the room's rejoin stops the room rejoining on connect`() async throws {
        let harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        await harness.addRoom(room, rejoinsOnConnect: false)
        let environment = harness.environment
        let accountID = harness.accountID
        let join = Task { try await environment.joinRoom(room, nickname: "alice", password: nil, accountID: accountID) }
        _ = try await sentStanza(on: harness.transport, matching: isJoin(of: room))

        // The held write is the Join storing the room's rejoin.
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await harness.store.installConversationWriteGate(entered: entered, release: release)
        await harness.transport.simulateReceive(selfPresence(in: room))
        await entered.wait()
        await harness.transport.simulateReceive(selfPresence(in: room, statusCodes: [110, 307], type: "unavailable"))
        try await eventually { if case .removed = harness.membership(of: room) { true } else { false } }
        await release.signal()
        _ = try await join.value

        #expect(try await harness.storedRoom(room)?.rejoinsOnConnect == false)
        await harness.close()
    }

    @Test
    func `A Join whose account drops after the room answered reports its bookmark update as failed`() async throws {
        let harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        await harness.addRoom(room, rejoinsOnConnect: false)
        let environment = harness.environment
        let accountID = harness.accountID
        let join = Task { try await environment.joinRoom(room, nickname: "alice", password: nil, accountID: accountID) }
        _ = try await sentStanza(on: harness.transport, matching: isJoin(of: room))

        // The held write is the Join storing the room's rejoin.
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await harness.store.installConversationWriteGate(entered: entered, release: release)
        await harness.transport.simulateReceive(selfPresence(in: room))
        await entered.wait()
        await harness.transport.simulateDisconnect()
        try await eventually { harness.membership(of: room) == nil }
        await release.signal()

        #expect(try await join.value.bookmarkError != nil)
        await harness.close()
    }

    @Test
    func `Removing a bookmark named in another spelling retracts it under the room's address and keeps the room joined`() async throws {
        let harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        try await harness.joinLeavingBookmark(room)

        try await harness.environment.bookmarksService.removeBookmark(jidString: "Room@conference.example.com", accountID: harness.accountID)
        let retraction = try await sentStanza(on: harness.transport, containing: "<retract ")
        #expect(retraction.contains("id=\"\(room)\""))
        #expect(harness.serverAutojoin(room) == nil)
        try await harness.deliverBookmarkRetraction(room.description)

        #expect(harness.membership(of: room) == .joined)
        await harness.close()
    }

    @Test
    func `A Leave after a bookmark removal whose answer was lost publishes nothing and drops the kept bookmark`() async throws {
        let harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: true)])
        try await harness.connect()
        try await harness.completeJoin(of: room)
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID

        // The removal takes effect on the server, but the client loses its answer.
        await harness.transport.blockSends { $0.contains("<retract ") }
        let removal = Task { try await environment.bookmarksService.removeBookmark(jidString: room.description, accountID: accountID) }
        try await harness.awaitBlockedSend()
        harness.server.remove(room.description)
        await harness.transport.failBlockedSends(with: XMPPClientError.notConnected)
        await #expect(throws: (any Error).self) { try await removal.value }
        #expect(harness.keptAutojoin(room) == true)
        let publishesBefore = await harness.publishes(on: harness.transport)

        #expect(try await environment.leaveRoom(room, accountID: accountID).bookmarkError == nil)

        #expect(await harness.publishes(on: harness.transport) == publishesBefore)
        #expect(harness.serverAutojoin(room) == nil)
        #expect(harness.keptAutojoin(room) == nil)
        await harness.close()
    }

    @Test
    func `A Leave after a bookmark removal the server refused as not found publishes nothing and drops the kept bookmark`() async throws {
        var script = ScriptedBookmarkServer.Script(ownInfo: privatePEPInfo)
        script.retractAnswer = .error
        let harness = await ActionHarness(script: script, bookmarks: [bookmarkItem(room, autojoin: true)])
        try await harness.connect()
        try await harness.completeJoin(of: room)
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID

        // Another device removed the bookmark, and its notification is not handled yet, so the removal finds none.
        harness.server.remove(room.description)
        await #expect(throws: XMPPStanzaError.self) {
            try await environment.bookmarksService.removeBookmark(jidString: room.description, accountID: accountID)
        }
        #expect(harness.keptAutojoin(room) == true)
        let publishesBefore = await harness.publishes(on: harness.transport)

        #expect(try await environment.leaveRoom(room, accountID: accountID).bookmarkError == nil)

        #expect(await harness.publishes(on: harness.transport) == publishesBefore)
        #expect(harness.serverAutojoin(room) == nil)
        #expect(harness.keptAutojoin(room) == nil)
        await harness.close()
    }

    @Test
    func `A Join after a bookmark was added in another spelling turns its auto-join on, kept under the room's address`() async throws {
        // The fetched list holds a bookmark of another room only.
        let harness = await ActionHarness(bookmarks: [bookmarkItem(otherRoom, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID
        try await environment.bookmarksService.addBookmark(RoomBookmark(jidString: "Room@conference.example.com", autojoin: false), accountID: accountID)

        #expect(try await harness.joinThroughAction(room).bookmarkError == nil)

        #expect(harness.serverAutojoin(room) == true)
        let kept = environment.bookmarksService.bookmarks(accountID: accountID).map(\.jidString).filter { $0 != otherRoom.description }
        #expect(kept == [room.description])
        await harness.close()
    }

    @Test
    func `A Leave of a room whose read-back failed reads the server's bookmark once and publishes what it read`() async throws {
        let harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: false, password: "old")])
        try await harness.connect()
        try await harness.awaitSettled()
        _ = try await harness.joinThroughAction(room)

        // Another device changes the room's password, and the read-back of its notification cannot be sent.
        harness.server.store(bookmarkItem(room, autojoin: true, password: "new"))
        await harness.transport.blockSends(where: isBookmarkReadBack)
        let notification = Task { try await harness.deliverBookmarkPush(room, autojoin: true) }
        try await harness.awaitBlockedSend()
        await harness.transport.failBlockedSends(with: XMPPClientError.notConnected)
        try await notification.value
        let readsBefore = await bookmarkReads(on: harness.transport)

        #expect(try await harness.environment.leaveRoom(room, accountID: harness.accountID).bookmarkError == nil)

        #expect(await bookmarkReads(on: harness.transport) == readsBefore + 1)
        #expect(harness.serverAutojoin(room) == false)
        #expect(harness.server.item(room.description)?.contains("<password>new</password>") == true)
        await harness.close()
    }

    @Test(arguments: [true, false])
    func `A Leave keeps the extensions another client gave the bookmark`(serverCopyConfirmed: Bool) async throws {
        let foreignExtension = "<pinned xmlns='urn:example:other-client'/>"
        let harness: ActionHarness
        if serverCopyConfirmed {
            // The fetched list holds the bookmark with the other client's extensions.
            harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: true, extensions: foreignExtension)])
            try await harness.connect()
            try await harness.completeJoin(of: room)
            try await harness.awaitSettled()
        } else {
            harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: false)])
            try await harness.connect()
            try await harness.awaitSettled()
            _ = try await harness.joinThroughAction(room)
            // Another client adds its extensions, and the read-back of its notification cannot be sent.
            harness.server.store(bookmarkItem(room, autojoin: true, extensions: foreignExtension))
            await harness.transport.blockSends(where: isBookmarkReadBack)
            let notification = Task { try await harness.deliverBookmarkPush(room, autojoin: true) }
            try await harness.awaitBlockedSend()
            await harness.transport.failBlockedSends(with: XMPPClientError.notConnected)
            try await notification.value
        }

        #expect(try await harness.environment.leaveRoom(room, accountID: harness.accountID).bookmarkError == nil)

        #expect(harness.serverAutojoin(room) == false)
        #expect(harness.server.item(room.description)?.contains("urn:example:other-client") == true)
        await harness.close()
    }

    @Test(arguments: NotificationOrder.allCases)
    func `Another device adding and removing the bookmark of a room joined without one leaves the room`(order: NotificationOrder) async throws {
        // The fetched list holds a bookmark of another room only.
        let harness = await ActionHarness(bookmarks: [bookmarkItem(otherRoom, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        _ = try await harness.joinThroughAction(room)

        // The server holds no copy by the time either notification is read back.
        try await deliverPublishAndRetraction(order, harness: harness)

        try await eventually { harness.membership(of: room) == .notJoined }
        #expect(harness.keptAutojoin(room) == nil)
        await harness.close()
    }

    @Test(arguments: NotificationOrder.allCases)
    func `This device's removal keeps the room joined in whatever order its notifications come, and ends with them`(order: NotificationOrder) async throws {
        let harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        _ = try await harness.joinThroughAction(room)
        try await harness.environment.bookmarksService.removeBookmark(jidString: room.description, accountID: harness.accountID)

        // The Join's notification comes late, with the removal's.
        try await deliverPublishAndRetraction(order, harness: harness)
        #expect(harness.membership(of: room) == .joined)

        // Another device then adds the bookmark and removes it again.
        try await addAndRemoveOnAnotherDevice(harness)

        try await eventually { harness.membership(of: room) == .notJoined }
        await harness.close()
    }

    @Test
    func `A Join after a retraction's read-back failed keeps the room joined once the stream resumes`() async throws {
        let harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        _ = try await harness.joinThroughAction(room)
        _ = try await harness.environment.leaveRoom(room, accountID: harness.accountID)

        // Another device removes the bookmark, and the read-back of its notification cannot be sent.
        harness.server.remove(room.description)
        try await deliverRetractionFailingReadBack(harness)

        // The Join finds no bookmark on the server, which settles the retraction.
        #expect(try await harness.joinThroughAction(room).bookmarkError == nil)
        try await harness.deliverStreamResumed()

        #expect(harness.membership(of: room) == .joined)
        #expect(try await harness.storedRoom(room)?.rejoinsOnConnect == true)
        await harness.close()
    }

    @Test
    func `A retraction's read-back that decides takes on the one that failed before it, so a Join after it stays on resume`() async throws {
        let harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        _ = try await harness.joinThroughAction(room)

        // Another device removes the bookmark. The read-back of its notification cannot be sent, and that of a second
        // notification of it leaves the room.
        harness.server.remove(room.description)
        try await deliverRetractionFailingReadBack(harness)
        try await harness.deliverBookmarkRetraction(room.description)
        try await eventually { harness.membership(of: room) == .notJoined }

        _ = try await harness.joinThroughAction(room)
        try await harness.deliverStreamResumed()

        #expect(harness.membership(of: room) == .joined)
        await harness.close()
    }

    @Test
    func `A removal whose retraction's read-back failed keeps the room joined once the stream resumes, and ends there`() async throws {
        let harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        _ = try await harness.joinThroughAction(room)
        try await harness.environment.bookmarksService.removeBookmark(jidString: room.description, accountID: harness.accountID)

        // The read-back of the removal's notification cannot be sent.
        try await deliverRetractionFailingReadBack(harness)
        try await harness.deliverStreamResumed()
        #expect(harness.membership(of: room) == .joined)

        // Another device then adds the bookmark and removes it again.
        try await addAndRemoveOnAnotherDevice(harness)

        try await eventually { harness.membership(of: room) == .notJoined }
        await harness.close()
    }

    @Test
    func `A retraction whose read-back failed leaves a room joined without a bookmark once the stream resumes`() async throws {
        // The fetched list holds a bookmark of another room only.
        let harness = await ActionHarness(bookmarks: [bookmarkItem(otherRoom, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        _ = try await harness.joinThroughAction(room)

        // Another device's retraction. No bookmark was kept for the room, so only the retraction's kind, carried to the
        // resumed read-back, leaves the room.
        try await deliverRetractionFailingReadBack(harness)
        #expect(harness.membership(of: room) == .joined)
        try await harness.deliverStreamResumed()

        try await eventually { harness.membership(of: room) == .notJoined }
        await harness.close()
    }

    @Test
    func `A Join whose bookmark write is queued ahead of the resumed stream's read-back of a failed retraction keeps the room joined`() async throws {
        let harness = await ActionHarness(bookmarks: [bookmarkItem(room, autojoin: false)])
        try await harness.connect()
        try await harness.awaitSettled()
        let environment = harness.environment
        let accountID = harness.accountID
        _ = try await harness.joinThroughAction(room)
        _ = try await environment.leaveRoom(room, accountID: accountID)

        // Another device removes the bookmark, and the read-back of its notification cannot be sent.
        harness.server.remove(room.description)
        try await deliverRetractionFailingReadBack(harness)

        // A Join's bookmark write is held at its read of the server's copy while the resumed stream queues its read-back
        // of the retraction behind it, as when a resumed sign-in pass lets the Join go before the read-backs are queued.
        let joinsBefore = await harness.joins(of: room, on: harness.transport)
        let join = Task { try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID) }
        try await eventually { await harness.joins(of: room, on: harness.transport) > joinsBefore }
        await harness.transport.blockSends(where: isBookmarkReadBack)
        await harness.transport.simulateReceive(selfPresence(in: room))
        try await harness.awaitBlockedSend()
        let resume = Task { try await harness.deliverStreamResumed() }
        try await eventually { harness.queuedBookmarkOperations(room) == 2 }
        await harness.transport.releaseBlockedSends()
        #expect(try await join.value.bookmarkError == nil)
        try await resume.value

        #expect(harness.membership(of: room) == .joined)
        #expect(try await harness.storedRoom(room)?.rejoinsOnConnect == true)
        await harness.close()
    }

    /// Hands the account a publish's and a retraction's notification for `room`, in `order`, and waits until both are
    /// handled.
    private func deliverPublishAndRetraction(_ order: NotificationOrder, harness: ActionHarness) async throws {
        let publish: @MainActor @Sendable () async throws -> Void = { try await harness.deliverBookmarkPush(room, autojoin: true) }
        let retraction: @MainActor @Sendable () async throws -> Void = { try await harness.deliverBookmarkRetraction(room.description) }
        switch order {
        case .retractionOvertaken:
            try await deliverOvertaken(retraction, by: publish, harness: harness)
        case .publishOvertaken:
            try await deliverOvertaken(publish, by: retraction, harness: harness)
        case .publishFirst:
            try await publish()
            try await retraction()
        }
    }

    /// Hands the account the `earlier` notification, holds its read-back until the `later` one has queued behind it, and
    /// waits until both are handled.
    private func deliverOvertaken(
        _ earlier: @escaping @MainActor @Sendable () async throws -> Void, by later: @escaping @MainActor @Sendable () async throws -> Void,
        harness: ActionHarness
    ) async throws {
        await harness.transport.blockSends(where: isBookmarkReadBack)
        let first = Task { try await earlier() }
        try await harness.awaitBlockedSend()
        let second = Task { try await later() }
        try await eventually { harness.queuedBookmarkOperations(room) == 2 }
        await harness.transport.releaseBlockedSends()
        try await first.value
        try await second.value
    }

    /// Hands the account a retraction's notification for `room` whose read-back cannot be sent, and waits until it is
    /// handled.
    private func deliverRetractionFailingReadBack(_ harness: ActionHarness) async throws {
        await harness.transport.blockSends(where: isBookmarkReadBack)
        let notification = Task { try await harness.deliverBookmarkRetraction(room.description) }
        try await harness.awaitBlockedSend()
        await harness.transport.failBlockedSends(with: XMPPClientError.notConnected)
        try await notification.value
    }

    /// Has another device add the bookmark for `room` and remove it again, each with its notification handled.
    private func addAndRemoveOnAnotherDevice(_ harness: ActionHarness) async throws {
        harness.server.store(bookmarkItem(room, autojoin: false))
        try await harness.deliverBookmarkPush(room, autojoin: false)
        harness.server.remove(room.description)
        try await harness.deliverBookmarkRetraction(room.description)
    }

    /// How many requests for its server's copy of one bookmark the account sent on `transport`.
    private func bookmarkReads(on transport: MockTransport) async -> Int {
        await transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }.count(where: isBookmarkReadBack)
    }
}

/// The order in which a publish's and a retraction's notifications for a room reach its bookmark queue.
enum NotificationOrder: CaseIterable {
    /// The retraction's read-back is overtaken by the publish's.
    case retractionOvertaken
    /// The publish's read-back is overtaken by the retraction's.
    case publishOvertaken
    /// The publish's read-back decides before the retraction's notification comes.
    case publishFirst
}
