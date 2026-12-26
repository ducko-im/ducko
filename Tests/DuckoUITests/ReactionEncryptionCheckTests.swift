import DuckoTestSupport
import Testing
@testable import DuckoUI

@MainActor
struct ReactionEncryptionCheckTests {
    /// Counts how often it is asked.
    private final class Asked {
        var count = 0
    }

    @Test func `the answer is kept for half a minute`() async {
        let check = ReactionEncryptionCheck()
        let asked = Asked()
        let start = ContinuousClock.now
        let question: ReactionEncryptionCheck.Question = {
            asked.count += 1
            return asked.count == 1
        }

        await check.refresh(at: start, question)
        await check.refresh(at: start + .seconds(30), question)
        #expect(asked.count == 1)
        #expect(check.goUnencrypted)

        await check.refresh(at: start + .seconds(31), question)
        #expect(asked.count == 2)
        #expect(!check.goUnencrypted)
    }

    @Test func `that a reaction was held back counts as read after a second`() {
        let check = ReactionEncryptionCheck()
        let start = ContinuousClock.now
        #expect(check.hasBeenRead(at: start))

        check.noteHeldBack(at: start)
        #expect(!check.hasBeenRead(at: start + .milliseconds(900)))
        #expect(check.hasBeenRead(at: start + .seconds(1)))

        check.noteHeldBack(isTextShown: true, at: start + .seconds(1))
        #expect(check.hasBeenRead(at: start + .seconds(1)))
        check.noteHeldBack(at: start + .seconds(2))
        #expect(!check.hasBeenRead(at: start + .seconds(2)))
    }

    @Test func `what a send found out counts over the answer to a question still running`() async throws {
        let check = ReactionEncryptionCheck()
        let release = AsyncSemaphore()
        let question = Task { await check.refresh { await release.wait(); return false } }
        try await eventually { check.isRunning }

        check.noteHeldBack()
        #expect(check.goUnencrypted)
        #expect(!check.isRunning)
        await release.signal()
        await question.value

        #expect(check.goUnencrypted)
    }

    @Test func `one question answers for all who ask while it runs`() async throws {
        let check = ReactionEncryptionCheck()
        let asked = Asked()
        let release = AsyncSemaphore()
        let question: ReactionEncryptionCheck.Question = {
            asked.count += 1
            await release.wait()
            return true
        }
        let first = Task { await check.refresh(question) }
        try await eventually { check.isRunning }
        let second = Task { await check.refresh(question) }
        let third = Task { await check.run(waitingAtMost: arrivalTimeout, question) }
        await leaveTimeForUnwantedWork()
        await release.signal()
        for task in [first, second, third] {
            #expect(try await boundedResult(of: task) != nil)
        }

        #expect(asked.count == 1)
        #expect(check.goUnencrypted)
    }

    @Test func `an answer after the wait is over still counts`() async throws {
        let check = ReactionEncryptionCheck()
        let release = AsyncSemaphore()

        await check.run(waitingAtMost: .milliseconds(10)) {
            await release.wait()
            return true
        }
        #expect(check.isRunning)
        #expect(!check.goUnencrypted)
        await release.signal()

        try await eventually { !check.isRunning }
        #expect(check.goUnencrypted)
    }
}
