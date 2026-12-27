import os

enum CallMediaError: Error {
    case closed
    /// `useNetwork(_:)` has not been called.
    case noNetwork
    case refusedServers
    /// The peer's offer has a content in which nothing can be used.
    case noCommonCodec
    /// The engine's reason can quote a description, so it belongs in no log above debug level.
    case refused(String?)
}

/// The calls the engine has yet to answer. Closing fails them at once, since the engine may answer late or never.
final class EngineCalls: Sendable {
    private struct State {
        var isClosed = false
        var lastID = 0
        var waiting: [Int: @Sendable (any Error) -> Void] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var isClosed: Bool {
        state.withLock { $0.isClosed }
    }

    /// Returns the answer that `begin` hands to its completion handler.
    nonisolated(nonsending) func perform<Value: Sendable>(
        _ begin: (_ completion: @escaping @Sendable (Result<Value, any Error>) -> Void) -> Void
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            guard let id = register({ continuation.resume(throwing: $0) }) else {
                continuation.resume(throwing: CallMediaError.closed)
                return
            }
            begin { [weak self] result in
                guard self?.state.withLock({ $0.waiting.removeValue(forKey: id) }) != nil else { return }
                continuation.resume(with: result)
            }
        }
    }

    private func register(_ fail: @escaping @Sendable (any Error) -> Void) -> Int? {
        state.withLock {
            guard !$0.isClosed else { return nil }
            $0.lastID += 1
            $0.waiting[$0.lastID] = fail
            return $0.lastID
        }
    }

    /// Fails every open call and all later ones. Returns `false` when it was closed before.
    func close() -> Bool {
        let waiting: [@Sendable (any Error) -> Void]? = state.withLock {
            guard !$0.isClosed else { return nil }
            defer { $0.waiting = [:] }
            $0.isClosed = true
            return Array($0.waiting.values)
        }
        guard let waiting else { return false }
        for fail in waiting {
            fail(CallMediaError.closed)
        }
        return true
    }
}
