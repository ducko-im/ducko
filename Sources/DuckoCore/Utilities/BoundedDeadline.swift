import Foundation

/// Runs `work`, returning when it finishes or `deadline` elapses — whichever comes first. On timeout the
/// in-flight `work` task is cancelled (cooperatively) and abandoned, so a stuck operation can't hold the
/// caller forever. Safe at process exit; callers that must observe `work`'s completion must not rely on it
/// past the deadline.
func runBounded(within deadline: Duration, _ work: @escaping @Sendable () async -> Void) async {
    await runBounded(within: deadline, orElse: ()) { await work() }
}

/// Runs `work` as `runBounded(within:_:)` does, and returns its result, or `fallback` when the deadline elapses first.
package func runBounded<Value: Sendable>(
    within deadline: Duration,
    orElse fallback: Value,
    _ work: @escaping @Sendable () async -> Value
) async -> Value {
    // The first outcome wins, and finishing the stream drops the later one.
    let (outcomes, continuation) = AsyncStream<Value>.makeStream()
    let workTask = Task {
        await continuation.yield(work())
        continuation.finish()
    }
    let timeout = Task {
        try? await Task.sleep(for: deadline)
        continuation.yield(fallback)
        continuation.finish()
    }
    var result = fallback
    for await outcome in outcomes {
        result = outcome
        break
    }
    timeout.cancel()
    workTask.cancel()
    return result
}
