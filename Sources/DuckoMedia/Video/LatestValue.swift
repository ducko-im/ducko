import Foundation
import os

/// A value that changes, for any number of readers.
final class LatestValue<Value: Equatable & Sendable>: Sendable {
    private struct State {
        var value: Value?
        var readers: [UUID: AsyncStream<Value>.Continuation] = [:]
        var hasEnded = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var value: Value? {
        state.withLock { $0.value }
    }

    /// The value, if there is one, and whatever it changes to later.
    func values() -> AsyncStream<Value> {
        let (values, continuation) = AsyncStream.makeStream(of: Value.self)
        let id = UUID()
        continuation.onTermination = { [weak self] _ in self?.state.withLock { $0.readers[id] = nil } }
        let hasEnded = state.withLock { state in
            if let value = state.value { continuation.yield(value) }
            if !state.hasEnded { state.readers[id] = continuation }
            return state.hasEnded
        }
        if hasEnded { continuation.finish() }
        return values
    }

    func set(_ value: Value) {
        state.withLock { state in
            guard !state.hasEnded, state.value != value else { return }
            state.value = value
            state.readers.values.forEach { $0.yield(value) }
        }
    }

    /// Keeps the value for whoever asks later, and takes no other.
    func end() {
        let readers = state.withLock { state in
            defer { state.readers = [:] }
            state.hasEnded = true
            return Array(state.readers.values)
        }
        readers.forEach { $0.finish() }
    }
}
