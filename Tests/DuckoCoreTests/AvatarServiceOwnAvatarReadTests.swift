import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let photoA = AvatarPayloads.validPNGBase64
private let photoB = Data("another photo".utf8).base64EncodedString()
private let hashA = sha1Hex(Array(Data(base64Encoded: photoA) ?? Data()))
private let hashB = sha1Hex(Array(Data("another photo".utf8)))
private let staleHash = String(repeating: "0", count: 40)

private func isReset(_ presence: String) -> Bool {
    presence.contains("<x xmlns=\"\(XMPPNamespaces.vcardAvatarUpdate)\"/>")
}

extension AvatarServiceTests {
    /// The reads of the own vCard that sign-in, a resume and other resources' announcements lead to.
    @MainActor
    struct OwnAvatarReads {
        /// A connected account whose vCard holds `photo`, before its first read.
        private static func connect(
            photo: String? = photoA, accountInfo: AccountInfoAnswer = .pep
        ) async throws -> (PresenceModuleFixture, ScriptedAvatarServer) {
            try await connect(server: .init(photo: photo), accountInfo: accountInfo)
        }

        private static func connect(
            server behavior: ScriptedAvatarServer.Behavior, accountInfo: AccountInfoAnswer = .pep
        ) async throws -> (PresenceModuleFixture, ScriptedAvatarServer) {
            let fixture = try await connectWithPresenceModule(accountInfo: accountInfo)
            let server = ScriptedAvatarServer(behavior)
            await server.serve(on: fixture.transport1)
            return (fixture, server)
        }

        private static func metadata(id: String) throws -> XMPPEvent {
            try .pepItemsPublished(
                from: #require(BareJID.parse(testJIDString)), node: XMPPNamespaces.avatarMetadata, items: [avatarMetadataItem(id: id)]
            )
        }

        @Test(arguments: [true, false])
        func `resources announcing hashes while sign-in reads share at most one more read`(matching: Bool) async throws {
            let (fixture, server) = try await Self.connect()
            server.change { $0.vcardGet = .none }
            let signIn = Task { await fixture.signIn() }
            try await eventually { await fixture.ownVCardReads() == 1 }

            for number in 0 ..< 10 {
                try fixture.announce(.hash(matching ? hashA : String(repeating: "\(number)", count: 40)), from: "device-\(number)")
            }
            server.change { $0.vcardGet = .result }
            try await fixture.answerRead(1, photo: photoA)
            await signIn.value

            #expect(await fixture.ownVCardReads() == (matching ? 1 : 2))
            let broadcasts = await fixture.broadcasts()
            #expect(broadcasts.count == (matching ? 1 : 3))
            #expect(broadcasts.count(where: isReset) == (matching ? 0 : 1))
            #expect(broadcasts.last?.contains("<photo>\(hashA)</photo>") == true)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        @Test
        func `a picture another device sets during the sign-in read is the one kept`() async throws {
            let (fixture, server) = try await Self.connect()
            server.change { $0.vcardGet = .none }
            let signIn = Task { await fixture.signIn() }
            try await eventually { await fixture.ownVCardReads() == 1 }

            try fixture.announce(.hash(hashB))
            server.change { $0.vcardGet = .result; $0.photo = photoB }
            try await fixture.answerRead(1, photo: photoA)
            await signIn.value

            #expect(fixture.service.ownAvatarHash(for: fixture.accountID) == hashB)
            #expect(await fixture.broadcasts().last?.contains("<photo>\(hashB)</photo>") == true)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        @Test
        func `a hash that stays different is answered with one reset and one restoring presence`() async throws {
            let (fixture, server) = try await Self.connect()
            await fixture.signIn()
            let before = await fixture.broadcasts().count

            for _ in 0 ..< 5 {
                try fixture.announce(.hash(staleHash))
                await fixture.settle()
            }

            let sent = await fixture.broadcasts()[before...]
            #expect(sent.map(isReset) == [true, false])
            #expect(sent.last?.contains("<photo>\(hashA)</photo>") == true)

            server.change { $0.photo = photoB }
            try fixture.announce(.hash(hashB))
            await fixture.settle()
            #expect(fixture.service.ownAvatarHash(for: fixture.accountID) == hashB)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        @Test
        func `while reads fail each announcement costs one read and only the reset goes out`() async throws {
            let (fixture, server) = try await Self.connect()
            await fixture.signIn()
            server.change { $0.vcardGet = .error }
            let before = await fixture.broadcasts().count

            for reads in 2 ... 5 {
                try fixture.announce(.hash(staleHash))
                await fixture.settle()
                #expect(await fixture.ownVCardReads() == reads)
            }

            #expect(await fixture.broadcasts()[before...].map(isReset) == [true])
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        enum FailedRead: CaseIterable {
            case first, resume, metadata
        }

        @Test(arguments: FailedRead.allCases)
        func `after a failed read an announcement of the known hash reads again`(failed: FailedRead) async throws {
            let (fixture, server) = try await Self.connect()
            switch failed {
            case .first:
                server.change { $0.vcardGet = .error }
                await fixture.signIn()
            case .resume:
                await fixture.signIn()
                server.change { $0.vcardGet = .error }
                await fixture.deliver(.disconnected(.connectionLost("dropped")))
                try await fixture.deliver(.streamResumed(ownResource("ducko")))
            case .metadata:
                await fixture.signIn()
                server.change { $0.vcardGet = .error }
                try await fixture.deliver(Self.metadata(id: hashB))
            }
            server.change { $0.vcardGet = .result }
            let readsBefore = await fixture.ownVCardReads()

            try fixture.announce(.hash(hashA))
            await fixture.settle()

            #expect(await fixture.ownVCardReads() == readsBefore + 1)
            #expect(fixture.service.ownAvatarHash(for: fixture.accountID) == hashA)
            #expect(await fixture.broadcasts().last?.contains("<photo>\(hashA)</photo>") == true)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        @Test
        func `a change announced only during a read that fails is read afterwards`() async throws {
            let (fixture, server) = try await Self.connect()
            await fixture.signIn()
            server.change { $0.vcardGet = .none }
            try fixture.announce(.hash(staleHash))
            try await eventually { await fixture.ownVCardReads() == 2 }

            try fixture.announce(.hash(hashB))
            server.change { $0.vcardGet = .result; $0.photo = photoB }
            try await fixture.answerRead(2, photo: nil, fails: true)
            await fixture.settle()

            #expect(await fixture.ownVCardReads() == 3)
            #expect(fixture.service.ownAvatarHash(for: fixture.accountID) == hashB)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        /// The room was joined while the hash was withheld, so nothing but that presence tells it the hash.
        @Test(arguments: [false, true])
        func `the hash goes out again once the last resource without avatars leaves`(appearsDuringDrop: Bool) async throws {
            let (fixture, _) = try await Self.connect()
            await fixture.signIn()
            if appearsDuringDrop {
                await fixture.deliver(.disconnected(.connectionLost("dropped")))
                try fixture.announce(.unsupported)
                try await fixture.deliver(.streamResumed(ownResource("ducko")))
            } else {
                try fixture.announce(.unsupported)
            }
            await fixture.presenceService.setPresence(.away, message: nil, accountID: fixture.accountID)
            #expect(await fixture.broadcasts().last.map(isReset) == true)
            let mucModule = try #require(await fixture.client1.module(ofType: MUCModule.self))
            try await mucModule.rejoinRoom(#require(BareJID.parse("room@conference.example.com")), nickname: "alice")

            try fixture.announce(.offline)
            await fixture.settle()

            #expect(await fixture.broadcasts().last?.contains("<photo>\(hashA)</photo>") == true)
            let toRoom = await fixture.stanzas().last { $0.contains("to=\"room@conference.example.com/alice\"") }
            #expect(toRoom?.contains("<photo>\(hashA)</photo>") == true)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        /// The read's own presence still withholds the hash, so another one has to follow.
        @Test
        func `the hash goes out again when that resource leaves while a read's presence is written`() async throws {
            let (fixture, server) = try await Self.connect()
            await fixture.signIn()
            try fixture.announce(.unsupported)
            server.change { $0.photo = photoB }
            await fixture.transport1.blockSends { $0.contains("<presence") }
            try fixture.service.receiveAvatarEvent(Self.metadata(id: hashB), accountID: fixture.accountID)
            await fixture.transport1.waitForBlockedSend()

            try fixture.announce(.offline)
            await fixture.transport1.releaseBlockedSends()
            await fixture.settle()

            #expect(await fixture.broadcasts().last?.contains("<photo>\(hashB)</photo>") == true)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        /// The server answers the read before that resource replaces the picture and leaves.
        @Test(arguments: [false, true])
        func `a picture set by the last resource without avatars during a read is read once it leaves`(readFails: Bool) async throws {
            let (fixture, server) = try await Self.connect()
            await fixture.signIn()
            try fixture.announce(.unsupported)
            server.change { $0.vcardGet = .none }
            try fixture.service.receiveAvatarEvent(Self.metadata(id: staleHash), accountID: fixture.accountID)
            try await eventually { await fixture.ownVCardReads() == 2 }

            server.change { $0.vcardGet = .result; $0.photo = photoB }
            try fixture.announce(.offline)
            try await fixture.answerRead(2, photo: photoA, fails: readFails)
            await fixture.settle()

            #expect(await fixture.ownVCardReads() == 3)
            #expect(fixture.service.ownAvatarHash(for: fixture.accountID) == hashB)
            #expect(await fixture.broadcasts().last?.contains("<photo>\(hashB)</photo>") == true)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        /// A change of the own picture, held at the last request the server answers before it takes effect.
        enum OwnChange: CaseIterable {
            case publish, publishWithConversion, removal

            func isHeld(_ stanza: String) -> Bool {
                self == .publishWithConversion ? stanza.contains("<publish node=\"\(XMPPNamespaces.avatarMetadata)\"") : isVCardSet(stanza)
            }

            func hold(on server: ScriptedAvatarServer) {
                server.change {
                    if self == .publishWithConversion { $0.unansweredPublishes = [XMPPNamespaces.avatarMetadata] } else { $0.vcardSet = .none }
                }
            }

            @MainActor
            func start(on fixture: PresenceModuleFixture) -> Task<Void, any Error> {
                Task {
                    switch self {
                    case .publish, .publishWithConversion:
                        _ = try await fixture.service.publishAvatar(imageData: imageData(width: 2, height: 2, type: .png), accountID: fixture.accountID)
                    case .removal:
                        try await fixture.service.removeAvatar(accountID: fixture.accountID)
                    }
                }
            }
        }

        /// The server takes the change before that resource replaces the picture and leaves.
        @Test(arguments: OwnChange.allCases)
        func `a picture set by the last resource without avatars during an own change is read once that ends`(change: OwnChange) async throws {
            let (fixture, server) = try await Self.connect(accountInfo: change == .publishWithConversion ? .pepWithConversion : .pep)
            await fixture.signIn()
            try fixture.announce(.unsupported)
            let before = await fixture.broadcasts().count
            change.hold(on: server)
            let own = change.start(on: fixture)
            let id = try #require(try await extractIQID(from: sentStanza(on: fixture.transport1, matching: change.isHeld)))

            server.change { $0.photo = photoB }
            try fixture.announce(.offline)
            await fixture.transport1.simulateReceive("<iq type='result' id='\(id)'/>")
            try await own.value
            await fixture.settle()

            #expect(fixture.service.ownAvatarHash(for: fixture.accountID) == hashB)
            #expect(fixture.profileService.ownProfile(for: fixture.accountID)?.photoData == Data(base64Encoded: photoB))
            let sent = await fixture.broadcasts()[before...]
            #expect(sent.count == 1)
            #expect(sent.last?.contains("<photo>\(hashB)</photo>") == true)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        /// The read begins after that resource left, so its answer counts, although the change that began earlier replaces
        /// the picture it found.
        @Test(arguments: [OwnChange.publish, .removal])
        func `an own change stands when a read finds the old picture after the last resource without avatars left`(change: OwnChange) async throws {
            let (fixture, server) = try await Self.connect()
            await fixture.signIn()
            try fixture.announce(.unsupported)
            await fixture.transport1.blockSends { $0.contains("<presence") }
            try fixture.announce(.hash(staleHash), from: "laptop")
            await fixture.transport1.waitForBlockedSend()
            change.hold(on: server)
            let own = change.start(on: fixture)
            let vcardSet = try await sentStanza(on: fixture.transport1, matching: isVCardSet)
            let id = try #require(extractIQID(from: vcardSet))

            try fixture.announce(.offline)
            await fixture.transport1.releaseBlockedSends()
            await fixture.settle()
            #expect(await fixture.broadcasts().last?.contains("<photo>\(hashA)</photo>") == true)

            server.change { $0.photo = vcardSet.firstMatch(of: /<BINVAL>(.*)<\/BINVAL>/).map { String($0.1) } }
            await fixture.transport1.simulateReceive("<iq type='result' id='\(id)'/>")
            try await own.value
            await fixture.settle()

            let hash = fixture.service.ownAvatarHash(for: fixture.accountID)
            #expect((hash == nil) == (change == .removal))
            #expect(hash != hashA)
            #expect(await fixture.broadcasts().last?.contains(hash.map { "<photo>\($0)</photo>" } ?? "<photo/>") == true)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        /// After a failed read, only what happens later asks for another one.
        @Test
        func `the last resource without avatars leaving during a refused publish is noticed after a failed read`() async throws {
            let (fixture, server) = try await Self.connect(accountInfo: .pepWithConversion)
            await fixture.signIn()
            server.change { $0.vcardGet = .error; $0.unansweredPublishes = [XMPPNamespaces.avatarMetadata] }
            try fixture.announce(.unsupported)
            try await fixture.deliver(Self.metadata(id: hashB))
            let reads = await fixture.ownVCardReads()
            let publish = OwnChange.publishWithConversion.start(on: fixture)
            let id = try #require(try await extractIQID(from: sentStanza(on: fixture.transport1, matching: OwnChange.publishWithConversion.isHeld)))

            server.change { $0.vcardGet = .result; $0.photo = photoB }
            try fixture.announce(.offline)
            await fixture.transport1.simulateReceive(iqError(id: id, condition: "forbidden"))
            await #expect(throws: XMPPStanzaError.self) { try await publish.value }
            await fixture.settle()

            #expect(await fixture.ownVCardReads() == reads + 1)
            #expect(fixture.service.ownAvatarHash(for: fixture.accountID) == hashB)
            #expect(await fixture.broadcasts().last?.contains("<photo>\(hashB)</photo>") == true)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        @Test
        func `the last resource without avatars leaving while a failed read sends an owed presence is noticed`() async throws {
            let (fixture, server) = try await Self.connect()
            await fixture.signIn()
            try fixture.announce(.unsupported)
            fixture.service.accountsWithUnsentRoomPresence = [fixture.accountID]
            server.change { $0.vcardGet = .error }
            await fixture.transport1.blockSends { $0.contains("<presence") }
            try fixture.service.receiveAvatarEvent(Self.metadata(id: hashB), accountID: fixture.accountID)
            await fixture.transport1.waitForBlockedSend()

            server.change { $0.vcardGet = .result; $0.photo = photoB }
            try fixture.announce(.offline)
            await fixture.transport1.releaseBlockedSends()
            await fixture.settle()

            #expect(fixture.service.ownAvatarHash(for: fixture.accountID) == hashB)
            #expect(await fixture.broadcasts().last?.contains("<photo>\(hashB)</photo>") == true)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        @Test
        func `a publish that ends after its connection was replaced leaves the new one following other devices`() async throws {
            let (fixture, server) = try await Self.connect()
            await fixture.signIn()
            server.change { $0.vcardSet = .none }
            let publish = Task {
                try await fixture.service.publishAvatar(imageData: imageData(width: 2, height: 2, type: .png), accountID: fixture.accountID)
            }
            let id = try #require(try await extractIQID(from: sentStanza(on: fixture.transport1, matching: isVCardSet)))
            await fixture.deliver(.disconnected(.connectionLost("dropped")))
            try await fixture.deliver(.streamResumed(ownResource("ducko")))
            await fixture.transport1.simulateReceive("<iq type='result' id='\(id)'/>")
            _ = try await publish.value
            await fixture.settle()

            server.change { $0.photo = photoB }
            try await fixture.deliver(Self.metadata(id: hashB))

            #expect(fixture.service.ownAvatarHash(for: fixture.accountID) == hashB)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        /// A presence still being sent is no presence left unsent.
        @Test
        func `a read that fails while a publish tells the contacts repeats nothing`() async throws {
            let (fixture, server) = try await Self.connect(accountInfo: .pepWithConversion)
            await fixture.signIn()
            server.change { $0.vcardGet = .none }
            try fixture.announce(.hash(staleHash))
            try await eventually { await fixture.ownVCardReads() == 2 }
            let before = await fixture.broadcasts().count
            await fixture.transport1.blockSends { $0.contains("<presence") }
            let publish = Task {
                try await fixture.service.publishAvatar(imageData: imageData(width: 2, height: 2, type: .png), accountID: fixture.accountID)
            }
            await fixture.transport1.waitForBlockedSend()

            try await fixture.answerRead(2, photo: nil, fails: true)
            // A repeated presence would be held too, and the read with it.
            _ = try await boundedOutcome { await fixture.settle() }
            await fixture.transport1.releaseBlockedSends()
            _ = try await publish.value

            #expect(await fixture.broadcasts().count == before + 1)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        /// The client refuses what follows while it tears down, before the account stops counting as connected.
        @Test
        func `a room presence the tearing down client refuses stays unsent`() async throws {
            let (fixture, server) = try await Self.connect()
            await fixture.signIn()
            let mucModule = try #require(await fixture.client1.module(ofType: MUCModule.self))
            try await mucModule.rejoinRoom(#require(BareJID.parse("room@conference.example.com")), nickname: "alice")
            server.change { $0.photo = photoB }
            await fixture.transport1.blockSends { $0.contains("<photo>\(hashB)</photo>") }
            try fixture.service.receiveAvatarEvent(Self.metadata(id: hashB), accountID: fixture.accountID)
            await fixture.transport1.waitForBlockedSend()
            let entered = AsyncSemaphore(), release = AsyncSemaphore()
            await fixture.transport1.installDisconnectGate(entered: entered, release: release)
            await fixture.transport1.simulateDisconnect()
            try #require(try await boundedOutcome { await entered.wait() } != nil)

            await fixture.transport1.releaseBlockedSends()
            await fixture.settle()

            #expect(fixture.accountService.connectedClient(for: fixture.accountID) === fixture.client1)
            #expect(fixture.service.accountsWithUnsentRoomPresence == [fixture.accountID])
            await release.signal()
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        /// A fresh session joins its rooms anew, while a resume owes them the presence also when its read fails.
        @Test(arguments: [true, false])
        func `rooms the drop left out are told by a resume whose read fails, not by a fresh session`(resumes: Bool) async throws {
            let (fixture, server) = try await Self.connect()
            await fixture.signIn()
            fixture.service.accountsWithUnsentRoomPresence = [fixture.accountID]
            await fixture.deliver(.disconnected(.connectionLost("dropped")))
            server.change { $0.vcardGet = .error }
            let before = await fixture.broadcasts().count

            let session = try ownResource("ducko")
            await fixture.deliver(resumes ? .streamResumed(session) : .connected(session))

            #expect(await fixture.broadcasts().count == before + (resumes ? 1 : 0))
            #expect(fixture.service.accountsWithUnsentRoomPresence.isEmpty)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        /// The contacts got the new hash before the drop, so the resume finds nothing new in the vCard.
        @Test
        func `a drop between the contacts' presence and the rooms' has the resume tell the rooms`() async throws {
            let (fixture, server) = try await Self.connect()
            await fixture.signIn()
            let mucModule = try #require(await fixture.client1.module(ofType: MUCModule.self))
            try await mucModule.rejoinRoom(#require(BareJID.parse("room@conference.example.com")), nickname: "alice")
            func hashesSentToRoom() async -> Int {
                await fixture.stanzas().count { $0.contains("to=\"room@conference.example.com/alice\"") && $0.contains("<photo>\(hashB)</photo>") }
            }
            server.change { $0.photo = photoB }
            await fixture.transport1.blockSends { $0.contains("<photo>\(hashB)</photo>") && !$0.contains(" to=") }
            try fixture.service.receiveAvatarEvent(Self.metadata(id: hashB), accountID: fixture.accountID)
            await fixture.transport1.waitForBlockedSend()

            let connected = try #require(fixture.accountService.connectionStates[fixture.accountID])
            fixture.accountService.connectionStates[fixture.accountID] = .error("dropped")
            await fixture.transport1.releaseBlockedSends()
            await fixture.settle()
            #expect(await hashesSentToRoom() == 0)

            await fixture.deliver(.disconnected(.connectionLost("dropped")))
            fixture.accountService.connectionStates[fixture.accountID] = connected
            try await fixture.deliver(.streamResumed(ownResource("ducko")))
            #expect(await hashesSentToRoom() == 1)

            await fixture.deliver(.disconnected(.connectionLost("dropped")))
            try await fixture.deliver(.streamResumed(ownResource("ducko")))
            #expect(await hashesSentToRoom() == 1)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        /// Joins two rooms and returns their occupant addresses in the order a presence goes to them.
        private static func joinTwoRooms(_ fixture: PresenceModuleFixture) async throws -> (MUCModule, [JID]) {
            let mucModule = try #require(await fixture.client1.module(ofType: MUCModule.self))
            await fixture.transport1.answerDiscoInfo(of: "other@conference.example.com")
            for room in ["room", "other"] {
                try await mucModule.rejoinRoom(#require(BareJID.parse("\(room)@conference.example.com")), nickname: "alice")
            }
            return (mucModule, mucModule.joinedRoomFullJIDs)
        }

        private static func hashesSent(to room: JID, _ fixture: PresenceModuleFixture) async -> Int {
            await fixture.stanzas().count { $0.contains("to=\"\(room)\"") && $0.contains("<photo>\(hashB)</photo>") }
        }

        /// Stream management sends the presence the client took again.
        @Test
        func `a room presence whose write fails is not repeated and the next room is still told`() async throws {
            let (fixture, server) = try await Self.connect()
            await fixture.signIn()
            let (_, rooms) = try await Self.joinTwoRooms(fixture)
            server.change { $0.photo = photoB }
            await fixture.transport1.failNextSend(matching: "to=\"\(rooms[0])\"", error: XMPPClientError.notConnected)

            try await fixture.deliver(Self.metadata(id: hashB))

            #expect(await Self.hashesSent(to: rooms[0], fixture) == 0)
            #expect(await Self.hashesSent(to: rooms[1], fixture) == 1)
            #expect(fixture.service.accountsWithUnsentRoomPresence.isEmpty)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        /// A presence to the old address would ask the room for the old nickname, or join it again.
        @Test
        func `a room left while another is told gets no presence`() async throws {
            let (fixture, server) = try await Self.connect()
            await fixture.signIn()
            let (mucModule, rooms) = try await Self.joinTwoRooms(fixture)
            server.change { $0.photo = photoB }
            await fixture.transport1.blockSends { $0.contains(" to=") && $0.contains("<photo>\(hashB)</photo>") }
            try fixture.service.receiveAvatarEvent(Self.metadata(id: hashB), accountID: fixture.accountID)
            await fixture.transport1.waitForBlockedSend()

            try await mucModule.leaveRoom(rooms[1].bareJID)
            await fixture.transport1.releaseBlockedSends()
            await fixture.settle()

            #expect(await Self.hashesSent(to: rooms[0], fixture) == 1)
            #expect(await Self.hashesSent(to: rooms[1], fixture) == 0)
            #expect(fixture.service.accountsWithUnsentRoomPresence.isEmpty)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        /// The join went out before the picture changed, so the room does not know the hash yet.
        @Test
        func `a room that gives another nickname while another is told gets the presence there`() async throws {
            let (fixture, server) = try await Self.connect()
            await fixture.signIn()
            let (mucModule, rooms) = try await Self.joinTwoRooms(fixture)
            let assigned = try JID.full(#require(FullJID(bareJID: rooms[1].bareJID, resourcePart: "alice2")))
            server.change { $0.photo = photoB }
            await fixture.transport1.blockSends { $0.contains(" to=") && $0.contains("<photo>\(hashB)</photo>") }
            try fixture.service.receiveAvatarEvent(Self.metadata(id: hashB), accountID: fixture.accountID)
            await fixture.transport1.waitForBlockedSend()

            await fixture.transport1.simulateReceive(
                "<presence from='\(assigned)'><x xmlns='\(XMPPNamespaces.mucUser)'><item affiliation='none' role='participant'/>"
                    + "<status code='110'/><status code='210'/></x></presence>"
            )
            try await eventually { mucModule.joinedRoomFullJIDs.contains(assigned) }
            await fixture.transport1.releaseBlockedSends()
            await fixture.settle()

            #expect(await Self.hashesSent(to: rooms[0], fixture) == 1)
            #expect(await Self.hashesSent(to: rooms[1], fixture) == 0)
            #expect(await Self.hashesSent(to: assigned, fixture) == 1)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        /// The read's room presence is still being written when the publish cannot tell the rooms its new picture.
        @Test
        func `an older room presence that ends late leaves a newer one unsent`() async throws {
            let (fixture, server) = try await Self.connect(accountInfo: .pepWithConversion)
            await fixture.signIn()
            let mucModule = try #require(await fixture.client1.module(ofType: MUCModule.self))
            try await mucModule.rejoinRoom(#require(BareJID.parse("room@conference.example.com")), nickname: "alice")
            server.change { $0.photo = photoB }
            let isToRoom: @Sendable (String) -> Bool = { $0.contains(" to=") }
            await fixture.transport1.blockSends { $0.contains("<presence") && (isToRoom($0) || !$0.contains(hashB)) }
            try fixture.service.receiveAvatarEvent(Self.metadata(id: hashB), accountID: fixture.accountID)
            await fixture.transport1.waitForBlockedSend()
            let publish = OwnChange.publishWithConversion.start(on: fixture)
            try await eventually { await fixture.transport1.lastBlockedStanza.map(isToRoom) == false }

            let connected = try #require(fixture.accountService.connectionStates[fixture.accountID])
            fixture.accountService.connectionStates[fixture.accountID] = .error("dropped")
            await fixture.transport1.releaseBlockedSends { !isToRoom($0) }
            try await publish.value
            #expect(fixture.service.accountsWithUnsentRoomPresence == [fixture.accountID])
            await fixture.transport1.releaseBlockedSends()
            await fixture.settle()

            #expect(fixture.service.accountsWithUnsentRoomPresence == [fixture.accountID])
            fixture.accountService.connectionStates[fixture.accountID] = connected
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        @Test
        func `a picture another device sets during a publish is read once the publish ends`() async throws {
            let (fixture, server) = try await Self.connect()
            await fixture.signIn()
            server.change { $0.vcardSet = .none }
            let publish = Task {
                try await fixture.service.publishAvatar(imageData: imageData(width: 2, height: 2, type: .png), accountID: fixture.accountID)
            }
            let vcardSet = try await sentStanza(on: fixture.transport1, matching: isVCardSet)
            let id = try #require(extractIQID(from: vcardSet))
            let readsBefore = await fixture.ownVCardReads()

            server.change { $0.photo = photoB }
            try fixture.announce(.hash(hashB))
            await fixture.settle()
            #expect(await fixture.ownVCardReads() == readsBefore)
            await fixture.transport1.simulateReceive("<iq type='result' id='\(id)'/>")
            _ = try await publish.value
            await fixture.settle()

            #expect(await fixture.ownVCardReads() == readsBefore + 1)
            #expect(fixture.service.ownAvatarHash(for: fixture.accountID) == hashB)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        /// Servers send the empty metadata back and stamp an empty photo while the removal still runs.
        @Test
        func `what a removal makes the server announce resets nothing`() async throws {
            let (fixture, _) = try await Self.connect(server: .init(photo: photoA, unansweredDeletes: [XMPPNamespaces.avatarData]))
            await fixture.signIn()
            let before = await fixture.broadcasts().count
            let removal = Task { try await fixture.service.removeAvatar(accountID: fixture.accountID) }
            let deletion = try await sentStanza(on: fixture.transport1, matching: isDelete(of: XMPPNamespaces.avatarData))
            let id = try #require(extractIQID(from: deletion))

            let ownJID = try #require(BareJID.parse(testJIDString))
            let empty = PEPItem(id: "current", payload: DuckoXMPP.XMLElement(name: "metadata", namespace: XMPPNamespaces.avatarMetadata))
            fixture.service.receiveAvatarEvent(.pepItemsPublished(from: ownJID, node: XMPPNamespaces.avatarMetadata, items: [empty]), accountID: fixture.accountID)
            try fixture.announce(.hash(nil))
            await fixture.settle()
            #expect(await fixture.ownVCardReads() == 1)
            #expect(await fixture.broadcasts().count == before)
            await fixture.transport1.simulateReceive("<iq type='result' id='\(id)'/>")
            try await removal.value
            await fixture.settle()

            #expect(await fixture.broadcasts()[before...].map { $0.contains("<photo/>") } == [true])
            #expect(fixture.service.ownAvatarHash(for: fixture.accountID) == nil)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        @Test(arguments: [true, false])
        func `a read held past the end of its session changes nothing`(purged: Bool) async throws {
            let (fixture, server) = try await Self.connect()
            server.change { $0.vcardGet = .none }
            let signIn = Task { await fixture.signIn() }
            try await eventually { await fixture.ownVCardReads() == 1 }

            if purged {
                fixture.service.purgeAccount(fixture.accountID)
            } else {
                fixture.service.receiveAvatarEvent(.disconnected(.connectionLost("dropped")), accountID: fixture.accountID)
            }
            let next = Task { await fixture.signIn() }
            try await eventually { await fixture.ownVCardReads() == 2 }
            try await fixture.answerRead(1, photo: photoA)
            await signIn.value
            #expect(fixture.service.ownAvatarHash(for: fixture.accountID) == nil)
            #expect(await fixture.broadcasts().isEmpty)

            try await fixture.answerRead(2, photo: photoB)
            await next.value
            #expect(fixture.service.ownAvatarHash(for: fixture.accountID) == hashB)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        @Test
        func `a claim that arrives while the read's presence is written is acted on`() async throws {
            let (fixture, server) = try await Self.connect()
            await fixture.transport1.blockSends { $0.contains("<presence") }
            let signIn = Task { await fixture.signIn() }
            await fixture.transport1.waitForBlockedSend()

            server.change { $0.photo = photoB }
            try fixture.announce(.hash(hashB))
            await fixture.transport1.releaseBlockedSends()
            await signIn.value

            #expect(fixture.service.ownAvatarHash(for: fixture.accountID) == hashB)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        @Test(arguments: [true, false])
        func `a publication that completes during a read keeps its result`(publishes: Bool) async throws {
            let (fixture, server) = try await Self.connect(accountInfo: .pepWithConversion)
            await fixture.signIn()
            server.change { $0.vcardGet = .none }
            try fixture.announce(.hash(staleHash))
            try await eventually { await fixture.ownVCardReads() == 2 }
            server.change { $0.vcardGet = .result }

            var published: AvatarData?
            if publishes {
                published = try await fixture.service.publishAvatar(imageData: imageData(width: 2, height: 2, type: .png), accountID: fixture.accountID)
            } else {
                try await fixture.service.removeAvatar(accountID: fixture.accountID)
            }
            try await fixture.answerRead(2, photo: photoA)
            await fixture.settle()

            #expect(fixture.service.ownAvatarHash(for: fixture.accountID) == published?.hash)
            let photo = published.map { "<photo>\($0.hash)</photo>" } ?? "<photo/>"
            #expect(await fixture.broadcasts().last?.contains(photo) == true)
            #expect(fixture.profileService.ownProfile(for: fixture.accountID)?.photoData == published?.data)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        @Test
        func `own metadata naming the known hash in upper case reads nothing`() async throws {
            let (fixture, _) = try await Self.connect()
            await fixture.signIn()

            try await fixture.deliver(Self.metadata(id: hashA.uppercased()))

            #expect(await fixture.ownVCardReads() == 1)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        /// The contacts still hold the reset's presence, which carries no hash.
        @Test
        func `a drop during a reset has the resume send the unchanged hash again`() async throws {
            let (fixture, server) = try await Self.connect()
            await fixture.signIn()
            server.change { $0.vcardGet = .none }
            try fixture.announce(.hash(staleHash))
            try await eventually { await fixture.ownVCardReads() == 2 }
            #expect(await fixture.broadcasts().last.map(isReset) == true)

            fixture.service.receiveAvatarEvent(.disconnected(.connectionLost("dropped")), accountID: fixture.accountID)
            server.change { $0.vcardGet = .result }
            try await fixture.answerRead(2, photo: photoA)
            try await fixture.deliver(.streamResumed(ownResource("ducko")))

            #expect(await fixture.broadcasts().last?.contains("<photo>\(hashA)</photo>") == true)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        @Test
        func `an empty photo while no picture is known reads the vCard and sends no presence`() async throws {
            let (fixture, _) = try await Self.connect(photo: nil)
            await fixture.signIn()
            let before = await fixture.broadcasts().count

            try fixture.announce(.hash(nil))
            await fixture.settle()

            #expect(await fixture.ownVCardReads() == 2)
            #expect(await fixture.broadcasts().count == before)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }
    }
}
