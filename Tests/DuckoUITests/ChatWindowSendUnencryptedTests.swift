import Foundation
import Testing
@testable import DuckoUI

/// Which blocked send Send Unencrypted stands for, and what it leaves behind when it cannot send.
@MainActor
struct ChatWindowSendUnencryptedTests {
    /// The banner is gone by then, so the composer holds the only copy of the text.
    @Test func `a Send Unencrypted that fails keeps the text in the composer and says why`() async throws {
        let (fixture, _) = try await ChatWindowStateTests.tabBlockedByPlaintextRequest()
        let windowState = fixture.windowState
        await windowState.sendMessage("Hello", replyingTo: windowState.replyingTo)
        try #require(windowState.offersSendUnencrypted)
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)

        await windowState.confirmPlaintextAndSend()

        #expect(windowState.lastSendError != nil)
        #expect(!windowState.offersSendUnencrypted)
        #expect(windowState.draftText == "Hello")
    }

    /// The banner asks about the files then, so offering the earlier text would send that instead.
    @Test func `blocked files withdraw the Send Unencrypted of an earlier blocked text`() async throws {
        let (fixture, _) = try await ChatWindowStateTests.tabBlockedByPlaintextRequest()
        let windowState = fixture.windowState
        await windowState.sendMessage("Hello", replyingTo: windowState.replyingTo)
        try #require(windowState.offersSendUnencrypted)
        windowState.addAttachment(url: URL(fileURLWithPath: "/nonexistent/notes.txt"))

        await windowState.sendAttachments()

        #expect(windowState.plaintextRequest != nil)
        #expect(!windowState.offersSendUnencrypted)
    }
}
