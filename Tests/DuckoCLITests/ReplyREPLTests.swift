import DuckoTestSupport
import DuckoXMPP
import Testing
@testable import DuckoCLI

/// `/reply` answers the newest recent message from the other side that can be replied to.
@MainActor
struct ReplyREPLTests {
    @Test func `retracted and undecryptable messages are skipped`() async throws {
        try await withBobsChat(messages: [
            bobsChatMessage("m1", at: 0), bobsChatMessage("m2", at: 1, undecryptable: true), bobsChatMessage("m3", at: 2, retracted: true)
        ]) { context, transport in
            await handleReplyREPLCommand("bob@example.com Yes", context: context)

            let reply = try await awaitSent(on: transport) { $0.hasPrefix("<message") && $0.contains(XMPPNamespaces.messageReply) }
            #expect(reply.contains("id=\"m1\""))
        }
    }
}
