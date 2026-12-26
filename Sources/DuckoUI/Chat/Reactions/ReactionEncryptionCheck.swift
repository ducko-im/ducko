import DuckoCore
import Observation

/// Whether reactions in one chat go out in the clear although the chat or the message is encrypted, as last asked or as the
/// last send held back found out. The answer depends on the devices in the chat, so it serves every message, and is asked
/// for again rather than followed.
@MainActor @Observable
final class ReactionEncryptionCheck {
    typealias Question = @MainActor @Sendable () async -> Bool

    private static let validity: Duration = .seconds(30)
    /// How long the user needs to see that a reaction was held back, so that the second half of a double-click, or the next
    /// of several quick clicks, does not count as the answer to it.
    private static let readingTime: Duration = .seconds(1)

    /// False until something is known, and as known before while a question runs.
    private(set) var goUnencrypted = false
    private var running: Task<Void, Never>?
    @ObservationIgnored private var lastAsked: ContinuousClock.Instant?
    @ObservationIgnored private var lastHeldBack: ContinuousClock.Instant?

    var isRunning: Bool {
        running != nil
    }

    /// Asks when the last time is more than half a minute ago.
    func refresh(at now: ContinuousClock.Instant = .now, _ question: @escaping Question) async {
        if let lastAsked, now - lastAsked <= Self.validity { return }
        await run(at: now, question)
    }

    /// Asks, and waits for the answer no longer than `limit`. A later answer still counts.
    func run(waitingAtMost limit: Duration, _ question: @escaping Question) async {
        await runBounded(within: limit, orElse: ()) { await self.run(at: .now, question) }
    }

    /// Takes over that a send was held back since it would have gone out in the clear, whatever a question still running
    /// answers. The user has the text that says so before them already when `isTextShown`, from a send held back before.
    func noteHeldBack(isTextShown: Bool = false, at now: ContinuousClock.Instant = .now) {
        running?.cancel()
        running = nil
        goUnencrypted = true
        lastAsked = now
        if !isTextShown { lastHeldBack = now }
    }

    /// Whether the user had the time to see that a reaction was held back, if one was.
    func hasBeenRead(at now: ContinuousClock.Instant = .now) -> Bool {
        lastHeldBack.map { now - $0 >= Self.readingTime } ?? true
    }

    /// One that is running already answers for both.
    private func run(at now: ContinuousClock.Instant, _ question: @escaping Question) async {
        if let running { return await running.value }
        let task = Task {
            let answer = await question()
            guard !Task.isCancelled else { return }
            goUnencrypted = answer
            lastAsked = now
            running = nil
        }
        running = task
        await task.value
    }
}
