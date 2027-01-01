import DuckoCore
import DuckoTestSupport
import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct NewChatSheetTests {
    /// Shows the container's request as the chat window's sheet does, which a window that is never on screen can't present.
    private struct Host: View {
        let container: ChatContainerState

        var body: some View {
            if let request = container.newChatRequest {
                NewChatSheet(request: request, container: container)
            }
        }
    }

    @Test func `a newer link's address replaces the one in a New Chat sheet that is up`() async throws {
        let environment = try await ChatWindowFixture.make(loads: false).environment
        let container = ChatContainerState(environment: environment, defaults: PreferencesFixture().defaults)
        container.newChat(address: "bob@example.com", draft: nil)
        let window = showInWindow(Host(container: container).environment(environment))
        let content = AccessibilityTree(of: window)
        defer {
            content.close()
            window.close()
        }
        try await eventually { content.value(of: "new-chat-jid-field") == "bob@example.com" }

        container.newChat(address: "carol@example.com", draft: nil)

        try await eventually { content.value(of: "new-chat-jid-field") == "carol@example.com" }
    }

    @Test func `Start Chat opens the chat with the request's text`() async throws {
        let fixture = try await ChatContainerStateTests.makeFixture()
        let container = fixture.container
        container.newChat(address: "bob@example.com", draft: RedactedText("Hello"))
        let window = showInWindow(Host(container: container).environment(fixture.environment))
        let content = AccessibilityTree(of: window)
        defer {
            content.close()
            window.close()
        }
        try await eventually { content.isEnabled("start-chat-button") == true }

        #expect(content.press("start-chat-button"))

        let key = ConversationKey(accountID: fixture.accountID, jid: "bob@example.com")
        try await eventually { container.selectedKey == key }
        #expect(container.state(for: key)?.draftText == "Hello")
    }
}
