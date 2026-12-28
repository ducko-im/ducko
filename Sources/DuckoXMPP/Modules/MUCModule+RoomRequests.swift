/// The room's answer to a request that `changeNickname` or `setSubject` waits for.
extension MUCModule {
    enum RoomRequestKind: Hashable {
        case nicknameChange
        case topic(String)
    }

    /// A request to a room, by its room, its kind, and the id of its stanza, which a room's refusal echoes.
    struct RoomRequestKey: Hashable {
        let room: BareJID
        let id: String
        let kind: RoomRequestKind
    }

    enum RoomRequestWait {
        /// The client took the request, and its caller has not started waiting yet.
        case sent
        /// The wait ended before its caller started waiting: with the room's refusal, or nil when the outcome is known
        /// to be no refusal or stays unknown.
        case ended(XMPPStanzaError?)
        case awaited(CheckedContinuation<XMPPStanzaError?, Never>)
    }

    /// Sends `stanza` as the request `key`, then waits up to `wait` for the room's answer and throws its refusal, if any.
    func sendRequest(
        _ stanza: any XMPPStanza, as key: RoomRequestKey, refusalWait wait: Duration, context: ModuleContext
    ) async throws {
        // Registered once the client takes the stanza, before any reply can be dispatched.
        do {
            try await context.sendStanza(stanza) { [state] in
                state.withLock { $0.roomRequestWaits[key] = .sent }
            }
        } catch {
            state.withLock { _ = $0.roomRequestWaits.removeValue(forKey: key) }
            throw error
        }
        if let refusal = await awaitRequestAnswer(key, for: wait) {
            throw refusal
        }
    }

    /// Waits up to `wait` for the request `key` to end, returning the room's refusal, if any.
    private func awaitRequestAnswer(_ key: RoomRequestKey, for wait: Duration) async -> XMPPStanzaError? {
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.endRequestWait(key, refusal: nil)
        }
        defer { timeout.cancel() }
        return await withCheckedContinuation { continuation in
            let previous = state.withLock { state -> RoomRequestWait? in
                let previous = state.roomRequestWaits.removeValue(forKey: key)
                if case .sent = previous {
                    state.roomRequestWaits[key] = .awaited(continuation)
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

    /// Ends the wait for the request `key` with `refusal`. Returns whether that request is waited for.
    @discardableResult
    func endRequestWait(_ key: RoomRequestKey, refusal: XMPPStanzaError?) -> Bool {
        let (isWaited, continuation) = state.withLock { state in
            (state.roomRequestWaits[key] != nil, state.endRequestWait(key, refusal: refusal))
        }
        continuation?.resume(returning: refusal)
        return isWaited
    }

    /// Ends the waits for nickname changes in `room` without a refusal.
    func endNickChangeWaits(in room: BareJID) {
        endRequestWaits { $0.kind == .nicknameChange && $0.room == room }
    }

    /// Ends the waits for `topic` in `room` without a refusal.
    func endTopicWaits(in room: BareJID, for topic: String) {
        endRequestWaits { $0.kind == .topic(topic) && $0.room == room }
    }

    /// Ends the wait for the topic sent to `room` as `id` with the room's refusal. Returns whether it is waited for.
    func endTopicWait(in room: BareJID, id: String, refusal: XMPPStanzaError) -> Bool {
        let key = state.withLock { state in
            state.roomRequestWaits.keys.first { key in
                guard case .topic = key.kind else { return false }
                return key.room == room && key.id == id
            }
        }
        guard let key else { return false }
        return endRequestWait(key, refusal: refusal)
    }

    /// Ends the waits for the requests that `isIncluded` picks, without a refusal.
    func endRequestWaits(where isIncluded: @Sendable (RoomRequestKey) -> Bool) {
        let continuations = state.withLock { state in
            state.roomRequestWaits.keys
                .filter(isIncluded)
                .compactMap { state.endRequestWait($0, refusal: nil) }
        }
        for continuation in continuations {
            continuation.resume(returning: nil)
        }
    }
}

private extension MUCModule.State {
    /// Ends the wait for `key` with `refusal`, returning its caller's continuation to resume when the caller is waiting.
    /// A wait that already ended keeps its first answer.
    mutating func endRequestWait(
        _ key: MUCModule.RoomRequestKey, refusal: XMPPStanzaError?
    ) -> CheckedContinuation<XMPPStanzaError?, Never>? {
        switch roomRequestWaits[key] {
        case .sent:
            roomRequestWaits[key] = .ended(refusal)
            return nil
        case let .awaited(continuation):
            roomRequestWaits.removeValue(forKey: key)
            return continuation
        case .ended, nil:
            return nil
        }
    }
}
