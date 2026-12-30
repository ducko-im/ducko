import DuckoTestSupport
import Foundation
import struct os.OSAllocatedUnfairLock
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let room = BareJID(localPart: "room", domainPart: "conference.example.com")!
private let otherRoom = BareJID(localPart: "other", domainPart: "conference.example.com")!
private let rememberedRoom = BareJID(localPart: "remembered", domainPart: "conference.example.com")!
/// A room whose features are never sent, so a join of it waits for them.
private let unansweredRoom = BareJID(localPart: "unanswered", domainPart: "conference.example.com")!
/// A contact's device that says in its presence that it takes calls.
private let callTaker = FullJID(bareJID: BareJID(localPart: "bob", domainPart: "example.com")!, resourcePart: "phone")!

@MainActor
struct RoomResumptionTests {
    @Test
    func `A resumed stream shows the rooms' participants and flags again`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()

        try await fixture.drop(fixture.transports[0])
        #expect(fixture.participants(in: room).isEmpty)
        try await fixture.resume(on: fixture.transports[1])

        try await eventually { fixture.participants(in: room) == ["alice", "bob"] }
        #expect(fixture.chat.roomFlags(forRoomJIDString: room.description, accountID: fixture.accountID) == [.nonAnonymous])
        await fixture.close()
    }

    /// The server keeps a room it locked for its creator across the drop, so the room still needs its configuration.
    @Test
    func `A room created before a drop is still marked as created after the resume`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.connectFresh(on: fixture.transports[0])
        try await answerBookmarksFetch(on: fixture.transports[0], autoJoin: [room])
        try await fixture.completeJoin(of: room, on: fixture.transports[0], statusCodes: [110, 201])
        try await fixture.awaitSignInPass()

        try await fixture.drop(fixture.transports[0])
        #expect(fixture.chat.isRoomNewlyCreated(jidString: room.description, accountID: fixture.accountID))
        try await fixture.resume(on: fixture.transports[1])

        try await eventually { fixture.participants(in: room) == ["alice", "bob"] }
        #expect(fixture.chat.isRoomNewlyCreated(jidString: room.description, accountID: fixture.accountID))
        await fixture.close()
    }

    @Test
    func `A room message replayed ahead of the resume is stored`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        try await fixture.drop(fixture.transports[0])

        try await fixture.resume(on: fixture.transports[1], replaying: groupMessage(from: "bob", body: "Sent during the drop")) {
            try await eventually { try await fixture.storedBodies(in: room).contains("Sent during the drop") }
        }

        await fixture.close()
    }

    /// The account is not connected again until the resume is announced, and the room's carried features still trust
    /// the stanza-id it stamped.
    @Test
    func `A room message replayed ahead of the resume keeps the room's stanza-id`() async throws {
        let fixture = RoomResumptionFixture(roomFeatures: [XMPPNamespaces.stanzaID])
        try await fixture.signIn()
        try await fixture.drop(fixture.transports[0])
        let replay = "<message type='groupchat' from='\(room)/bob' id='m1'><body>Sent during the drop</body>"
            + "<stanza-id xmlns='urn:xmpp:sid:0' id='R1' by='\(room)'/></message>"

        try await fixture.resume(on: fixture.transports[1], replaying: replay) {
            try await eventually { try await !fixture.storedMessages(in: room).isEmpty }
            #expect(fixture.environment.accountService.connectedClient(for: fixture.accountID) == nil)
        }

        #expect(try await fixture.storedMessages(in: room).map(\.serverID) == ["R1"])
        await fixture.close()
    }

    /// The account's features carried for the resume trust the stanza-id it stamped on a chat message replayed while
    /// the account is not connected again.
    @Test
    func `A chat message replayed ahead of the resume keeps the account's stanza-id`() async throws {
        let fixture = RoomResumptionFixture(accountFeatures: [XMPPNamespaces.stanzaID])
        try await fixture.signIn()
        try await fixture.drop(fixture.transports[0])
        let contact = try #require(BareJID.parse("bob@example.com"))
        let replay = "<message type='chat' from='\(contact)/phone' id='c1'><body>Sent during the drop</body>"
            + "<stanza-id xmlns='urn:xmpp:sid:0' id='S1' by='\(testJIDString)'/></message>"

        try await fixture.resume(on: fixture.transports[1], replaying: replay) {
            try await eventually { try await !fixture.storedMessages(in: contact, type: .chat).isEmpty }
            #expect(fixture.environment.accountService.connectedClient(for: fixture.accountID) == nil)
        }

        #expect(try await fixture.storedMessages(in: contact, type: .chat).map(\.serverID) == ["S1"])
        await fixture.close()
    }

    @Test
    func `An occupant who left during the drop is gone after the resume`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        try await fixture.drop(fixture.transports[0])

        try await fixture.resume(on: fixture.transports[1], replaying: occupantPresence("bob", type: "unavailable"))

        try await eventually { fixture.participants(in: room) == ["alice"] }
        await fixture.close()
    }

    @Test
    func `The replayed echo of an own message is not stored a second time`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        try await fixture.chat.sendGroupMessage(to: room, body: "Hello", accountID: fixture.accountID)
        let sent = try await sentStanza(on: fixture.transports[0], containing: "<body>Hello</body>")
        let stanzaID = try #require(extractIQID(from: sent))
        try await fixture.drop(fixture.transports[0])

        // While the resume is parked the account is not connected, so only the stanza id tells the echo apart.
        let replay = groupMessage(from: "alice", body: "Hello", id: stanzaID) + groupMessage(from: "bob", body: "After the echo")
        try await fixture.resume(on: fixture.transports[1], replaying: replay) {
            try await eventually { try await fixture.storedBodies(in: room).contains("After the echo") }
        }

        #expect(try await fixture.storedBodies(in: room).count { $0 == "Hello" } == 1)
        await fixture.close()
    }

    /// The room has no occupant ids and shows no real JIDs, so only the user's presence, which the resume carried, ties
    /// the echo to the user while the account is not connected again.
    @Test
    func `The user's own correction echo replayed ahead of the resume is applied`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        try await fixture.chat.sendGroupMessage(to: room, body: "Helo", accountID: fixture.accountID)
        let sent = try await sentStanza(on: fixture.transports[0], containing: "<body>Helo</body>")
        let stanzaID = try #require(extractIQID(from: sent))
        try await fixture.drop(fixture.transports[0])
        let replay = "<message type='groupchat' from='\(room)/alice' id='c1'><body>Hello</body>"
            + "<replace xmlns='urn:xmpp:message-correct:0' id='\(stanzaID)'/></message>"

        try await fixture.resume(on: fixture.transports[1], replaying: replay) {
            try await eventually { try await fixture.storedBodies(in: room) == ["Hello"] }
            #expect(fixture.environment.accountService.connectedClient(for: fixture.accountID) == nil)
        }

        await fixture.close()
    }

    @Test
    func `A resume neither joins a carried room again nor fetches the bookmarks`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        try await fixture.drop(fixture.transports[0])

        try await fixture.resume(on: fixture.transports[1])
        try await eventually { fixture.bookmarks == [room.description] }
        // Sent after everything the resume itself put on the wire.
        try await fixture.chat.sendGroupMessage(to: room, body: "After the resume", accountID: fixture.accountID)
        _ = try await sentStanza(on: fixture.transports[1], containing: "After the resume")

        let sent = await fixture.transports[1].sentBytes.map { String(decoding: $0, as: UTF8.self) }
        #expect(!sent.contains { $0.hasPrefix("<presence") && $0.contains("to=\"\(room)") })
        #expect(!sent.contains { $0.contains(XMPPNamespaces.bookmarks2) })
        await fixture.close()
    }

    @Test
    func `A bookmark pushed during the drop is listed after the resume next to the kept ones`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        try await fixture.drop(fixture.transports[0])
        try await eventually { fixture.bookmarks.isEmpty }

        let push = bookmarksEvent("<item id='\(otherRoom)'><conference xmlns='urn:xmpp:bookmarks:1'/></item>")
        try await fixture.resume(on: fixture.transports[1], replaying: push)

        try await eventually { fixture.bookmarks.sorted() == [otherRoom.description, room.description] }
        await fixture.close()
    }

    @Test(arguments: [false, true])
    func `A room left during the drop is left once the stream resumes`(byRetraction: Bool) async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.connectFresh(on: fixture.transports[0], remembering: room)
        try await answerBookmarksFetch(on: fixture.transports[0], autoJoin: [room])
        try await fixture.completeJoin(of: room, on: fixture.transports[0])
        try await fixture.awaitSignInPass()
        try await fixture.drop(fixture.transports[0])
        if !byRetraction {
            await #expect(throws: ChatService.ChatServiceError.self) {
                try await fixture.chat.leaveRoom(jid: room, accountID: fixture.accountID)
            }
        }

        try await fixture.resume(on: fixture.transports[1], replaying: byRetraction ? bookmarksEvent("<retract id='\(room)'/>") : "") {
            // A leave stops the room from being remembered just before it finds the account without a connection.
            try await eventually { try await !fixture.isRemembered(room) }
        }

        let leave = try await sentStanza(on: fixture.transports[1], containing: "to=\"\(room)/alice\"")
        #expect(leave.hasPrefix("<presence") && leave.contains("type=\"unavailable\""))
        try await eventually { fixture.participants(in: room).isEmpty }
        await fixture.close()
    }

    @Test
    func `A leave requested during a drop is forgotten when a fresh session follows`() async throws {
        let fixture = RoomResumptionFixture(transports: [MockTransport(), MockTransport(), MockTransport()])
        try await fixture.signIn()
        try await fixture.drop(fixture.transports[0])
        await #expect(throws: ChatService.ChatServiceError.self) {
            try await fixture.chat.leaveRoom(jid: room, accountID: fixture.accountID)
        }
        try await fixture.reconnectFresh(on: fixture.transports[1])
        try await answerBookmarksFetch(on: fixture.transports[1], autoJoin: [room])
        try await fixture.completeJoin(of: room, on: fixture.transports[1])
        try await fixture.awaitSignInPass()
        try await fixture.drop(fixture.transports[1])

        try await fixture.resume(on: fixture.transports[2])
        try await eventually { fixture.participants(in: room) == ["alice", "bob"] }
        // A leave the resume completed would be among these tasks.
        for task in fixture.chat.takePendingTasks() {
            await task.value
        }

        let sent = await fixture.transports[2].sentBytes.map { String(decoding: $0, as: UTF8.self) }
        #expect(!sent.contains { $0.contains("type=\"unavailable\"") })
        await fixture.close()
    }

    @Test
    func `A rejected resume joins each room once and shows nobody from before the drop`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn(remembering: otherRoom)
        try await fixture.drop(fixture.transports[0])

        try await fixture.reconnectFresh(on: fixture.transports[1])
        try await answerBookmarksFetch(on: fixture.transports[1], autoJoin: [room])
        try await fixture.awaitSignInPass()

        #expect(fixture.bookmarks == [room.description])
        let presences = await fixture.transports[1].sentBytes.map { String(decoding: $0, as: UTF8.self) }.filter { $0.hasPrefix("<presence") }
        #expect(presences.count { $0.contains("to=\"\(room)/alice\"") } == 1)
        #expect(presences.count { $0.contains("to=\"\(otherRoom)/alice\"") } == 1)
        #expect(fixture.participants(in: room).isEmpty)
        #expect(fixture.participants(in: otherRoom).isEmpty)
        await fixture.close()
    }

    @Test
    func `A resume after a failed reconnect attempt still restores the participants`() async throws {
        let failing = MockTransport(connectError: RoomResumptionFixture.ConnectFailure())
        let fixture = RoomResumptionFixture(transports: [MockTransport(), failing, MockTransport()])
        try await fixture.signIn()
        try await fixture.drop(fixture.transports[0])
        await #expect(throws: RoomResumptionFixture.ConnectFailure.self) {
            try await fixture.environment.accountService.connect(accountID: fixture.accountID, password: "secret")
        }

        try await fixture.resume(on: fixture.transports[2])

        try await eventually { fixture.participants(in: room) == ["alice", "bob"] }
        await fixture.close()
    }

    @Test
    func `A sign-in pass the drop interrupted is finished on the resumed stream`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.connectFresh(on: fixture.transports[0], remembering: rememberedRoom)
        // The pass is waiting for its bookmarks when two rooms are joined and the connection drops.
        _ = try await sentStanza(on: fixture.transports[0], containing: XMPPNamespaces.bookmarks2)
        for joined in [room, rememberedRoom] {
            try await fixture.chat.joinRoom(jid: joined, nickname: "alice", accountID: fixture.accountID)
            try await fixture.completeJoin(of: joined, on: fixture.transports[0])
        }
        try await fixture.drop(fixture.transports[0])

        try await fixture.resume(on: fixture.transports[1])
        try await answerBookmarksFetch(on: fixture.transports[1], autoJoin: [room, otherRoom])
        try await fixture.awaitSignInPass()

        let presences = await fixture.transports[1].sentBytes.map { String(decoding: $0, as: UTF8.self) }.filter { $0.hasPrefix("<presence") }
        #expect(presences.count { $0.contains("to=\"\(otherRoom)/alice\"") } == 1)
        // Neither the carried room with a bookmark nor the carried one that is only remembered is joined again.
        #expect(!presences.contains { $0.contains("to=\"\(room)") || $0.contains("to=\"\(rememberedRoom)") })
        await fixture.close()
    }

    @Test
    func `A resumed sign-in pass whose fetch fails joins the auto-join rooms of the kept bookmarks`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.connectFresh(on: fixture.transports[0])
        _ = try await sentStanza(on: fixture.transports[0], containing: XMPPNamespaces.bookmarks2)
        // With auto-join off, the pushed bookmark is kept without its room being joined.
        fixture.environment.bookmarksService.autoJoinEnabled = false
        await fixture.transports[0].simulateReceive(bookmarksEvent("<item id='\(otherRoom)'><conference xmlns='urn:xmpp:bookmarks:1' autojoin='true'/></item>"))
        try await eventually { fixture.bookmarks == [otherRoom.description] }
        try await fixture.drop(fixture.transports[0])
        fixture.environment.bookmarksService.autoJoinEnabled = true

        try await fixture.resume(on: fixture.transports[1])
        try await fixture.failBookmarksFetch(on: fixture.transports[1])
        try await fixture.awaitSignInPass()

        let presences = await fixture.transports[1].sentBytes.map { String(decoding: $0, as: UTF8.self) }.filter { $0.hasPrefix("<presence") }
        #expect(presences.count { $0.contains("to=\"\(otherRoom)/alice\"") } == 1)
        await fixture.close()
    }

    @Test
    func `A sign-in pass that ends while its client tears down is not counted as complete`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.connectFresh(on: fixture.transports[0])
        _ = try await sentStanza(on: fixture.transports[0], containing: XMPPNamespaces.bookmarks2)
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await fixture.transports[0].installDisconnectGate(entered: entered, release: release)
        await fixture.transports[0].simulateDisconnect()
        // The client is tearing down, and the account still counts as connected until it has finished.
        try #require(try await boundedOutcome { await entered.wait() } != nil)

        // A pass that runs now has everything it sends refused, and reaches its end before the account catches up.
        let boundJID = try #require(FullJID.parse("\(testJIDString)/ducko"))
        await fixture.environment.bookmarksService.handleEvent(.streamResumed(boundJID), accountID: fixture.accountID)

        #expect(!fixture.environment.bookmarksService.completedSignInPass.contains(fixture.accountID))
        await release.signal()
        try await fixture.awaitDropped()
        await fixture.close()
    }

    @Test
    func `A bookmark pushed with auto-join has its room joined`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()

        await fixture.transports[0].simulateReceive(bookmarksEvent("<item id='\(otherRoom)'><conference xmlns='urn:xmpp:bookmarks:1' autojoin='true'/></item>"))

        let join = try await sentStanza(on: fixture.transports[0], containing: "to=\"\(otherRoom)/alice\"")
        #expect(join.hasPrefix("<presence"))
        await fixture.close()
    }

    @Test
    func `A bookmark whose auto-join is switched on has its room joined`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        await fixture.transports[0].simulateReceive(bookmarksEvent("<item id='\(otherRoom)'><conference xmlns='urn:xmpp:bookmarks:1'/></item>"))
        try await eventually { fixture.bookmarks.contains(otherRoom.description) }

        await fixture.transports[0].simulateReceive(bookmarksEvent("<item id='\(otherRoom)'><conference xmlns='urn:xmpp:bookmarks:1' autojoin='true'/></item>"))

        let join = try await sentStanza(on: fixture.transports[0], containing: "to=\"\(otherRoom)/alice\"")
        #expect(join.hasPrefix("<presence"))
        await fixture.close()
    }

    @Test
    func `A bookmark whose auto-join is switched off has its room left`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()

        await fixture.transports[0].simulateReceive(bookmarksEvent("<item id='\(room)'><conference xmlns='urn:xmpp:bookmarks:1'/></item>"))

        let leave = try await sentStanza(on: fixture.transports[0], matching: { $0.contains("to=\"\(room)/alice\"") && $0.contains("type=\"unavailable\"") })
        #expect(leave.hasPrefix("<presence"))
        try await eventually { fixture.participants(in: room).isEmpty }
        await fixture.close()
    }

    @Test
    func `A retracted bookmark has its room left only where another device removed it`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn(remembering: rememberedRoom)
        let removal = Task { try await fixture.environment.bookmarksService.removeBookmark(jidString: room.description, accountID: fixture.accountID) }
        let retract = try await sentStanza(on: fixture.transports[0], containing: "<retract ")
        let retractID = try #require(extractIQID(from: retract))

        // The rooms are retracted in order, so the second room's leave follows whatever the first one's sends.
        await fixture.transports[0].simulateReceive(bookmarksEvent("<retract id='\(room)'/><retract id='\(rememberedRoom)'/>"))
        await fixture.transports[0].simulateReceive("<iq type='result' id='\(retractID)'/>")
        try await removal.value

        _ = try await sentStanza(on: fixture.transports[0], matching: { $0.contains("to=\"\(rememberedRoom)/alice\"") && $0.contains("type=\"unavailable\"") })
        let sent = await fixture.transports[0].sentBytes.map { String(decoding: $0, as: UTF8.self) }
        #expect(!sent.contains { $0.contains("to=\"\(room)/alice\"") && $0.contains("type=\"unavailable\"") })
        #expect(fixture.participants(in: room) == ["alice", "bob"])
        await fixture.close()
    }

    @Test
    func `A sign-in pass interrupted on a later fresh session is finished on its resumed stream too`() async throws {
        let fixture = RoomResumptionFixture(transports: [MockTransport(), MockTransport(), MockTransport()])
        try await fixture.signIn()
        try await fixture.drop(fixture.transports[0])
        try await fixture.reconnectFresh(on: fixture.transports[1])
        _ = try await sentStanza(on: fixture.transports[1], containing: XMPPNamespaces.bookmarks2)
        try await fixture.drop(fixture.transports[1])

        try await fixture.resume(on: fixture.transports[2])

        _ = try await sentStanza(on: fixture.transports[2], containing: XMPPNamespaces.bookmarks2)
        await fixture.close()
    }

    @Test
    func `A room the account was removed from during the drop shows nobody after the resume`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        try await fixture.drop(fixture.transports[0])
        let removed = RoomMembership.removed(RoomRemoval(kind: .kicked, actor: nil, reason: nil))

        let replay = occupantPresence("carol") + occupantPresence("alice", type: "unavailable", statusCodes: [110, 307])
        try await fixture.resume(on: fixture.transports[1], replaying: replay) {
            // The account is not connected again until the resume is announced, so the room service is read directly.
            try await eventually { fixture.chat.roomService.membership(forRoomJIDString: room.description, accountID: fixture.accountID) == removed }
            #expect(fixture.participants(in: room).isEmpty)
        }

        try await eventually { fixture.membership(of: room) == removed }
        #expect(fixture.participants(in: room).isEmpty)
        await fixture.close()
    }

    @Test
    func `A room the account was removed from before a drop still reads removed once the stream resumes`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        let removed = RoomMembership.removed(RoomRemoval(kind: .kicked, actor: nil, reason: nil))
        await fixture.transports[0].simulateReceive(occupantPresence("alice", type: "unavailable", statusCodes: [110, 307]))
        try await eventually { fixture.membership(of: room) == removed }

        try await fixture.drop(fixture.transports[0])
        #expect(fixture.chat.roomService.membership(forRoomJIDString: room.description, accountID: fixture.accountID) == removed)
        try await fixture.resume(on: fixture.transports[1])

        try await eventually { fixture.membership(of: room) != nil }
        #expect(fixture.membership(of: room) == removed)
        await fixture.close()
    }

    @Test
    func `Room actions wait for the bookmarks again after a drop, until the resume or the next sign-in has settled them`() async throws {
        let fixture = RoomResumptionFixture(transports: [MockTransport(), MockTransport(), MockTransport()])
        try await fixture.signIn()
        let bookmarks = fixture.environment.bookmarksService
        let accountID = fixture.accountID
        try #require(bookmarks.isBookmarkListSettled(accountID: accountID))

        try await fixture.drop(fixture.transports[0])
        try await eventually { !bookmarks.isBookmarkListSettled(accountID: accountID) }
        try await fixture.resume(on: fixture.transports[1])
        try await eventually { bookmarks.isBookmarkListSettled(accountID: accountID) }

        try await fixture.drop(fixture.transports[1])
        try await eventually { !bookmarks.isBookmarkListSettled(accountID: accountID) }
        try await fixture.reconnectFresh(on: fixture.transports[2])
        // The new session's bookmark fetch is not answered yet.
        _ = try await sentStanza(on: fixture.transports[2], containing: XMPPNamespaces.bookmarks2)
        #expect(!bookmarks.isBookmarkListSettled(accountID: accountID))
        try await answerBookmarksFetch(on: fixture.transports[2], autoJoin: [room])
        try await eventually { bookmarks.isBookmarkListSettled(accountID: accountID) }
        await fixture.close()
    }

    @Test
    func `A message to a room the user has left is refused and nothing goes out`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        let transport = fixture.transports[0]
        try await fixture.chat.leaveRoom(jid: room, accountID: fixture.accountID)

        await #expect {
            try await fixture.chat.sendGroupMessage(to: room, body: "Too late", accountID: fixture.accountID)
        } throws: { error in
            if case ChatService.ChatServiceError.notInRoom(room) = error { true } else { false }
        }

        let sent = await transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
        #expect(!sent.contains { $0.contains("Too late") })
        #expect(try await fixture.storedBodies(in: room).contains("Too late") == false)
        await fixture.close()
    }

    @Test
    func `A self-ping failure handled after the room was left does not join it again`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        let transport = fixture.transports[0]
        let joinsBefore = await fixture.joins(of: room, on: transport)

        try await fixture.chat.leaveRoom(jid: room, accountID: fixture.accountID)
        await fixture.chat.handleEvent(.mucSelfPingFailed(room: room, reason: .notJoined), accountID: fixture.accountID)

        #expect(await fixture.joins(of: room, on: transport) == joinsBefore)
        #expect(fixture.membership(of: room) == .notJoined)
        await fixture.close()
    }

    @Test
    func `A Leave that lands while a self-ping rejoin waits for the room's features stands`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        let transport = fixture.transports[0]
        let chat = fixture.chat
        let accountID = fixture.accountID
        let joinsBefore = await fixture.joins(of: room, on: transport)
        await transport.blockSends { $0.contains(XMPPNamespaces.discoInfo) && $0.contains("to=\"\(room)\"") }

        let rejoin = Task { await chat.handleEvent(.mucSelfPingFailed(room: room, reason: .notJoined), accountID: accountID) }
        await transport.waitForBlockedSend()
        try await chat.leaveRoom(jid: room, accountID: accountID)
        await transport.releaseBlockedSends()
        await rejoin.value

        #expect(await fixture.joins(of: room, on: transport) == joinsBefore)
        #expect(fixture.membership(of: room) == .notJoined)
        await fixture.close()
    }

    @Test
    func `A self-ping rejoin reads as joining until the room answers, and as not joined when it cannot be sent`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        let transport = fixture.transports[0]
        let chat = fixture.chat
        let accountID = fixture.accountID
        await transport.clearSentBytes()

        await chat.handleEvent(.mucSelfPingFailed(room: room, reason: .notJoined), accountID: accountID)
        #expect(fixture.membership(of: room) == .joining)
        try await fixture.completeJoin(of: room, on: transport)
        try await eventually { fixture.membership(of: room) == .joined }

        await transport.blockSends { $0.hasPrefix("<presence") && $0.contains("to=\"\(room)/alice\"") }
        let rejoin = Task { await chat.handleEvent(.mucSelfPingFailed(room: room, reason: .notJoined), accountID: accountID) }
        await transport.waitForBlockedSend()
        #expect(fixture.membership(of: room) == .joining)
        await transport.failBlockedSends(with: XMPPClientError.notConnected)
        await rejoin.value

        #expect(fixture.membership(of: room) == .notJoined)
        await fixture.close()
    }

    @Test
    func `A join pending across a resume reads as joining until the room answers`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.connectFresh(on: fixture.transports[0])
        try await answerBookmarksFetch(on: fixture.transports[0], autoJoin: [])
        try await fixture.awaitSignInPass()
        try await fixture.chat.joinRoom(jid: otherRoom, nickname: "alice", accountID: fixture.accountID)
        _ = try await sentStanza(on: fixture.transports[0], containing: "to=\"\(otherRoom)/alice\"")
        try await fixture.drop(fixture.transports[0])

        try await fixture.resume(on: fixture.transports[1])

        try await eventually { fixture.membership(of: otherRoom) == .joining }
        await fixture.transports[1].simulateReceive(occupantPresence("alice", in: otherRoom, statusCodes: [110]))
        try await eventually { fixture.membership(of: otherRoom) == .joined }
        await fixture.close()
    }

    // MARK: Auto-join lost to a drop

    @Test
    func `An auto-join bookmark pushed during the drop has its room joined once the stream resumes`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        try await fixture.drop(fixture.transports[0])

        let push = bookmarksEvent("<item id='\(otherRoom)'><conference xmlns='urn:xmpp:bookmarks:1' autojoin='true'/></item>")
        try await fixture.resume(on: fixture.transports[1], replaying: push)

        let join = try await sentStanza(on: fixture.transports[1], containing: "to=\"\(otherRoom)/alice\"")
        #expect(join.hasPrefix("<presence"))
        await fixture.close()
    }

    @Test
    func `An auto-join refused by a client tearing down is joined once on the resumed stream`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await fixture.transports[0].installDisconnectGate(entered: entered, release: release)
        await fixture.transports[0].simulateDisconnect()
        // The client is tearing down, and the account still counts as connected until it has finished.
        try #require(try await boundedOutcome { await entered.wait() } != nil)

        await fixture.environment.bookmarksService.handleEvent(fixture.autojoinPush(of: otherRoom), accountID: fixture.accountID)
        #expect(await fixture.joins(of: otherRoom, on: fixture.transports[0]) == 0)
        await release.signal()
        try await fixture.awaitDropped()
        try await fixture.resume(on: fixture.transports[1])

        _ = try await sentStanza(on: fixture.transports[1], containing: "to=\"\(otherRoom)/alice\"")
        try await fixture.syncAfterResume()
        #expect(await fixture.joins(of: otherRoom, on: fixture.transports[1]) == 1)
        await fixture.close()
    }

    @Test
    func `An auto-join lost before a fresh connect is joined once, by the sign-in pass`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        try await fixture.drop(fixture.transports[0])
        await fixture.environment.bookmarksService.handleEvent(fixture.autojoinPush(of: otherRoom), accountID: fixture.accountID)

        try await fixture.reconnectFresh(on: fixture.transports[1])
        try await answerBookmarksFetch(on: fixture.transports[1], autoJoin: [room, otherRoom])
        try await fixture.awaitSignInPass()

        #expect(await fixture.joins(of: otherRoom, on: fixture.transports[1]) == 1)
        await fixture.close()
    }

    @Test
    func `An auto-join bookmark lost to the drop is not joined where auto-join is off`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        fixture.environment.bookmarksService.autoJoinEnabled = false
        try await fixture.drop(fixture.transports[0])

        let push = bookmarksEvent("<item id='\(otherRoom)'><conference xmlns='urn:xmpp:bookmarks:1' autojoin='true'/></item>")
        try await fixture.resume(on: fixture.transports[1], replaying: push)
        try await fixture.syncAfterResume()

        #expect(await fixture.joins(of: otherRoom, on: fixture.transports[1]) == 0)
        await fixture.close()
    }

    @Test(arguments: [false, true])
    func `A lost auto-join is joined on the resume unless its bookmark was retracted first`(retracted: Bool) async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        try await fixture.drop(fixture.transports[0])
        // Handled while the account is offline, the push's join is lost to the connection and waits for the resume.
        let bookmarks = fixture.environment.bookmarksService
        await bookmarks.handleEvent(fixture.autojoinPush(of: otherRoom), accountID: fixture.accountID)
        if retracted {
            let retraction = try XMPPEvent.pepItemsRetracted(from: #require(BareJID.parse(testJIDString)), node: XMPPNamespaces.bookmarks2, itemIDs: [otherRoom.description])
            await bookmarks.handleEvent(retraction, accountID: fixture.accountID)
        }

        try await fixture.resume(on: fixture.transports[1])
        try await fixture.syncAfterResume()
        if !retracted {
            _ = try await sentStanza(on: fixture.transports[1], containing: "to=\"\(otherRoom)/alice\"")
        }

        #expect(await fixture.joins(of: otherRoom, on: fixture.transports[1]) == (retracted ? 0 : 1))
        await fixture.close()
    }

    @Test
    func `An auto-join lost while a fresh client's sign-in pass runs is joined once in total`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        // The room's features are never sent, so its join waits for them.
        let push = Task { await fixture.environment.bookmarksService.handleEvent(fixture.autojoinPush(of: unansweredRoom), accountID: fixture.accountID) }
        _ = try await sentStanza(on: fixture.transports[0]) { $0.contains(XMPPNamespaces.discoInfo) && $0.contains("to=\"\(unansweredRoom)\"") }
        try await fixture.drop(fixture.transports[0])

        try await fixture.reconnectFresh(on: fixture.transports[1])
        await push.value
        try await answerBookmarksFetch(on: fixture.transports[1], autoJoin: [room, unansweredRoom])
        let disco = try await sentStanza(on: fixture.transports[1]) { $0.contains(XMPPNamespaces.discoInfo) && $0.contains("to=\"\(unansweredRoom)\"") }
        let discoID = try #require(extractIQID(from: disco))
        await fixture.transports[1].simulateReceive(
            "<iq type='result' id='\(discoID)' from='\(unansweredRoom)'><query xmlns='\(XMPPNamespaces.discoInfo)'/></iq>"
        )
        try await fixture.awaitSignInPass()

        #expect(await fixture.joins(of: unansweredRoom, on: fixture.transports[0]) + fixture.joins(of: unansweredRoom, on: fixture.transports[1]) == 1)
        await fixture.close()
    }

    @Test
    func `A leave completed on a resume is not repeated on the next one`() async throws {
        let fixture = RoomResumptionFixture(transports: [MockTransport(), MockTransport(), MockTransport()])
        try await fixture.signIn()
        try await fixture.drop(fixture.transports[0])
        await #expect(throws: ChatService.ChatServiceError.self) {
            try await fixture.chat.leaveRoom(jid: room, accountID: fixture.accountID)
        }
        try await fixture.resume(on: fixture.transports[1])
        _ = try await sentStanza(on: fixture.transports[1], containing: "type=\"unavailable\"")
        await fixture.transports[1].clearSentBytes()
        try await fixture.chat.joinRoom(jid: room, nickname: "alice", accountID: fixture.accountID)
        try await fixture.completeJoin(of: room, on: fixture.transports[1])
        try await fixture.drop(fixture.transports[1])

        try await fixture.resume(on: fixture.transports[2])
        try await eventually { fixture.participants(in: room) == ["alice", "bob"] }
        // A leave the resume completed would be among these tasks.
        for task in fixture.chat.takePendingTasks() {
            await task.value
        }

        let sent = await fixture.transports[2].sentBytes.map { String(decoding: $0, as: UTF8.self) }
        #expect(!sent.contains { $0.contains("type=\"unavailable\"") })
        await fixture.close()
    }

    @Test
    func `A leave the client refuses while it tears down is completed once the stream resumes`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await fixture.transports[0].installDisconnectGate(entered: entered, release: release)
        await fixture.transports[0].simulateDisconnect()
        // The client is tearing down, and the account still counts as connected until it has finished.
        try #require(try await boundedOutcome { await entered.wait() } != nil)

        await #expect(throws: XMPPClientError.self) {
            try await fixture.chat.leaveRoom(jid: room, accountID: fixture.accountID)
        }
        await release.signal()
        try await fixture.awaitDropped()
        try await fixture.resume(on: fixture.transports[1])

        let leave = try await sentStanza(on: fixture.transports[1], containing: "to=\"\(room)/alice\"")
        #expect(leave.hasPrefix("<presence") && leave.contains("type=\"unavailable\""))
        await fixture.close()
    }

    /// The server does not send the contacts' presence again on a resumed stream, so nothing would ask for it anew.
    @Test(arguments: [true, false])
    func `What a contact's device can do is known after a resume, and forgotten with a fresh session`(resumes: Bool) async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        try await fixture.receivePresenceOfCallTaker(on: fixture.transports[0])
        try await fixture.drop(fixture.transports[0])

        if resumes {
            try await fixture.resume(on: fixture.transports[1])
            try await eventually { fixture.takesCalls }
        } else {
            try await fixture.reconnectFresh(on: fixture.transports[1])
        }

        let caps = try #require(fixture.environment.accountService.capsModule(for: fixture.accountID))
        #expect((caps.features(of: .full(callTaker)) != nil) == resumes)
        await fixture.close()
    }

    @Test
    func `The production factory seeds the room, account, presence and capability modules with what a resume carries`() async throws {
        let fixture = RoomResumptionFixture()
        try await fixture.signIn()
        try await fixture.receivePresenceOfCallTaker(on: fixture.transports[0])
        // Another resource of the account without vCard avatar support is online.
        let presence = try #require(await fixture.environment.accountService.client(for: fixture.accountID)?.module(ofType: PresenceModule.self))
        await fixture.transports[0].simulateReceive("<presence from='\(testJIDString)/phone'/>")
        try await eventually { presence.withholdsOwnAvatar }
        try await fixture.drop(fixture.transports[0])
        try await fixture.resume(on: fixture.transports[1])
        let carried = try #require(await fixture.carried)
        let account = try #require(fixture.environment.accountService.accounts.first)

        let accountInfo = ServiceDiscoveryModule.InfoResult(identities: [], features: [XMPPNamespaces.stanzaID, XMPPNamespaces.mam])
        let resuming = StreamResumeContext(
            streamManagement: carried.streamManagement, rooms: carried.rooms, accountInfo: accountInfo, presence: carried.presence, caps: carried.caps
        )

        let (client, _) = await DefaultXMPPClientFactory().makeClient(
            account: account, secret: .password("secret"), resuming: resuming, requireTLSOverride: nil, services: ClientServices()
        )

        let occupancy = try #require(await client.module(ofType: MUCModule.self)?.roomOccupancies[room])
        #expect(Set(occupancy.occupants.map(\.nickname)) == ["alice", "bob"])
        #expect(await client.module(ofType: ServiceDiscoveryModule.self)?.knownAccountInfo?.features == accountInfo.features)
        #expect(await client.module(ofType: PresenceModule.self)?.withholdsOwnAvatar == true)
        #expect(await client.module(ofType: CapsModule.self)?.features(of: .full(callTaker)) != nil)
        await fixture.close()
    }

    /// The production factory hands the room module to the chat module, which reads from it who sent a room private
    /// chat's correction.
    @Test
    func `The production factory's chat module tells who sent a room private chat's correction`() async throws {
        let account = try Account(id: UUID(), jid: #require(BareJID.parse(testJIDString)), isEnabled: true, connectOnLaunch: false, createdAt: Date())
        let (client, _) = await DefaultXMPPClientFactory().makeClient(account: account, secret: .password("secret"), resuming: nil, requireTLSOverride: nil, services: ClientServices())
        let muc = try #require(await client.module(ofType: MUCModule.self))
        let chat = try #require(await client.module(ofType: ChatModule.self))
        let events = OSAllocatedUnfairLock<[XMPPEvent]>(initialState: [])
        let context = ModuleContext(
            sendStanza: { _, onAccepted in onAccepted?() },
            sendIQ: { iq, _ in
                guard iq.childElement?.namespace == XMPPNamespaces.discoInfo else { return nil }
                return discoInfoQuery(features: [XMPPNamespaces.occupantID])
            },
            emitEvent: { event in events.withLock { $0.append(event) } }, generateID: { "id-1" },
            connectedJID: { FullJID.parse("\(testJIDString)/ducko") }, domain: "example.com"
        )
        muc.setUp(context)
        chat.setUp(context)
        try await muc.joinRoom(room, nickname: "alice")
        var mucUser = DuckoXMPP.XMLElement(name: "x", namespace: XMPPNamespaces.mucUser)
        mucUser.addChild(DuckoXMPP.XMLElement(name: "item", attributes: ["affiliation": "member", "role": "participant"]))
        mucUser.addChild(DuckoXMPP.XMLElement(name: "status", attributes: ["code": "110"]))
        var selfPresence = DuckoXMPP.XMLElement(name: "presence", attributes: ["from": "\(room)/alice"])
        selfPresence.addChild(mucUser)
        try muc.handlePresence(XMPPPresence(element: selfPresence))
        var correction = XMPPMessage(type: .chat, to: .bare(account.jid), id: "p2")
        correction.from = try .full(#require(FullJID(bareJID: room, resourcePart: "bob")))
        correction.body = "hello"
        correction.element.addChild(DuckoXMPP.XMLElement(name: "replace", namespace: XMPPNamespaces.messageCorrect, attributes: ["id": "p1"]))
        correction.element.addChild(DuckoXMPP.XMLElement(name: "occupant-id", namespace: XMPPNamespaces.occupantID, attributes: ["id": "occupant-bob"]))

        try chat.handleMessage(correction)

        let authors = events.withLock { $0 }.compactMap { event -> RoomAuthorIdentity? in
            guard case let .messageCorrected(_, _, _, _, _, _, roomAuthor) = event else { return nil }
            return roomAuthor
        }
        #expect(authors.map(\.occupantID) == ["occupant-bob"])
    }
}

// MARK: - Stanzas

private func occupantPresence(_ nickname: String, in room: BareJID = room, type: String? = nil, statusCodes: [Int] = []) -> String {
    let typeAttribute = type.map { " type='\($0)'" } ?? ""
    let statuses = statusCodes.map { "<status code='\($0)'/>" }.joined()
    return """
    <presence from='\(room)/\(nickname)'\(typeAttribute)>\
    <x xmlns='http://jabber.org/protocol/muc#user'>\
    <item affiliation='member' role='participant'/>\(statuses)\
    </x>\
    </presence>
    """
}

private func groupMessage(from nickname: String, body: String, id: String? = nil) -> String {
    let idAttribute = id.map { " id='\($0)'" } ?? ""
    return "<message type='groupchat' from='\(room)/\(nickname)'\(idAttribute)><body>\(body)</body></message>"
}

/// A notification from the account's own bookmarks node carrying `items`.
private func bookmarksEvent(_ items: String) -> String {
    """
    <message from='\(testJIDString)'>\
    <event xmlns='http://jabber.org/protocol/pubsub#event'><items node='urn:xmpp:bookmarks:1'>\(items)</items></event>\
    </message>
    """
}

// MARK: - Fixture

/// A real `AppEnvironment` whose account drops and reconnects over one `MockTransport` per connection attempt.
@MainActor
private final class RoomResumptionFixture {
    struct ConnectFailure: Error {}

    let transports: [MockTransport]
    let environment: AppEnvironment
    private let store = MockPersistenceStore()
    private let transcripts = MockTranscriptStore()
    private let resumeGate = ResumeGate()
    private let factory: RoomResumeFactory
    private(set) var accountID = UUID()
    private var sessions = 0

    var chat: ChatService {
        environment.chatService
    }

    var bookmarks: [String] {
        environment.bookmarksService.bookmarks.map(\.jidString)
    }

    /// Each joinable room's disco#info lists `roomFeatures`. With `accountFeatures`, the client discovers the account,
    /// whose disco#info lists them on the first transport only.
    init(transports: [MockTransport] = [MockTransport(), MockTransport()], roomFeatures: [String] = [], accountFeatures: [String]? = nil) {
        self.transports = transports
        self.factory = RoomResumeFactory(transports: transports, gate: resumeGate, roomFeatures: roomFeatures, accountFeatures: accountFeatures)
        self.environment = AppEnvironment(store: store, transcripts: transcripts, credentialStore: MockCredentialStore(), clientFactory: factory)
    }

    func participants(in room: BareJID) -> [String] {
        chat.participants(forRoomJIDString: room.description, accountID: accountID).map(\.nickname).sorted()
    }

    func membership(of room: BareJID) -> RoomMembership? {
        chat.roomMembership(forRoomJIDString: room.description, accountID: accountID)
    }

    func joins(of room: BareJID, on transport: MockTransport) async -> Int {
        await transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            .count { $0.hasPrefix("<presence") && $0.contains("to=\"\(room)/alice\"") && !$0.contains("type=\"unavailable\"") }
    }

    /// The account's own notification of an auto-join bookmark for `room`.
    func autojoinPush(of room: BareJID) -> XMPPEvent {
        let conference = DuckoXMPP.XMLElement(name: "conference", namespace: XMPPNamespaces.bookmarks2, attributes: ["autojoin": "true"])
        return .pepItemsPublished(
            from: BareJID.parse(testJIDString)!, node: XMPPNamespaces.bookmarks2, items: [PEPItem(id: room.description, payload: conference)]
        )
    }

    /// Waits until the resumed stream is handled up to the bookmarks, then for a message sent after that to go out.
    func syncAfterResume() async throws {
        try await eventually { !self.bookmarks.isEmpty }
        try await chat.sendGroupMessage(to: room, body: "After the resume", accountID: accountID)
        _ = try await sentStanza(on: transports[1], containing: "After the resume")
    }

    func storedBodies(in room: BareJID) async throws -> [String] {
        try await storedMessages(in: room).map(\.body)
    }

    func storedMessages(in jid: BareJID, type: Conversation.ConversationType = .groupchat) async throws -> [ChatMessage] {
        let conversation = try await store.fetchConversation(jid: jid.description, type: type, accountID: accountID, importSourceJID: nil)
        guard let conversation else { return [] }
        return try await transcripts.fetchMessages(for: conversation.id, before: nil, limit: 50)
    }

    // MARK: Sessions

    /// Signs in on the first transport and lets the sign-in pass run to its end: it fetches an auto-join bookmark for
    /// `room` and joins it, then joins `remembered`. Bob is in every joined room.
    func signIn(remembering remembered: BareJID? = nil) async throws {
        try await connectFresh(on: transports[0], remembering: remembered)
        try await answerBookmarksFetch(on: transports[0], autoJoin: [room])
        try await completeJoin(of: room, on: transports[0])
        if let remembered {
            try await completeJoin(of: remembered, on: transports[0])
        }
        try await awaitSignInPass()
    }

    func connectFresh(on transport: MockTransport, remembering remembered: BareJID? = nil) async throws {
        accountID = try await environment.accountService.createAccount(jidString: testJIDString, host: "example.com", port: 5222, requireTLS: false)
        if let remembered {
            await store.addConversation(Conversation(
                id: UUID(), accountID: accountID, jid: remembered, type: .groupchat,
                isMuted: false, unreadCount: 0,
                roomNickname: "alice", rejoinsOnConnect: true, createdAt: Date()
            ))
        }
        let connection = Task { try await self.environment.accountService.connect(accountID: self.accountID, password: "secret") }
        await authenticate(on: transport, postAuthFeatures: testFeaturesBindWithSM)
        await bindSession(on: transport, sentBefore: 3)
        try await connection.value
        try await awaitConnected(accountID, on: environment.accountService)
    }

    /// Reconnects on `transport`, where the server rejects the resume and binds a fresh session.
    func reconnectFresh(on transport: MockTransport) async throws {
        let reconnect = Task { try await self.environment.accountService.connect(accountID: self.accountID, password: "secret") }
        await authenticate(on: transport, postAuthFeatures: testFeaturesBindWithSM)
        await transport.waitForSent(count: 4) // <resume> sent
        await transport.simulateReceive("<failed xmlns='urn:xmpp:sm:3'><item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></failed>")
        await bindSession(on: transport, sentBefore: 4)
        try await reconnect.value
        try await awaitConnected(accountID, on: environment.accountService)
    }

    /// Reconnects on `transport`, where the server resumes the stream and acknowledges everything the dropped client
    /// sent. `replay` arrives while the resume is parked ahead of `.streamResumed`, and `beforeAnnouncing` runs
    /// before it is let go.
    func resume(on transport: MockTransport, replaying replay: String = "", beforeAnnouncing: () async throws -> Void = {}) async throws {
        let reconnect = Task { try await self.environment.accountService.connect(accountID: self.accountID, password: "secret") }
        await authenticate(on: transport, postAuthFeatures: testFeaturesBindWithSM)
        await transport.waitForSent(count: 4) // <resume> sent
        let carried = try #require(await factory.lastResuming)
        await transport.simulateReceive("<resumed xmlns='urn:xmpp:sm:3' previd='room-session-\(sessions)' h='\(carried.streamManagement.outgoingCounter)'/>")
        try #require(try await boundedOutcome { await self.resumeGate.entered.wait() } != nil)
        if !replay.isEmpty {
            await transport.simulateReceive(replay)
        }
        try await beforeAnnouncing()
        await resumeGate.release.signal()
        try await reconnect.value
        try await awaitConnected(accountID, on: environment.accountService)
    }

    /// Whether `callTaker` is online and known to take calls.
    var takesCalls: Bool {
        environment.fileTransferService.contactFeatures.takesCalls(callTaker.bareJID, accountID: accountID)
    }

    /// Lets `callTaker` come online and prove what it advertises.
    func receivePresenceOfCallTaker(on transport: MockTransport) async throws {
        let features = [XMPPNamespaces.jingleRTPAudio, XMPPNamespaces.jingleICEUDP, XMPPNamespaces.jingleDTLS]
        let ver = CapsModule.generateVerificationString(identities: [], features: Set(features))
        await transport.answerDiscoInfo(of: callTaker.description, features: features)
        await transport.simulateReceive(
            "<presence from='\(callTaker)'><c xmlns='\(XMPPNamespaces.caps)' hash='sha-1' node='https://peer.example' ver='\(ver)'/></presence>"
        )
        try await eventually { self.takesCalls }
    }

    /// Cuts `transport`'s connection and waits until the dropped session's rooms are cleared.
    func drop(_ transport: MockTransport) async throws {
        await transport.simulateDisconnect()
        try await awaitDropped()
    }

    func awaitDropped() async throws {
        try await eventually { self.environment.accountService.client(for: self.accountID) == nil && self.participants(in: room).isEmpty }
    }

    /// What the account's latest client was built to take over.
    var carried: StreamResumeContext? {
        get async { await factory.lastResuming }
    }

    func isRemembered(_ room: BareJID) async throws -> Bool {
        try await store.fetchConversation(jid: room.description, type: .groupchat, accountID: accountID, importSourceJID: nil)?.rejoinsOnConnect ?? false
    }

    func close() async {
        await environment.accountService.disconnect(accountID: accountID)
        await environment.shutdown(within: .seconds(2))
    }

    private func bindSession(on transport: MockTransport, sentBefore count: Int) async {
        await bindAwaitingEnable(on: transport, sentBefore: count)
        sessions += 1
        await transport.simulateReceive("<enabled xmlns='urn:xmpp:sm:3' id='room-session-\(sessions)' max='300'/>")
    }

    // MARK: Sign-In Pass

    /// Completes the join of `room` that went out on `transport`, with bob already in the room. The user's own presence
    /// carries `statusCodes`.
    func completeJoin(of room: BareJID, on transport: MockTransport, statusCodes: [Int] = [110, 100]) async throws {
        _ = try await sentStanza(on: transport, containing: "to=\"\(room)/alice\"")
        await transport.simulateReceive(occupantPresence("bob", in: room) + occupantPresence("alice", in: room, statusCodes: statusCodes))
        try await eventually { self.participants(in: room) == ["alice", "bob"] }
    }

    /// Answers the sign-in pass's bookmarks fetch on `transport` with an error.
    func failBookmarksFetch(on transport: MockTransport) async throws {
        let fetch = try await sentStanza(on: transport, containing: XMPPNamespaces.bookmarks2)
        let id = try #require(extractIQID(from: fetch))
        await transport.simulateReceive("""
        <iq type='error' id='\(id)'>\
        <error type='wait'><internal-server-error xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error>\
        </iq>
        """)
    }

    func awaitSignInPass() async throws {
        try await eventually { self.environment.bookmarksService.completedSignInPass.contains(self.accountID) }
    }
}

/// Builds each client on the next transport, with fresh modules seeded from what the dropped client left behind.
private actor RoomResumeFactory: XMPPClientFactory {
    private let transports: [MockTransport]
    private let gate: ResumeGate
    private let roomFeatures: [String]
    private let accountFeatures: [String]?
    private var index = 0
    private(set) var lastResuming: StreamResumeContext?

    init(transports: [MockTransport], gate: ResumeGate, roomFeatures: [String], accountFeatures: [String]?) {
        self.transports = transports
        self.gate = gate
        self.roomFeatures = roomFeatures
        self.accountFeatures = accountFeatures
    }

    func makeClient(account: Account, secret: SignInSecret, resuming: StreamResumeContext?, requireTLSOverride: Bool?, services: ClientServices) async -> (XMPPClient, StreamManagementModule) {
        let transport = transports[index]
        let isFirstSignIn = index == 0
        index += 1
        lastResuming = resuming
        var builder = XMPPClientBuilder(domain: account.jid.domainPart, username: account.jid.localPart ?? "", secret: secret)
        builder.withTransport(transport)
        builder.withRequireTLS(false)
        builder.withAllowsPLAIN(true)
        let sm = StreamManagementModule(previousState: resuming?.streamManagement)
        builder.withModule(sm)
        builder.withInterceptor(sm)
        builder.withModule(MUCModule(resuming: resuming?.rooms))
        builder.withModule(PresenceModule(resuming: resuming?.presence))
        builder.withModule(CapsModule(resuming: resuming?.caps))
        if let accountFeatures {
            builder.withModule(ServiceDiscoveryModule(resuming: resuming?.accountInfo))
            if isFirstSignIn {
                await transport.answerDiscoInfo(of: account.jid.description, features: accountFeatures)
            }
        }
        let pep = PEPModule()
        pep.registerNotifyInterest(XMPPNamespaces.bookmarks2)
        builder.withModule(pep)
        builder.withModule(gate)
        // A requested disconnect waits for the server to acknowledge what was sent.
        await transport.ackSyncRequests(from: sm)
        for joinable in [room, otherRoom, rememberedRoom] {
            await transport.answerDiscoInfo(of: joinable.description, features: roomFeatures)
        }
        return await (builder.build(), sm)
    }
}
