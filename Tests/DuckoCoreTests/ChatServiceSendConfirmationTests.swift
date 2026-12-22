import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// A sent message shows as sent once its session's server acknowledged it, and may be lost when that session ended
/// without.
@MainActor
struct ChatServiceSendConfirmationTests {
    @Test(arguments: SendRoute.allCases)
    func `A message is on its way until the server acknowledges it`(route: SendRoute) async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory), encrypts: route.isEncrypted)
            try await harness.signIn()
            try await harness.joinRoom()

            try await harness.send("Hello", by: route)

            #expect(try await harness.shownState(of: "Hello") == .sending)
            try await harness.acknowledge(1)
            try await eventually { try await harness.stored("Hello")?.deliveryState == .sent }
            #expect(try await harness.shownState(of: "Hello") == .sent)
            #expect(harness.unconfirmed.isEmpty)
            await harness.close()
        }
    }

    /// The app ends without closing its sessions, so another run finds only what was stored.
    @Test
    func `After a crash an acknowledged message reads sent and any other may be lost`() async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory))
            try await harness.signIn()
            try await harness.send("First")
            try await harness.send("Second")
            try await harness.acknowledge(1)
            try await eventually { try await harness.stored("First")?.deliveryState == .sent }

            let reloaded = FileTranscriptStore(baseDirectory: directory)

            #expect(try await harness.stored("First", in: reloaded)?.mayNotHaveBeenSent == false)
            #expect(try await harness.stored("Second", in: reloaded)?.mayNotHaveBeenSent == true)
            await harness.close()
        }
    }

    @Test
    func `A resumed session's messages stay on their way until the server acknowledges them`() async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory), sessions: 2)
            try await harness.signIn()
            try await harness.send("Received")
            try await harness.send("Resent")

            try await harness.drop()
            #expect(try await harness.shownState(of: "Received") == .sending)
            try await harness.signIn(on: 1, .resumed(received: 1))

            try await eventually { try await harness.stored("Received")?.deliveryState == .sent }
            #expect(try await harness.shownState(of: "Resent") == .sending)
            try await harness.acknowledge(1, on: 1)
            try await eventually { try await harness.stored("Resent")?.deliveryState == .sent }
            #expect(harness.unconfirmed.isEmpty)
            await harness.close()
        }
    }

    @Test
    func `A refused resume settles each message by whether the server says it received it`() async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory), sessions: 2)
            try await harness.signIn()
            for body in ["First", "Second", "Third"] {
                try await harness.send(body)
            }
            try await harness.drop()
            let conversationID = try #require(await harness.stored("Third")).conversationID
            let revision = harness.chat.messagesRevisions[conversationID] ?? 0

            try await harness.signIn(on: 1, .refusedResume(received: 2))

            try await eventually { harness.unconfirmed == ["Third"] }
            try await eventually { try await harness.stored("Second")?.deliveryState == .sent }
            #expect(harness.chat.messagesRevisions[conversationID, default: 0] > revision)
            let reloaded = FileTranscriptStore(baseDirectory: directory)
            #expect(try await harness.stored("First", in: reloaded)?.deliveryState == .sent)
            #expect(try await harness.stored("Second", in: reloaded)?.deliveryState == .sent)
            #expect(try await harness.stored("Third", in: reloaded)?.mayNotHaveBeenSent == true)
            #expect(try await harness.shownState(of: "Third") == .unconfirmed)
            await harness.close()
        }
    }

    @Test(arguments: [true, false])
    func `Every message of a lost session is reported once a new session starts, oldest first`(isResumable: Bool) async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory), sessions: 2)
            try await harness.signIn(.fresh(isResumable: isResumable))
            for body in ["First", "Second", "Third"] {
                try await harness.send(body)
            }
            try await harness.drop()
            #expect(try await harness.shownState(of: "First") == .sending)
            #expect(harness.unconfirmed.isEmpty)

            try await harness.signIn(on: 1, isResumable ? .refusedResume(received: nil) : .fresh())

            try await eventually { harness.unconfirmed == ["First", "Second", "Third"] }
            await harness.close()
        }
    }

    @Test
    func `A session without stream management follows no message`() async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory))
            try await harness.signIn(.withoutStreamManagement)

            try await harness.send("Hello")

            #expect(try await harness.shownState(of: "Hello") == nil)
            #expect(harness.chat.outstandingSends[harness.accountID, default: [:]].isEmpty)
            try await harness.disconnect(acknowledging: false)
            #expect(harness.unconfirmed.isEmpty)
            await harness.close()
        }
    }

    @Test(arguments: SendRoute.allCases)
    func `A message whose send fails is retracted and no longer followed`(route: SendRoute) async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory), encrypts: route.isEncrypted)
            try await harness.signIn()
            try await harness.joinRoom()
            await harness.transports[0].failNextSend(matching: "<message", error: XMPPClientError.sendFailed("The connection was closed"))

            await #expect(throws: XMPPClientError.self) { try await harness.send("Hello", by: route) }

            let retracted = try #require(await harness.stored(""))
            #expect(retracted.isRetracted)
            #expect(retracted.sendState(live: harness.chat.liveSendState(messageID: retracted.id)) == nil)
            #expect(harness.chat.outstandingSends[harness.accountID, default: [:]].isEmpty)
            try await harness.disconnect(acknowledging: false)
            #expect(harness.unconfirmed.isEmpty)
            await harness.close()
        }
    }

    @Test(arguments: [true, false])
    func `A message whose storing fails halfway is retracted unsent, and never reads as read`(withStreamManagement: Bool) async throws {
        struct ReadError: Error {}
        try await withTemporaryDirectory { directory in
            let transcripts = FileTranscriptStore(baseDirectory: directory)
            let harness = try await SendSessionHarness(transcripts: transcripts)
            try await harness.signIn(withStreamManagement ? .fresh() : .withoutStreamManagement)
            let entered = AsyncSemaphore()
            let release = AsyncSemaphore()
            await harness.store.installConversationWriteGate(entered: entered, release: release)
            let sending = Task { try await harness.send("Hello") }
            try #require(try await boundedOutcome(timeout: arrivalTimeout) { await entered.wait() } != nil)
            // What is left of storing the message reads the conversations again.
            let written = try #require(await harness.stored("Hello"))
            await harness.store.setFetchConversationsError(ReadError())
            await release.signal()

            let error = try await boundedFailure(of: sending, timeout: arrivalTimeout)

            #expect(error is ReadError)
            await harness.store.setFetchConversationsError(nil)
            #expect(harness.chat.outstandingSends[harness.accountID, default: [:]].isEmpty)
            #expect(await !harness.hasSentMessage(on: 0))

            // A displayed marker covers every message up to the one it names.
            try await harness.send("Later")
            let later = try #require(await harness.stored("Later"))
            let revision = harness.chat.messagesRevisions[later.conversationID]
            try await harness.transports[0].simulateReceive(
                "<message from='\(sendContact)/phone' type='chat'><displayed xmlns='\(XMPPNamespaces.chatMarkers)' id='\(#require(later.stanzaID))'/></message>"
            )
            try await eventually { harness.chat.messagesRevisions[later.conversationID] != revision }

            #expect(try await harness.stored("Later")?.deliveryState == .read)
            let failed = try #require(await transcripts.findMessage(id: written.id, conversationID: written.conversationID))
            #expect(failed.isRetracted)
            #expect(failed.sendState(live: harness.chat.liveSendState(messageID: failed.id)) == nil)
            await harness.close()
        }
    }

    /// The transcript lags the acknowledgement, so until it is written only `liveSendState` shows the message as sent.
    /// The chat and an open History day both draw what is stored and what `liveSendState` says at the same moment.
    @Test
    func `An acknowledged message never shows as lost while the transcript is still being written`() async throws {
        let transcripts = MockTranscriptStore()
        let harness = try await SendSessionHarness(transcripts: transcripts)
        try await harness.signIn()
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await transcripts.installAmendmentGate(entered: entered, release: release)
        let conversation = try #require(await harness.store.fetchConversations(for: harness.accountID).first { $0.jid == sendContact })
        await harness.chat.selectConversation(conversation.id)
        let chat = harness.chat
        let shown = Task {
            var shown: [ChatMessage.SendState?] = []
            let changes = Observations { chat.messages.first.map { $0.sendState(live: chat.liveSendState(messageID: $0.id)) } }
            for await state in changes {
                guard let state else { continue }
                shown.append(state)
                if chat.messages.first?.deliveryState == .sent { break }
            }
            return shown
        }

        try await harness.send("Hello")
        let openDay = try #require(await harness.stored("Hello"))
        try await harness.acknowledge(1)
        try #require(try await boundedOutcome(timeout: arrivalTimeout) { await entered.wait() } != nil)

        #expect(try await harness.shownState(of: "Hello") == .sent)
        #expect(openDay.sendState(live: chat.liveSendState(messageID: openDay.id)) == .sent)
        await release.signal()
        let states = try #require(await boundedResult(of: shown, timeout: arrivalTimeout)).get()
        #expect(Set(states).isSubset(of: [.sending, .sent]))
        #expect(openDay.sendState(live: chat.liveSendState(messageID: openDay.id)) == .sent)
        await harness.close()
    }
}
