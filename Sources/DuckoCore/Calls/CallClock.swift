import Foundation

/// The time calls go by.
struct CallClock {
    var now: @Sendable () -> ContinuousClock.Instant = { .now }
    var date: @Sendable () -> Date = { Date() }
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    /// When something happened that was sent at `date`, never later than now.
    func instant(of date: Date) -> ContinuousClock.Instant {
        now() - .seconds(max(0, self.date().timeIntervalSince(date)))
    }

    /// What `work` returns, or `nil` when it takes longer than `limit`.
    @MainActor
    func bounded<Value: Sendable>(by limit: Duration, _ work: @escaping @MainActor () async -> Value?) async -> Value? {
        let (results, continuation) = AsyncStream.makeStream(of: Value?.self)
        let working = Task { await continuation.yield(work()) }
        let waiting = Task { [sleep] in
            guard await (try? sleep(limit)) != nil else { return }
            continuation.yield(nil)
        }
        defer {
            working.cancel()
            waiting.cancel()
        }
        for await result in results {
            return result
        }
        return nil
    }
}
