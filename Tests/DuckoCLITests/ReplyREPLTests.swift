import DuckoTestSupport
import DuckoXMPP
import Testing
@testable import DuckoCLI
@testable import DuckoCore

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

    /// The retraction comes after `/reply` picked the message, and waits behind another one as the reply is sent. Without it,
    /// the reply goes out.
    @Test(arguments: [false, true])
    func `a target retracted since is not answered`(isRetracted: Bool) async throws {
        let target = bobsChatMessage("m1", at: 0)
        try await withBobsChat(messages: [target]) { context, transport in
            let chatService = context.environment.chatService
            let bob = try #require(JID.parse("bob@example.com"))
            let release = AsyncSemaphore()
            await transport.clearSentBytes()
            let peer = ArrivalPeer(accountID: context.accountID, jid: bob.bareJID)
            _ = chatService.enqueueOperation(on: .arrivals(peer), accountID: context.accountID) { await release.wait() }
            if isRetracted {
                context.environment.accountService.onEvent?(.retraction(originalID: "m1", from: bob, messageType: .chat), context.accountID)
            }

            let reply = Task { await handleReplyREPLCommand("bob@example.com Yes", context: context) }
            await leaveTimeForUnwantedWork()
            await release.signal()
            await reply.value

            let sent = await transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            #expect(sent.contains { $0.contains(XMPPNamespaces.messageReply) } == !isRetracted)
            let stored = try await context.environment.transcripts.findMessage(id: target.id, conversationID: target.conversationID)
            #expect(stored?.isRetracted == isRetracted)
        }
    }
}
