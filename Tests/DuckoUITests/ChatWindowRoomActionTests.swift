import DuckoCore
import DuckoTestSupport
import DuckoXMPP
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

    /// A tab of a joined room with a topic typed and sent, which the room has not answered yet.
    private struct UnansweredTopic {
        static let topic = "Welcome"

        let fixture: ChatWindowFixture
        let session: MockServerSession
        let saving: Task<Void, Never>
        let stanzaID: String

        @MainActor
        static func sent() async throws -> UnansweredTopic {
            let (fixture, session) = try await ChatWindowStateTests.joinedRoomTab()
            let windowState = fixture.windowState
            windowState.startEditingTopic()
            windowState.topicDraft = topic
            let saving = Task { await windowState.saveTopic() }
            let stanzaID = try #require(try await extractIQID(from: session.next("<subject")))
            return UnansweredTopic(fixture: fixture, session: session, saving: saving, stanzaID: stanzaID)
        }

        func refuse() async {
            await session.transport.simulateReceive(
                "<message type='error' id='\(stanzaID)' from='room@conference.example.com'><error type='auth'>"
                    + "<forbidden xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/>"
                    + "<text xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'>Moderators only</text></error></message>"
            )
        }

        func accept() async {
            await session.transport.simulateReceive(
                "<message type='groupchat' from='room@conference.example.com/nick'><subject>\(Self.topic)</subject></message>"
            )
        }

        func disconnect() async {
            await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
        }
    }

    @Test func `a topic the room refuses stays in the field with the room's reason`() async throws {
        let sent = try await UnansweredTopic.sent()
        let windowState = sent.fixture.windowState

        await sent.refuse()

        try #require(try await boundedResult(of: sent.saving) != nil)
        #expect(windowState.isEditingTopic)
        #expect(windowState.topicDraft == UnansweredTopic.topic)
        #expect(!windowState.isSavingTopic)
        let refusal = XMPPStanzaError(errorType: .auth, condition: .forbidden, text: "Moderators only")
        #expect(windowState.lastSendError == refusal.localizedDescription)
        await sent.disconnect()
    }

    @Test func `a topic the room accepts closes the field`() async throws {
        let sent = try await UnansweredTopic.sent()
        let windowState = sent.fixture.windowState

        await sent.accept()

        try #require(try await boundedResult(of: sent.saving) != nil)
        #expect(!windowState.isEditingTopic)
        #expect(!windowState.isSavingTopic)
        #expect(windowState.lastSendError == nil)
        await sent.disconnect()
    }

    @Test func `a topic still unanswered when the connection ends closes the field`() async throws {
        let sent = try await UnansweredTopic.sent()
        let windowState = sent.fixture.windowState

        await sent.disconnect()

        try #require(try await boundedResult(of: sent.saving) != nil)
        #expect(!windowState.isEditingTopic)
        #expect(windowState.lastSendError == nil)
    }

    @Test func `until the room answers a topic, the field stays open and a second Save sends nothing`() async throws {
        let sent = try await UnansweredTopic.sent()
        let windowState = sent.fixture.windowState

        #expect(windowState.isSavingTopic)
        #expect(windowState.isEditingTopic)
        await windowState.saveTopic()
        #expect(windowState.isSavingTopic)

        await sent.accept()
        try #require(try await boundedResult(of: sent.saving) != nil)
        let stanzas = await sent.session.transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
        #expect(stanzas.count { $0.contains("<subject") } == 1)
        await sent.disconnect()
    }

    @Test func `a room action that succeeds takes away the error of an earlier one`() async throws {
        let windowState = try await ChatWindowFixture.make(jidString: "room@conference.example.com", type: .groupchat).windowState
        await windowState.saveTopic()
        try #require(windowState.lastSendError != nil)

        await windowState.performRoomAction {}

        #expect(windowState.lastSendError == nil)
    }
}
