import Foundation
import Synchronization

/// A clock that a test can move ahead, so a long wait passes at once. Its time runs on as usual besides, unless it is held,
/// but a wait ends only when the test moves the clock.
public final class ManualClock: Sendable {
    private struct Waiter {
        let order: Int
        let deadline: ContinuousClock.Instant
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var offset: Duration = .zero
        var waiters: [UUID: Waiter] = [:]
        var lastOrder = 0
    }

    private let state = Mutex(State())
    /// The time the clock is held at, but for what a test moves it ahead.
    private let heldAt: ContinuousClock.Instant?

    /// With `isHeld`, time passes only when the test says so, and a run can be repeated exactly.
    public init(isHeld: Bool = false) {
        self.heldAt = isHeld ? .now : nil
    }

    private var base: ContinuousClock.Instant {
        heldAt ?? .now
    }

    public var now: ContinuousClock.Instant {
        state.withLock { base + $0.offset }
    }

    /// When the wait that ends first does.
    public var nextDeadline: ContinuousClock.Instant? {
        state.withLock { $0.waiters.values.map(\.deadline).min() }
    }

    /// How many waits have not passed yet.
    public var pendingCount: Int {
        state.withLock { $0.waiters.count }
    }

    public func sleep(for duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let cancelled = state.withLock { state in
                    guard !Task.isCancelled else { return true }
                    state.lastOrder += 1
                    state.waiters[id] = Waiter(order: state.lastOrder, deadline: base + state.offset + duration, continuation: continuation)
                    return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let waiter = self.state.withLock { $0.waiters.removeValue(forKey: id) }
            waiter?.continuation.resume(throwing: CancellationError())
        }
    }

    public func advance(by duration: Duration) {
        let ready = state.withLock { state in
            state.offset += duration
            let now = base + state.offset
            let ready = state.waiters.filter { $0.value.deadline <= now }
            for id in ready.keys {
                state.waiters[id] = nil
            }
            return ready.values.sorted { ($0.deadline, $0.order) < ($1.deadline, $1.order) }
        }
        for waiter in ready {
            waiter.continuation.resume()
        }
    }
}
