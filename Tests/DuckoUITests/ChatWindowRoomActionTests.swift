import DuckoCore
import Testing
@testable import DuckoUI

@MainActor
struct ChatWindowRoomActionTests {
    @Test func `a topic that could not be sent stays in the field and says why`() async throws {
        let fixture = try await ChatWindowFixture.make(jidString: "room@conference.example.com", type: .groupchat)
        let windowState = fixture.windowState
        windowState.startEditingTopic()
        windowState.topicDraft = "Welcome"

        await windowState.saveTopic()

        #expect(windowState.isEditingTopic)
        #expect(windowState.topicDraft == "Welcome")
        #expect(!windowState.isSavingTopic)
        #expect(windowState.lastSendError == ChatService.ChatServiceError.notConnected(fixture.accountID).localizedDescription)
    }

    @Test func `a room action that succeeds takes away the error of an earlier one`() async throws {
        let windowState = try await ChatWindowFixture.make(jidString: "room@conference.example.com", type: .groupchat).windowState
        await windowState.saveTopic()
        try #require(windowState.lastSendError != nil)

        await windowState.performRoomAction {}

        #expect(windowState.lastSendError == nil)
    }
}
