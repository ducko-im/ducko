import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct MessageInputViewTests {
    @Test func `a draft put into an open chat tells the contact nothing until the user types`() async throws {
        let sendsChatStates = ChatPreferences.shared.enableChatStates
        defer { ChatPreferences.shared.enableChatStates = sendsChatStates }
        ChatPreferences.shared.enableChatStates = true
        let transport = MockTransport()
        let fixture = try await ChatWindowFixture.make(
            clientFactory: MockXMPPClientFactory(transport: transport, modules: [ChatModule(), ChatStatesModule()]), loads: false
        )
        let session = MockServerSession(transport: transport)
        try await session.connect(fixture.environment, accountID: fixture.accountID)
        let container = ChatContainerState(environment: fixture.environment, defaults: fixture.preferences.defaults)
        container.open("bob@example.com", accountID: fixture.accountID)
        let windowState = try #require(container.selectedState)
        let field = MessageFieldReference()
        await transport.clearSentBytes()

        let window = showInWindow(MessageInputView(windowState: windowState, reference: field).environment(fixture.environment))
        defer { window.close() }
        try await eventually { field.textView != nil }

        container.open("bob@example.com", accountID: fixture.accountID, draft: RedactedText("Hello"))
        try await eventually { field.textView?.string == "Hello" }
        await leaveTimeForUnwantedWork()
        #expect(await transport.sentBytes.allSatisfy { !String(decoding: $0, as: UTF8.self).contains("<composing") })

        let textView = try #require(field.textView)
        textView.insertText("!", replacementRange: NSRange(location: 5, length: 0))
        let typing = try await session.next("<composing")
        #expect(typing.contains("to=\"bob@example.com\""))
        #expect(windowState.draftText == "Hello!")
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
    }
}
