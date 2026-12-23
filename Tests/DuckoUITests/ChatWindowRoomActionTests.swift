import DuckoCore
import Testing
@testable import DuckoUI

@MainActor
struct ChatWindowRoomActionTests {
    @Test func `a topic that could not be sent says why`() async throws {
        let fixture = try await ChatWindowFixture.make(jidString: "room@conference.example.com", type: .groupchat)

        await fixture.windowState.setRoomSubject("Welcome")

        #expect(fixture.windowState.lastSendError == ChatService.ChatServiceError.notConnected(fixture.accountID).localizedDescription)
    }

    @Test func `a room action that succeeds takes away the error of an earlier one`() async throws {
        let windowState = try await ChatWindowFixture.make(jidString: "room@conference.example.com", type: .groupchat).windowState
        await windowState.setRoomSubject("Welcome")
        try #require(windowState.lastSendError != nil)

        await windowState.performRoomAction {}

        #expect(windowState.lastSendError == nil)
    }
}
