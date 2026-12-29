import Foundation
import os

/// Holds synchronous work on a background thread, such as the read of a picture, until `release()`, and counts what is held.
/// A hold ends by itself after half a minute, so a test that fails before it releases leaves no thread blocked for good.
public final class HeldReads: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (running: 0, most: 0, isReleased: false))

    public init() {}

    public var running: Int {
        state.withLock { $0.running }
    }

    /// The most that were held at once.
    public var most: Int {
        state.withLock { $0.most }
    }

    public func release() {
        state.withLock { $0.isReleased = true }
    }

    public func hold() {
        state.withLock {
            $0.running += 1
            $0.most = max($0.most, $0.running)
        }
        let limit = ContinuousClock.now + .seconds(30)
        while !state.withLock({ $0.isReleased }), ContinuousClock.now < limit { usleep(1000) }
        state.withLock { $0.running -= 1 }
    }
}
