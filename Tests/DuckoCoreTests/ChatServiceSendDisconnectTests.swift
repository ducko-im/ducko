import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// Ending a session on request settles the messages it still had on their way by what the server last acknowledged in
/// it, and leaves every other session's alone.
@MainActor
struct ChatServiceSendDisconnectTests {
    @Test(arguments: [true, false])
    func `A requested disconnect settles a message by the server's last acknowledgement`(isAcknowledged: Bool) async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory))
            try await harness.signIn()
            try await harness.send("Hello")

            try await harness.disconnect(acknowledging: isAcknowledged)

            // Read at once: a command that disconnects and exits has to have reported it by now.
            #expect(harness.unconfirmed == (isAcknowledged ? [] : ["Hello"]))
            #expect(try await harness.shownState(of: "Hello") == (isAcknowledged ? .sent : .unconfirmed))
            let reloaded = FileTranscriptStore(baseDirectory: directory)
            #expect(try await harness.stored("Hello", in: reloaded)?.mayNotHaveBeenSent == !isAcknowledged)
            await harness.close()
        }
    }

    @Test
    func `A requested disconnect after a session that cannot be resumed was lost leaves its message unconfirmed`() async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory))
            try await harness.signIn(.fresh(isResumable: false))
            try await harness.send("Hello")
            try await harness.drop()
            #expect(try await harness.shownState(of: "Hello") == .sending)

            await harness.accounts.disconnect(accountID: harness.accountID)

            #expect(harness.unconfirmed == ["Hello"])
            #expect(try await harness.shownState(of: "Hello") == .unconfirmed)
            await harness.close()
        }
    }

    @Test
    func `A requested disconnect after a refused resume whose sign-in failed leaves the message unconfirmed`() async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory), sessions: 2)
            try await harness.signIn()
            try await harness.send("Hello")
            try await harness.drop()
            try await harness.failSignIn(on: 1)
            #expect(try await harness.shownState(of: "Hello") == .sending)

            await harness.accounts.disconnect(accountID: harness.accountID)

            #expect(harness.unconfirmed == ["Hello"])
            #expect(try await harness.shownState(of: "Hello") == .unconfirmed)
            await harness.close()
        }
    }

    @Test(arguments: [true, false], [true, false])
    func `A session that closes while the next one sends settles only its own messages`(
        isFirstAcknowledged: Bool, isSecondAcknowledged: Bool
    ) async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory), sessions: 2)
            try await harness.signIn()
            try await harness.send("First")
            let entered = AsyncSemaphore()
            let release = AsyncSemaphore()
            await harness.transports[0].installDisconnectGate(entered: entered, release: release)
            await harness.answerClose(acknowledging: isFirstAcknowledged)
            let disconnecting = Task { await harness.accounts.disconnect(accountID: harness.accountID) }
            try #require(try await boundedOutcome(timeout: arrivalTimeout) { await entered.wait() } != nil)

            try await harness.signIn(on: 1)
            try await harness.send("Second")
            if isSecondAcknowledged {
                try await harness.acknowledge(1, on: 1)
                try await eventually { try await harness.stored("Second")?.deliveryState == .sent }
            }
            await release.signal()
            try #require(await boundedResult(of: disconnecting, timeout: arrivalTimeout) != nil)

            #expect(try await harness.shownState(of: "First") == (isFirstAcknowledged ? .sent : .unconfirmed))
            #expect(try await harness.shownState(of: "Second") == (isSecondAcknowledged ? .sent : .sending))
            #expect(harness.unconfirmed == (isFirstAcknowledged ? [] : ["First"]))
            try await harness.disconnect(from: 1, acknowledging: true)
            #expect(try await harness.shownState(of: "Second") == .sent)
            await harness.close()
        }
    }

    /// The other disconnect begins before quitting does, or just as quitting is about to end the same session, which it
    /// then finds gone.
    @Test(arguments: [true, false])
    func `Quitting waits for a session that is already closing and stores what the server acknowledged in it`(closesAhead: Bool) async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory))
            try await harness.signIn()
            try await harness.send("Hello")
            let hold = await harness.holdClose()
            await harness.answerClose(acknowledging: true)
            var disconnecting: Task<Void, Never>?
            if closesAhead {
                disconnecting = Task { await harness.accounts.disconnect(accountID: harness.accountID) }
                try #require(try await boundedOutcome(timeout: arrivalTimeout) { await hold.entered.wait() } != nil)
            } else {
                let purge = harness.accounts.onRequestedDisconnect
                harness.accounts.onRequestedDisconnect = { accountID in
                    harness.accounts.onRequestedDisconnect = purge
                    // Runs up to its first suspension at once, by which the session is taken from the account.
                    disconnecting = Task.immediate { await harness.accounts.disconnect(accountID: accountID) }
                    purge?(accountID)
                }
            }
            var hasBegun = false
            var hasQuit = false
            let quitting = Task {
                hasBegun = true
                await harness.accounts.disconnectAll()
                await harness.environment.shutdown(within: arrivalTimeout)
                hasQuit = true
            }
            try await eventually { hasBegun }
            if !closesAhead {
                try #require(try await boundedOutcome(timeout: arrivalTimeout) { await hold.entered.wait() } != nil)
            }
            await leaveTimeForUnwantedWork()
            #expect(!hasQuit)

            await hold.release.signal()

            try #require(await boundedResult(of: quitting, timeout: arrivalTimeout) != nil)
            let reloaded = FileTranscriptStore(baseDirectory: directory)
            #expect(try await harness.stored("Hello", in: reloaded)?.deliveryState == .sent)
            try #require(await boundedResult(of: #require(disconnecting), timeout: arrivalTimeout) != nil)
            await harness.close()
        }
    }

    @Test
    func `Quitting also waits for a session that starts closing while it waits for another`() async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory), sessions: 2)
            var closings: [Task<Void, Never>] = []
            let close = { (index: Int) in
                let hold = await harness.holdClose(of: index)
                await harness.answerClose(on: index, acknowledging: false)
                closings.append(Task { await harness.accounts.disconnect(accountID: harness.accountID) })
                try #require(try await boundedOutcome(timeout: arrivalTimeout) { await hold.entered.wait() } != nil)
                return hold
            }
            try await harness.signIn()
            let first = try await close(0)
            var hasBegun = false
            var hasQuit = false
            let quitting = Task {
                hasBegun = true
                await harness.accounts.disconnectAll()
                hasQuit = true
            }
            try await eventually { hasBegun }
            await leaveTimeForUnwantedWork()
            try await harness.signIn(on: 1)
            let second = try await close(1)

            await first.release.signal()

            try #require(await boundedResult(of: closings[0], timeout: arrivalTimeout) != nil)
            await leaveTimeForUnwantedWork()
            #expect(!hasQuit)
            await second.release.signal()
            try #require(await boundedResult(of: quitting, timeout: arrivalTimeout) != nil)
            await harness.close()
        }
    }

    // MARK: - Sending While Disconnecting

    @Test(arguments: SendRoute.allCases)
    func `A disconnect while a message is prepared refuses it and stores nothing`(route: SendRoute) async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory), encrypts: route.isEncrypted)
            try await harness.signIn()
            try await harness.joinRoom()
            let hold = OutgoingHold()
            await harness.environment.filterPipeline.register(hold)
            let sending = Task { try await harness.send("Hello", by: route) }
            try #require(try await boundedOutcome(timeout: arrivalTimeout) { await hold.entered.wait() } != nil)
            // The client still takes messages while its closing is parked.
            let closing = await harness.holdClose()
            await harness.answerClose(acknowledging: true)
            let disconnecting = Task { await harness.accounts.disconnect(accountID: harness.accountID) }
            try #require(try await boundedOutcome(timeout: arrivalTimeout) { await closing.entered.wait() } != nil)

            await hold.release.signal()

            let error = try await boundedFailure(of: sending, timeout: arrivalTimeout)
            #expect(error is ChatService.ChatServiceError)
            if !route.isEncrypted {
                #expect(isNotConnected(error))
            }
            #expect(try await harness.stored("Hello") == nil)
            #expect(harness.chat.outstandingSends[harness.accountID, default: [:]].isEmpty)
            await closing.release.signal()
            try #require(await boundedResult(of: disconnecting, timeout: arrivalTimeout) != nil)
            #expect(await !harness.hasSentMessage(on: 0))
            await harness.close()
        }
    }

    /// A room is left out: the user is in none of the new session's rooms yet, which refuses the message already.
    @Test(arguments: [SendRoute.direct, .encrypted, .privateChat], [true, false])
    func `A message prepared in a session that another one replaced is refused`(route: SendRoute, withStreamManagement: Bool) async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(
                transcripts: FileTranscriptStore(baseDirectory: directory), sessions: 2, encrypts: route.isEncrypted
            )
            let start: SessionStart = withStreamManagement ? .fresh() : .withoutStreamManagement
            try await harness.signIn(start)
            let hold = OutgoingHold()
            await harness.environment.filterPipeline.register(hold)
            let sending = Task { try await harness.send("Hello", by: route) }
            try #require(try await boundedOutcome(timeout: arrivalTimeout) { await hold.entered.wait() } != nil)
            try await harness.disconnect(acknowledging: true)
            try await harness.signIn(on: 1, start)

            await hold.release.signal()

            #expect(try await isNotConnected(boundedFailure(of: sending, timeout: arrivalTimeout)))
            #expect(try await harness.stored("Hello") == nil)
            #expect(await !harness.hasSentMessage(on: 1))
            await harness.close()
        }
    }

    /// How a session closes that is ended while a message is stored.
    enum Closing: CaseIterable {
        /// It takes the message, and the server acknowledges it.
        case acknowledged
        /// It takes the message, and the server does not answer.
        case unanswered
        /// It has closed before the message is stored.
        case finished
    }

    @Test(arguments: [SendRoute.direct, .privateChat, .room], Closing.allCases)
    func `A disconnect while a message is stored settles it by what the closing session answered`(route: SendRoute, closing: Closing) async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory))
            try await harness.signIn()
            try await harness.joinRoom()
            if route == .privateChat {
                // Its conversation is created ahead, so the write held below is the message's own.
                _ = try await harness.chat.openMUCPMConversation(roomJIDString: sendRoom.description, nickname: "carol", accountID: harness.accountID)
            }
            let entered = AsyncSemaphore()
            let release = AsyncSemaphore()
            await harness.store.installConversationWriteGate(entered: entered, release: release)
            let sending = Task { try await harness.send("Hello", by: route) }
            try #require(try await boundedOutcome(timeout: arrivalTimeout) { await entered.wait() } != nil)
            let hold = await harness.holdClose()
            await harness.answerClose(acknowledging: closing != .unanswered)
            let disconnecting = Task { await harness.accounts.disconnect(accountID: harness.accountID) }
            try #require(try await boundedOutcome(timeout: arrivalTimeout) { await hold.entered.wait() } != nil)

            if closing == .finished {
                await hold.release.signal()
                try #require(await boundedResult(of: disconnecting, timeout: arrivalTimeout) != nil)
                await release.signal()
                #expect(try await boundedFailure(of: sending, timeout: arrivalTimeout) != nil)
                #expect(try await harness.stored("")?.isRetracted == true)
                #expect(try await harness.stored("")?.mayNotHaveBeenSent == false)
            } else {
                await release.signal()
                try #require(await boundedResult(of: sending, timeout: arrivalTimeout)).get()
                await hold.release.signal()
                try #require(await boundedResult(of: disconnecting, timeout: arrivalTimeout) != nil)
                #expect(try await harness.shownState(of: "Hello") == (closing == .acknowledged ? .sent : .unconfirmed))
                #expect(harness.unconfirmed == (closing == .acknowledged ? [] : ["Hello"]))
            }
            await harness.close()
        }
    }

    @Test(arguments: [SendRoute.direct, .encrypted])
    func `A message stored in a session that another one replaced does not go out in the new one`(route: SendRoute) async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(
                transcripts: FileTranscriptStore(baseDirectory: directory), sessions: 2, encrypts: route.isEncrypted
            )
            try await harness.signIn()
            let entered = AsyncSemaphore()
            let release = AsyncSemaphore()
            await harness.store.installConversationWriteGate(entered: entered, release: release)
            let sending = Task { try await harness.send("Hello", by: route) }
            try #require(try await boundedOutcome(timeout: arrivalTimeout) { await entered.wait() } != nil)
            try await harness.disconnect(acknowledging: true)
            try await harness.signIn(on: 1)

            await release.signal()

            #expect(try await boundedFailure(of: sending, timeout: arrivalTimeout) != nil)
            #expect(await !harness.hasSentMessage(on: 1))
            #expect(try await harness.stored("")?.isRetracted == true)
            await harness.close()
        }
    }

    // MARK: - Certificates

    @Test(arguments: [true, false])
    func `Rejecting a changed certificate settles the session's messages as a disconnect does`(isAcknowledged: Bool) async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory), sessions: 2)
            try await harness.signIn()
            try await harness.send("Hello")
            await harness.answerClose(acknowledging: isAcknowledged)

            await harness.accounts.rejectNewCertificate(for: harness.accountID)

            #expect(try await harness.shownState(of: "Hello") == (isAcknowledged ? .sent : .unconfirmed))
            #expect(harness.unconfirmed == (isAcknowledged ? [] : ["Hello"]))
            // The next sign-in starts a session of its own rather than resuming the one the rejection ended.
            try await harness.signIn(on: 1)
            await harness.close()
        }
    }

    @Test
    func `Rejecting a changed certificate while the account waits to reconnect settles the lost session's messages`() async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory), sessions: 2)
            try await harness.signIn()
            try await harness.send("Hello")
            try await harness.drop()
            try #require(harness.accounts.connectionResources[harness.accountID]?.retryDue != nil)

            await harness.accounts.rejectNewCertificate(for: harness.accountID)

            #expect(harness.unconfirmed == ["Hello"])
            #expect(harness.accounts.connectionResources[harness.accountID] == nil)
            try await harness.signIn(on: 1)
            await harness.close()
        }
    }

    // MARK: - Slow and Failing Transcripts

    @Test
    func `A disconnect right after an acknowledgement waits until it is stored`() async throws {
        let (harness, release) = try await harnessWithHeldAcknowledgement()
        await harness.answerClose(acknowledging: true)
        var hasDisconnected = false
        let disconnecting = Task {
            await harness.accounts.disconnect(accountID: harness.accountID)
            hasDisconnected = true
        }
        try await eventually { await harness.transports[0].disconnectCount > 0 }
        await leaveTimeForUnwantedWork()
        #expect(!hasDisconnected)

        await release.signal()

        try #require(await boundedResult(of: disconnecting, timeout: arrivalTimeout) != nil)
        #expect(try await harness.stored("Hello")?.deliveryState == .sent)
        #expect(harness.unconfirmed.isEmpty)
        await harness.close()
    }

    @Test
    func `A shutdown waits until an acknowledgement still being stored is written`() async throws {
        let (harness, release) = try await harnessWithHeldAcknowledgement()
        // The shutdown cancels this one, which tells that it has begun.
        let cancelled = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        harness.environment.registerPendingTaskForTesting(cancelled)
        var hasShutDown = false
        let shutdown = Task {
            await harness.environment.shutdown(within: arrivalTimeout)
            hasShutDown = true
        }
        try await eventually { cancelled.isCancelled }
        await leaveTimeForUnwantedWork()
        #expect(!hasShutDown)

        await release.signal()

        try #require(await boundedResult(of: shutdown, timeout: arrivalTimeout) != nil)
        #expect(try await harness.stored("Hello")?.deliveryState == .sent)
        await harness.close()
    }

    @Test
    func `A disconnect whose acknowledgement cannot be stored still finishes and leaves the doubt stored`() async throws {
        struct WriteError: Error {}
        let transcripts = MockTranscriptStore()
        let harness = try await SendSessionHarness(transcripts: transcripts)
        try await harness.signIn()
        try await harness.send("Hello")
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await release.signal()
        await transcripts.installAmendmentGate(entered: entered, release: release, error: WriteError())

        try await harness.disconnect(acknowledging: true)

        try #require(try await boundedOutcome(timeout: arrivalTimeout) { await entered.wait() } != nil)
        #expect(try await harness.shownState(of: "Hello") == .sent)
        #expect(harness.unconfirmed.isEmpty)
        #expect(try await harness.stored("Hello")?.mayNotHaveBeenSent == true)
        await harness.close()
    }

    /// A second disconnect returns at once, while the first one's session is still closing.
    @Test
    func `Removing an account while its session closes leaves no transcript behind`() async throws {
        try await withTemporaryDirectory { directory in
            let harness = try await SendSessionHarness(transcripts: FileTranscriptStore(baseDirectory: directory))
            try await harness.signIn()
            try await harness.send("Hello")
            let conversationID = try #require(await harness.stored("Hello")).conversationID
            let hold = await harness.holdClose()
            await harness.answerClose(acknowledging: true)
            let disconnecting = Task { await harness.accounts.disconnect(accountID: harness.accountID) }
            try #require(try await boundedOutcome(timeout: arrivalTimeout) { await hold.entered.wait() } != nil)
            await harness.environment.removeAccount(harness.accountID, includeHistory: true)

            await hold.release.signal()
            try #require(await boundedResult(of: disconnecting, timeout: arrivalTimeout) != nil)

            let transcripts = FileTranscriptStore(baseDirectory: directory)
            #expect(try await transcripts.transcriptDays(for: conversationID).isEmpty)
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
            await harness.environment.shutdown(within: .seconds(2))
        }
    }

    /// A connected account whose message is acknowledged, with that acknowledgement's write held until `release` is
    /// signaled.
    private func harnessWithHeldAcknowledgement() async throws -> (harness: SendSessionHarness, release: AsyncSemaphore) {
        let transcripts = MockTranscriptStore()
        let harness = try await SendSessionHarness(transcripts: transcripts)
        try await harness.signIn()
        try await harness.send("Hello")
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await transcripts.installAmendmentGate(entered: entered, release: release)
        try await harness.acknowledge(1)
        try #require(try await boundedOutcome(timeout: arrivalTimeout) { await entered.wait() } != nil)
        return (harness, release)
    }

    private func isNotConnected(_ error: (any Error)?) -> Bool {
        if case ChatService.ChatServiceError.notConnected? = error { true } else { false }
    }
}
