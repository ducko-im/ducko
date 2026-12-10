/// The room's answer to a nickname change that `changeNickname` waits for.
extension MUCModule {
    /// A nickname change, by its room and the id of its presence, which a room's refusal echoes.
    struct NickChangeKey: Hashable {
        let room: BareJID
        let id: String
    }

    enum NickChangeWait {
        /// The client took the change presence, and its caller has not started waiting yet.
        case sent
        /// The wait ended before its caller started waiting: with the room's refusal, or nil when the outcome is known
        /// to be no refusal or stays unknown.
        case ended(XMPPStanzaError?)
        case awaited(CheckedContinuation<XMPPStanzaError?, Never>)
    }

    /// Waits up to `wait` for the change `key` to end, returning the room's refusal, if any.
    func awaitNickChangeAnswer(_ key: NickChangeKey, for wait: Duration) async -> XMPPStanzaError? {
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.endNickChangeWait(room: key.room, id: key.id, refusal: nil)
        }
        defer { timeout.cancel() }
        return await withCheckedContinuation { continuation in
            let previous = state.withLock { state -> NickChangeWait? in
                let previous = state.nickChangeWaits.removeValue(forKey: key)
                if case .sent = previous {
                    state.nickChangeWaits[key] = .awaited(continuation)
                }
                return previous
            }
            switch previous {
            case .sent:
                break
            case let .ended(refusal):
                continuation.resume(returning: refusal)
            case .awaited, nil:
                continuation.resume(returning: nil)
            }
        }
    }

    /// Ends the wait for the change presence `id` sent to `room` with `refusal`. Returns whether that change is waited
    /// for.
    @discardableResult
    func endNickChangeWait(room: BareJID, id: String, refusal: XMPPStanzaError?) -> Bool {
        let key = NickChangeKey(room: room, id: id)
        let (isWaited, continuation) = state.withLock { state in
            (state.nickChangeWaits[key] != nil, state.endNickChangeWait(key, refusal: refusal))
        }
        continuation?.resume(returning: refusal)
        return isWaited
    }

    /// Ends the waits for changes in `room`, or in every room when nil, without a refusal.
    func endNickChangeWaits(in room: BareJID?) {
        let continuations = state.withLock { state in
            state.nickChangeWaits.keys
                .filter { room == nil || $0.room == room }
                .compactMap { state.endNickChangeWait($0, refusal: nil) }
        }
        for continuation in continuations {
            continuation.resume(returning: nil)
        }
    }
}

private extension MUCModule.State {
    /// Ends the wait for `key` with `refusal`, returning its caller's continuation to resume when the caller is waiting.
    /// A wait that already ended keeps its first answer.
    mutating func endNickChangeWait(
        _ key: MUCModule.NickChangeKey, refusal: XMPPStanzaError?
    ) -> CheckedContinuation<XMPPStanzaError?, Never>? {
        switch nickChangeWaits[key] {
        case .sent:
            nickChangeWaits[key] = .ended(refusal)
            return nil
        case let .awaited(continuation):
            nickChangeWaits.removeValue(forKey: key)
            return continuation
        case .ended, nil:
            return nil
        }
    }
}
