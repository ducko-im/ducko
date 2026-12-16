import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let room = BareJID(localPart: "room", domainPart: "conference.example.com")!

@MainActor
struct ChatServiceAffiliationsTests {
    @Test func `the merged list orders everyone by rank and keeps an address on two lists at its higher rank`() async throws {
        let harness = try await AffiliationsHarness.connect(lists: [
            "owner": ["alice@example.com"],
            "admin": ["carol@example.com", "bob@example.com"],
            "member": ["dave@example.com", "bob@example.com"],
            "outcast": ["eve@example.com", "dave@example.com"]
        ])

        let items = try await harness.chatService.getAllAffiliations(inRoomJIDString: room.description, accountID: harness.accountID)

        #expect(items.map(\.jidString) == ["alice@example.com", "bob@example.com", "carol@example.com", "dave@example.com", "eve@example.com"])
        #expect(items.map(\.affiliation) == [.owner, .admin, .admin, .member, .outcast])
        await harness.disconnect()
    }

    @Test func `a failing list query fails the whole merge`() async throws {
        let harness = try await AffiliationsHarness.connect(lists: ["owner": ["alice@example.com"]], refusing: "outcast")

        await #expect(throws: XMPPStanzaError.self) {
            try await harness.chatService.getAllAffiliations(inRoomJIDString: room.description, accountID: harness.accountID)
        }
        await harness.disconnect()
    }

    @Test func `the visible listing leaves out a list the room refuses as forbidden and names it`() async throws {
        let harness = try await AffiliationsHarness.connect(
            lists: ["owner": ["alice@example.com"], "member": ["dave@example.com"], "outcast": ["eve@example.com"]], refusing: "owner"
        )

        let listing = try await harness.chatService.getVisibleAffiliations(inRoomJIDString: room.description, accountID: harness.accountID)

        #expect(listing.items.map(\.jidString) == ["dave@example.com", "eve@example.com"])
        #expect(listing.refused == [.owner])
        await harness.disconnect()
    }
}

/// A connected account whose room answers each affiliation list query from `lists`, and refuses `refusing`'s.
@MainActor
private struct AffiliationsHarness {
    let accountService: AccountService
    let chatService: ChatService
    let accountID: UUID
    let connection: Task<Void, any Error>

    static func connect(lists: [String: [String]], refusing refusedAffiliation: String? = nil) async throws -> AffiliationsHarness {
        let store = MockPersistenceStore()
        let transport = MockTransport()
        let refused = refusedAffiliation.map { [$0: "forbidden"] } ?? [:]
        await transport.autoReply { stanza in affiliationListReply(to: stanza, from: room.description, lists: lists, refusing: refused) }
        let accountService = makeAccountService(store: store, clientFactory: MockXMPPClientFactory(transport: transport, modules: [MUCModule()]))
        let chatService = ChatService(store: store, transcripts: MockTranscriptStore(), filterPipeline: MessageFilterPipeline())
        chatService.setAccountService(accountService)
        let accountID = try await accountService.createAccount(jidString: testJIDString, requireTLS: false)
        let (_, connection) = try await driveMockConnect(accountService, accountID: accountID, transport: transport)
        return AffiliationsHarness(accountService: accountService, chatService: chatService, accountID: accountID, connection: connection)
    }

    func disconnect() async {
        await accountService.disconnect(accountID: accountID)
        _ = await connection.result
    }
}
