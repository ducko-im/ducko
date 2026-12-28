import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let room = BareJID(localPart: "room", domainPart: "conference.example.com")!
private let otherRoom = BareJID(localPart: "other", domainPart: "conference.example.com")!
private let joinedRoom = BareJID(localPart: "joined", domainPart: "conference.example.com")!

@MainActor
struct ChatServiceCreatedRoomTests {
    @Test func `each join that creates a room calls onRoomCreated once`() async {
        let service = ChatService(store: MockPersistenceStore(), transcripts: MockTranscriptStore(), filterPipeline: MessageFilterPipeline())
        let accountID = UUID()
        var created: [String] = []
        service.onRoomCreated = { roomJID, createdOn in
            #expect(createdOn == accountID)
            created.append(roomJID)
        }

        await service.join(room, isNewlyCreated: true, accountID: accountID)
        await service.join(joinedRoom, isNewlyCreated: false, accountID: accountID)
        await service.join(otherRoom, isNewlyCreated: true, accountID: accountID)

        #expect(created == [room.description, otherRoom.description])
    }

    @Test(arguments: [false, true])
    func `a leave or teardown while the creating join is stored skips onRoomCreated`(wholeAccount: Bool) async throws {
        let store = MockPersistenceStore()
        let service = ChatService(store: store, transcripts: MockTranscriptStore(), filterPipeline: MessageFilterPipeline())
        let accountID = UUID()
        var created: [String] = []
        service.onRoomCreated = { roomJID, _ in created.append(roomJID) }
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await store.installConversationWriteGate(entered: entered, release: release)

        let joining = Task { await service.join(room, isNewlyCreated: true, accountID: accountID) }
        let parked = try await boundedOutcome { await entered.wait() }
        try #require(parked != nil, "the join never reached the conversation write")
        if wholeAccount {
            service.purgeAccount(accountID)
        } else {
            service.roomService.clearRoomState(for: room, accountID: accountID)
        }
        await release.signal()
        await joining.value

        #expect(created.isEmpty)
    }

    @Test func `newlyCreatedRooms lists every created room on every account`() async {
        let service = ChatService(store: MockPersistenceStore(), transcripts: MockTranscriptStore(), filterPipeline: MessageFilterPipeline())
        let accountA = UUID()
        let accountB = UUID()

        await service.join(room, isNewlyCreated: true, accountID: accountA)
        await service.join(room, isNewlyCreated: true, accountID: accountB)
        await service.join(joinedRoom, isNewlyCreated: false, accountID: accountA)

        let listed = Set(service.newlyCreatedRooms.map { "\($0.roomJID)|\($0.accountID)" })
        #expect(listed == ["\(room)|\(accountA)", "\(room)|\(accountB)"])
    }

    @Test(arguments: [true, false])
    func `a configuration the room accepts clears the created mark, and a refused one keeps it`(accepted: Bool) async throws {
        let harness = try await CreatedRoomHarness.connect(acceptingConfiguration: accepted)
        await harness.chatService.join(room, isNewlyCreated: true, accountID: harness.accountID)

        if accepted {
            try await harness.chatService.submitRoomConfig(jidString: room.description, fields: [], accountID: harness.accountID)
        } else {
            await #expect(throws: XMPPStanzaError.self) {
                try await harness.chatService.submitRoomConfig(jidString: room.description, fields: [], accountID: harness.accountID)
            }
        }

        #expect(harness.chatService.isRoomNewlyCreated(jidString: room.description, accountID: harness.accountID) == !accepted)
        await harness.disconnect()
    }
}

private extension ChatService {
    func join(_ room: BareJID, isNewlyCreated: Bool, accountID: UUID) async {
        let occupancy = RoomOccupancy(nickname: "me", occupants: [RoomOccupant(nickname: "me", affiliation: .owner, role: .moderator)], subject: nil)
        await handleEvent(.roomJoined(room: room, occupancy: occupancy, isNewlyCreated: isNewlyCreated), accountID: accountID)
    }
}

/// A connected account whose room accepts or refuses every configuration submitted to it.
@MainActor
private struct CreatedRoomHarness {
    let accountService: AccountService
    let chatService: ChatService
    let accountID: UUID
    let connection: Task<Void, any Error>

    static func connect(acceptingConfiguration accepted: Bool) async throws -> CreatedRoomHarness {
        let store = MockPersistenceStore()
        let transport = MockTransport()
        await transport.autoReply { stanza in reply(to: stanza, accepting: accepted) }
        let accountService = makeAccountService(store: store, clientFactory: MockXMPPClientFactory(transport: transport, modules: [MUCModule()]))
        let chatService = ChatService(store: store, transcripts: MockTranscriptStore(), filterPipeline: MessageFilterPipeline())
        chatService.setAccountService(accountService)
        let accountID = try await accountService.createAccount(jidString: testJIDString, requireTLS: false)
        let (_, connection) = try await driveMockConnect(accountService, accountID: accountID, transport: transport)
        return CreatedRoomHarness(accountService: accountService, chatService: chatService, accountID: accountID, connection: connection)
    }

    func disconnect() async {
        await accountService.disconnect(accountID: accountID)
        _ = await connection.result
    }

    /// The room's answer to any owner request, such as a configuration submit, or nil for anything else.
    private nonisolated static func reply(to stanza: String, accepting accepted: Bool) -> String? {
        guard stanza.hasPrefix("<iq"), stanza.contains("muc#owner"), let id = extractIQID(from: stanza) else { return nil }
        let from = " from=\"\(room)\""
        guard accepted else {
            return "<iq type=\"error\" id=\"\(id)\"\(from)><error type=\"modify\"><not-acceptable xmlns=\"urn:ietf:params:xml:ns:xmpp-stanzas\"/></error></iq>"
        }
        return "<iq type=\"result\" id=\"\(id)\"\(from)/>"
    }
}
