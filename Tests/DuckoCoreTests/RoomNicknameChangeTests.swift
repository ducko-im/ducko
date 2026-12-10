import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let room = BareJID(localPart: "room", domainPart: "conference.example.com")!

@MainActor
struct RoomNicknameChangeTests {
    @Test
    func `A nickname another occupant holds is refused as in use`() async throws {
        let harness = await ActionHarness()
        try await harness.connect()
        try await harness.awaitSettled()
        try await harness.joinLeavingBookmark(room)
        let chatService = harness.environment.chatService
        let accountID = harness.accountID

        let change = Task {
            try await chatService.changeRoomNickname(jidString: room.description, newNickname: "bob", accountID: accountID)
        }
        let request = try await sentStanza(on: harness.transport, matching: {
            $0.hasPrefix("<presence") && $0.contains("to=\"\(room)/bob\"")
        })
        let id = try #require(extractIQID(from: request))
        await harness.transport.simulateReceive("""
        <presence from='\(room)/bob' type='error' id='\(id)'><error type='cancel'>\
        <conflict xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></presence>
        """)

        let error = await #expect(throws: ChatService.ChatServiceError.self) { try await change.value }
        if case .nicknameInUse(room)? = error {} else {
            Issue.record("Expected nicknameInUse, got \(String(describing: error))")
        }
        await harness.close()
    }
}
