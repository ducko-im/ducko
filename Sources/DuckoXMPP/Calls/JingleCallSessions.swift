import Logging
import struct os.OSAllocatedUnfairLock

private let log = Logger(label: "im.ducko.xmpp.calls")

/// The limits of an account's call signalling, and the clock they are measured with.
struct JingleCallTiming {
    /// How long a change the peer was asked for may stay without a reply while connected.
    var replyLimit: Duration = .seconds(30)
    /// How long a requested disconnect waits for the stanzas still to be sent.
    var goodbyeLimit: Duration = .seconds(1)
    /// How long before the loss of a connection a call's last message may have been sent and still go out again.
    var farewellMemory: Duration = .seconds(60)
    var now: @Sendable () -> ContinuousClock.Instant = { .now }
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
}

/// The calls of an account that have a Jingle session or may get one, and what is still to be sent for any call.
///
/// It outlives the account's clients. So a call that ended while the connection was down is gone before the next client
/// reads a stanza, and what could not be sent waits here. One task at a time writes it, in the order it was sent.
public final class JingleCallSessions: Sendable {
    struct Session {
        let peer: FullJID
        /// The own side.
        let role: JingleParty
        let policy: JingleCandidatePolicy
        /// The bundle of the own offer, which the peer's accept can agree to.
        var offeredBundle: JingleBundle?
        var isAccepted = false
    }

    private enum Call {
        /// Proposed here, and without a session yet.
        case proposed
        /// Answered here, so its caller may start a session, from whichever device it is on by then.
        case expected(from: BareJID, JingleCandidatePolicy)
        case session(Session)
    }

    /// A request of this side that has no reply yet.
    struct Request {
        enum Kind {
            /// Without it there is no session.
            case essential
            /// A change whose outcome this side waits for.
            case change
            case notice
        }

        let callID: String
        let peer: FullJID
        let kind: Kind
        /// Whether a client accepted it, so that the wait for its reply has begun.
        fileprivate var isSent = false
        fileprivate var remaining: Duration
        fileprivate var timer: (startedAt: ContinuousClock.Instant, task: Task<Void, Never>)?
    }

    /// The client that carries the calls' stanzas.
    private struct Connection {
        let id: String
        let context: ModuleContext
        var isWriting = false
    }

    private struct State {
        var calls: [String: Call] = [:]
        var requests: [String: Request] = [:]
        var outbox: JingleCallOutbox
        var connection: Connection?
        /// When the last connection was lost, while there is none.
        var lostAt: ContinuousClock.Instant?
        var ownJID: FullJID?
        var goodbyes: [String: CheckedContinuation<Void, Never>] = [:]
    }

    enum OfferClaim {
        case taken
        /// The sid belongs to a call that takes no such offer.
        case held
        case unexpected
    }

    private let timing: JingleCallTiming
    private let state: OSAllocatedUnfairLock<State>

    public convenience init() {
        self.init(timing: JingleCallTiming())
    }

    init(timing: JingleCallTiming) {
        self.timing = timing
        self.state = OSAllocatedUnfairLock(initialState: State(outbox: JingleCallOutbox(farewellMemory: timing.farewellMemory)))
    }

    // MARK: - Before the Session

    /// Proposes the call `id`, which belongs to this side from now on. Returns the message's stanza id, which a bounce names.
    public func propose(_ media: [JingleMedia], id: String, to contact: BareJID) -> String {
        update { state in
            state.calls[id] = .proposed
            return Self.append(.propose(media), of: id, to: .bare(contact), in: &state)
        }
    }

    /// Tells the caller's device that the call `id` rings here.
    public func ring(_ id: String, to caller: FullJID) {
        update { state in
            _ = Self.append(.ringing, of: id, to: .full(caller), in: &state)
        }
    }

    /// Answers the call `id` and expects its session. `policy` decides which of the own addresses the caller may learn in
    /// it. The caller may have used the id of a call that this side proposed, which then gives way.
    public func proceed(_ id: String, to caller: FullJID, policy: JingleCandidatePolicy) {
        update { state in
            guard Self.session(id, in: state) == nil else { return }
            state.calls[id] = .expected(from: caller.bareJID, policy)
            _ = Self.append(.proceed, of: id, to: .full(caller), in: &state)
        }
    }

    // MARK: - The Session

    /// Offers the session of the call `id`, proposed here, to `peer`, the device that answered it. `policy` decides which
    /// of the own addresses it may learn from now on. Does nothing when the call ended meanwhile.
    public func startSession(_ id: String, with peer: FullJID, offering offer: JingleCallDescription, policy: JingleCandidatePolicy) throws {
        let elements = try offer.elements(under: policy)
        update { state in
            guard case .proposed = state.calls[id] else { return }
            state.calls[id] = .session(Session(peer: peer, role: .initiator, policy: policy, offeredBundle: offer.bundle))
            _ = request(.sessionInitiate, elements, of: id, awaiting: .essential, in: &state)
        }
    }

    /// Accepts the session of the call `id`, which its caller offered.
    public func acceptSession(_ id: String, with answer: JingleCallDescription) throws {
        guard let session = session(id) else { return }
        let elements = try answer.elements(under: session.policy)
        update { state in
            guard var session = Self.session(id, in: state), session.role == .responder, !session.isAccepted else { return }
            session.isAccepted = true
            state.calls[id] = .session(session)
            _ = request(.sessionAccept, elements, of: id, awaiting: .essential, in: &state)
        }
    }

    /// Announces candidates of one content of the call `id`, unless the peer may not learn any of them.
    public func sendCandidates(_ update: JingleTransportUpdate, of id: String) {
        self.update { state in
            guard let session = Self.session(id, in: state), let element = update.element(under: session.policy) else { return }
            _ = request(.transportInfo, [element], of: id, awaiting: .notice, in: &state)
        }
    }

    /// Asks the peer of the call `id` to restart ICE, with an update without candidates for every content. Returns the id
    /// the outcome is reported with.
    public func restartICE(_ updates: [JingleTransportUpdate], of id: String) -> String? {
        update { state in
            guard let session = Self.session(id, in: state) else { return nil }
            let elements = updates.compactMap { $0.element(under: session.policy) }
            return request(.transportInfo, elements, of: id, awaiting: .change, in: &state)
        }
    }

    /// Offers to add `contents` to the call `id`, with the complete bundle when they join it. Returns the id that a refusal of
    /// the request itself is reported with. The peer's answer is a request of its own.
    public func addContents(_ contents: JingleCallDescription, to id: String) throws -> String? {
        try send(.contentAdd, contents, of: id)
    }

    /// Takes `contents`, which the peer of the call `id` added. Returns the id the outcome is reported with.
    public func acceptContents(_ contents: JingleCallDescription, of id: String) throws -> String? {
        try send(.contentAccept, contents, of: id)
    }

    private func send(_ action: JingleAction, _ contents: JingleCallDescription, of id: String) throws -> String? {
        guard let session = session(id) else { return nil }
        let elements = try contents.elements(under: session.policy)
        return update { request(action, elements, of: id, awaiting: .change, in: &$0) }
    }

    /// Turns down `contents`, which the peer of the call `id` added.
    public func rejectContents(_ contents: [JingleRTPContent], of id: String, reason: CallEndReason) {
        rejectContents(contents.map(\.outline), of: id, reason: reason)
    }

    /// Asks the peer of the call `id` to let `senders` send in `content`. Returns the id the outcome is reported with.
    public func modifyContent(_ content: JingleRTPContent, to senders: JingleContentSenders, of id: String) -> String? {
        update { state in
            var element = content.reference
            element.setAttribute("senders", value: senders.rawValue)
            return request(.contentModify, [element], of: id, awaiting: .change, in: &state)
        }
    }

    /// Tells the peer of the call `id` that this side stopped or resumed sending `content` (XEP-0167 §8).
    public func tellMuted(_ isMuted: Bool, _ content: JingleRTPContent, of id: String) {
        update { state in
            let info = XMLElement(
                name: isMuted ? "mute" : "unmute", namespace: XMPPNamespaces.jingleRTPInfo, attributes: content.reference.attributes
            )
            _ = request(.sessionInfo, [info], of: id, awaiting: .notice, in: &state)
        }
    }

    public func accept(_ request: JingleChangeRequest) {
        guard holds(request.sid) else { return refuseUnknownSession(request.iq, of: request.sid) }
        acknowledge(request.iq, of: request.sid)
    }

    public func refuse(_ request: JingleChangeRequest, with refusal: JingleRequestRefusal) {
        guard holds(request.sid) else { return refuseUnknownSession(request.iq, of: request.sid) }
        switch refusal {
        case .tieBreak: refuse(request.iq, of: request.sid, condition: .conflict, jingleCondition: .tieBreak)
        case .unknownContent: refuse(request.iq, of: request.sid, condition: .itemNotFound)
        case .malformed: refuse(request.iq, of: request.sid, condition: .badRequest)
        case .outOfOrder: refuse(request.iq, of: request.sid, condition: .unexpectedRequest, jingleCondition: .outOfOrder)
        case .unsupported: refuse(request.iq, of: request.sid, condition: .featureNotImplemented)
        }
    }

    /// Whether the call `id` has a session now. A new XMPP session ends them all, and either side can end one.
    public func hasSession(_ id: String) -> Bool {
        session(id) != nil
    }

    // MARK: - Ending a Call

    /// Ends the call `id` for good, whatever state it is in, and drops what it had yet to send that lost its point. A
    /// session gets a session-terminate with `reason`, and `recipient` gets the `farewells` after it.
    public func end(_ id: String, terminating reason: CallEndReason? = nil, telling recipient: JID, _ farewells: [CallMessage.Action]) {
        update { state in
            Self.dropSession(of: id, terminating: reason, in: &state)
            for farewell in farewells {
                _ = Self.append(farewell, of: id, to: recipient, in: &state)
            }
            state.outbox.endCall(id)
        }
    }

    /// Ends the call `id` for good without a message about it.
    public func end(_ id: String, terminating reason: CallEndReason? = nil) {
        update { state in
            Self.dropSession(of: id, terminating: reason, in: &state)
            state.outbox.endCall(id)
        }
    }

    private static func dropSession(of id: String, terminating reason: CallEndReason?, in state: inout State) {
        if let session = session(id, in: state), let reason {
            var element = reason.element
            if reason.condition == .securityError {
                // XEP-0167 has it say that the media lacks encryption.
                element.addChild(XMLElement(name: "crypto-required", namespace: XMPPNamespaces.jingleRTPErrors))
            }
            let jingle = jingle(.sessionTerminate, [element], of: id, state: state)
            _ = append(jingle, to: session.peer, kind: .terminate, callID: id, in: &state)
        }
        state.calls[id] = nil
        dropRequests(in: &state) { $0.callID == id }
    }

    // MARK: - What the Module Needs

    /// Whether the call `id` is proposed, expected or running here.
    func holds(_ id: String) -> Bool {
        state.withLock { $0.calls[id] != nil }
    }

    func session(_ id: String) -> Session? {
        state.withLock { Self.session(id, in: $0) }
    }

    /// Makes the offer of a call's session from `sender` that session when it is the expected one. `isCall` tells it from
    /// the offer of a file under the same id.
    func claimOffer(_ id: String, from sender: JID?, isCall: Bool) -> OfferClaim {
        state.withLock { state in
            switch state.calls[id] {
            case .proposed, .session: return .held
            case let .expected(caller, policy):
                guard isCall else { return .held }
                guard case let .full(peer) = sender, peer.bareJID == caller else { return .unexpected }
                state.calls[id] = .session(Session(peer: peer, role: .responder, policy: policy))
                return .taken
            case nil: return .unexpected
            }
        }
    }

    /// Notes that the peer accepted the own offer. Returns the session, or `nil` when none waited for that.
    func claimAccept(_ id: String) -> Session? {
        state.withLock { state in
            guard var session = Self.session(id, in: state), session.role == .initiator, !session.isAccepted else { return nil }
            session.isAccepted = true
            state.calls[id] = .session(session)
            return session
        }
    }

    /// The request `reply` answers, which is then over.
    func claimRequest(answeredBy reply: XMPPIQ, ownJID: FullJID?) -> Request? {
        state.withLock { state in
            guard let id = reply.id, let request = state.requests[id],
                  IQReplyPolicy.accepts(reply: reply, requestTo: .full(request.peer), ownJID: ownJID) else { return nil }
            Self.dropRequests(in: &state, ids: [id])
            return request
        }
    }

    func rejectContents(_ contents: [XMLElement], of id: String, reason: CallEndReason) {
        update { state in
            _ = request(.contentReject, contents + [reason.element], of: id, awaiting: .notice, in: &state)
        }
    }

    func rejectTransports(of contents: [XMLElement], of id: String) {
        update { state in
            _ = request(.transportReject, contents, of: id, awaiting: .notice, in: &state)
        }
    }

    func acknowledge(_ request: XMPPIQ, of id: String) {
        reply(XMPPIQ.resultReply(for: request), of: id)
    }

    func refuse(_ request: XMPPIQ, of id: String, condition: XMPPStanzaError.Condition, jingleCondition: JingleErrorCondition? = nil) {
        reply(XMPPIQ.errorReply(for: request, type: .cancel, condition: condition, applicationCondition: jingleCondition?.element), of: id)
    }

    func refuseUnknownSession(_ request: XMPPIQ, of id: String) {
        refuse(request, of: id, condition: .itemNotFound, jingleCondition: .unknownSession)
    }

    private func reply(_ reply: XMPPIQ?, of id: String) {
        guard let reply else { return }
        update { $0.outbox.append(reply.element, kind: .reply, callID: id) }
    }

    private static func session(_ id: String, in state: State) -> Session? {
        guard case let .session(session) = state.calls[id] else { return nil }
        return session
    }

    // MARK: - Building Stanzas

    /// Changes the state, then sends what that put on the list.
    private func update<T: Sendable>(_ change: @Sendable (inout State) -> T) -> T {
        let result = state.withLock(change)
        startWriting()
        return result
    }

    private static func append(_ action: CallMessage.Action, of id: String, to recipient: JID, in state: inout State) -> String {
        let kind: JingleCallOutbox.Kind = switch action {
        case .propose: .propose
        case .ringing, .proceed: .progress
        case .reject, .retract, .finish: .farewell
        }
        let stanzaID = XMPPClient.makeStanzaID()
        let message = CallMessage(id: id, action: action).message(to: recipient, stanzaID: stanzaID)
        state.outbox.append(message.element, kind: kind, callID: id)
        return stanzaID
    }

    private static func append(_ jingle: XMLElement, to peer: FullJID, kind: JingleCallOutbox.Kind, callID: String, in state: inout State) -> String {
        let id = XMPPClient.makeStanzaID()
        var iq = XMPPIQ(type: .set, to: .full(peer), id: id)
        iq.element.addChild(jingle)
        state.outbox.append(iq.element, kind: kind, callID: callID)
        return id
    }

    /// Sends a request in the session of the call `id`. Returns its id, or `nil` when there is no session.
    private func request(
        _ action: JingleAction, _ children: [XMLElement], of id: String, awaiting kind: Request.Kind, in state: inout State
    ) -> String? {
        guard let peer = Self.session(id, in: state)?.peer else { return nil }
        let jingle = Self.jingle(action, children, of: id, state: state)
        let requestID = Self.append(jingle, to: peer, kind: action == .sessionInitiate ? .offer : .progress, callID: id, in: &state)
        state.requests[requestID] = Request(callID: id, peer: peer, kind: kind, remaining: timing.replyLimit)
        return requestID
    }

    private static func jingle(_ action: JingleAction, _ children: [XMLElement], of id: String, state: State) -> XMLElement {
        var jingle = XMLElement(name: "jingle", namespace: XMPPNamespaces.jingle, attributes: ["action": action.rawValue, "sid": id])
        if let ownJID = state.ownJID {
            if action == .sessionInitiate { jingle.setAttribute("initiator", value: ownJID.description) }
            if action == .sessionAccept { jingle.setAttribute("responder", value: ownJID.description) }
        }
        children.forEach { jingle.addChild($0) }
        return jingle
    }

    // MARK: - Connections

    /// Makes `context` the client that carries the calls' stanzas. A new session, unlike a resumed one, knows none of the
    /// Jingle sessions, so they end here without a word and only the calls without one go on.
    func connect(_ id: String, context: ModuleContext, resumed: Bool) {
        update { state in
            let now = timing.now()
            Self.loseConnection(in: &state, at: now)
            let lostAt = state.lostAt ?? now
            state.lostAt = nil
            state.ownJID = context.connectedJID()
            state.connection = Connection(id: id, context: context)
            if resumed {
                state.outbox.resumeSession(lostAt: lostAt, now: now)
                startReplyTimers(in: &state)
            } else {
                state.outbox.startSession(lostAt: lostAt)
                Self.dropRequests(in: &state) { _ in true }
                state.calls = state.calls.filter { if case .session = $0.value { false } else { true } }
            }
        }
    }

    /// Stops sending through the client `id`, whose connection is gone, unless another one took over already.
    func disconnect(_ id: String) {
        let goodbyes = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            guard state.connection?.id == id else { return [] }
            Self.loseConnection(in: &state, at: timing.now())
            return Self.takeGoodbyes(in: &state)
        }
        goodbyes.forEach { $0.resume() }
    }

    /// Time without a connection does not count for the replies still missing.
    private static func loseConnection(in state: inout State, at now: ContinuousClock.Instant) {
        guard state.connection != nil else { return }
        state.connection = nil
        state.lostAt = now
        for (id, request) in state.requests {
            guard let timer = request.timer else { continue }
            timer.task.cancel()
            state.requests[id]?.timer = nil
            state.requests[id]?.remaining -= now - timer.startedAt
        }
    }

    // MARK: - Writing

    /// Starts the task that writes the list, unless one is at it, there is nothing to write, or an earlier client still has
    /// a stanza on offer. Each of these starts it again when it is over.
    private func startWriting() {
        let connection = state.withLock { state -> Connection? in
            guard let connection = state.connection, !connection.isWriting, !state.outbox.isEmpty else { return nil }
            state.connection?.isWriting = true
            return connection
        }
        guard let connection else { return }
        Task { await write(over: connection) }
    }

    private func write(over connection: Connection) async {
        while let entry = nextEntry(for: connection.id) {
            let stanza: any XMPPStanza = entry.stanza.name == "iq" ? XMPPIQ(element: entry.stanza) : XMPPMessage(element: entry.stanza)
            do {
                try await connection.context.sendStanza(stanza) { self.accepted(entry) }
            } catch {
                log.debug("Sending a call's stanza failed: \(error)")
            }
            guard !returnUnlessAccepted(entry, from: connection.id) else { return }
        }
    }

    /// The next stanza for the client `connectionID` to send, or `nil` once its task has nothing more to do.
    private func nextEntry(for connectionID: String) -> JingleCallOutbox.Entry? {
        let (entry, goodbyes) = state.withLock { state -> (JingleCallOutbox.Entry?, [CheckedContinuation<Void, Never>]) in
            guard state.connection?.id == connectionID else { return (nil, []) }
            if let entry = state.outbox.offerNext() { return (entry, []) }
            state.connection?.isWriting = false
            return (nil, state.outbox.isEmpty ? Self.takeGoodbyes(in: &state) : [])
        }
        goodbyes.forEach { $0.resume() }
        return entry
    }

    private func accepted(_ entry: JingleCallOutbox.Entry) {
        // Writing starts again for a client that took over and waited for this one to settle.
        update { state in
            state.outbox.accepted(entry, at: timing.now())
            guard let id = entry.stanza.attribute("id"), state.requests[id] != nil else { return }
            state.requests[id]?.isSent = true
            startReplyTimers(in: &state)
        }
    }

    /// Puts `entry` back when the client `connectionID` refused it, which it does once its connection is gone. Returns
    /// whether it did.
    private func returnUnlessAccepted(_ entry: JingleCallOutbox.Entry, from connectionID: String) -> Bool {
        let isRefused = state.withLock { $0.outbox.refusedUnlessAccepted(entry) }
        guard isRefused else { return false }
        disconnect(connectionID)
        startWriting()
        return true
    }

    /// Waits until everything on the list is written through the client `id`, but no longer than the limit.
    func awaitGoodbyes(through id: String) async {
        let waiterID = makeOfferID()
        await withCheckedContinuation { continuation in
            let isWaiting = state.withLock { state in
                guard let connection = state.connection, connection.id == id, connection.isWriting || !state.outbox.isEmpty else { return false }
                state.goodbyes[waiterID] = continuation
                return true
            }
            guard isWaiting else {
                continuation.resume()
                return
            }
            Task { [timing] in
                try? await timing.sleep(timing.goodbyeLimit)
                state.withLock { $0.goodbyes.removeValue(forKey: waiterID) }?.resume()
            }
        }
    }

    private static func takeGoodbyes(in state: inout State) -> [CheckedContinuation<Void, Never>] {
        defer { state.goodbyes = [:] }
        return Array(state.goodbyes.values)
    }

    // MARK: - Missing Replies

    private static func dropRequests(in state: inout State, where isDropped: (Request) -> Bool) {
        dropRequests(in: &state, ids: state.requests.filter { isDropped($0.value) }.map(\.key))
    }

    private static func dropRequests(in state: inout State, ids: [String]) {
        for id in ids {
            state.requests.removeValue(forKey: id)?.timer?.task.cancel()
        }
    }

    /// Counts down for every change the peer was asked for and has not answered.
    private func startReplyTimers(in state: inout State) {
        guard state.connection != nil else { return }
        for (id, request) in state.requests where request.kind == .change && request.isSent && request.timer == nil {
            // Read before the wait starts, so that the wait cannot end too early by this measure.
            let startedAt = timing.now()
            let task = Task { [weak self, timing] in
                guard await (try? timing.sleep(request.remaining)) != nil else { return }
                self?.replyLimitPassed(for: id)
            }
            state.requests[id]?.timer = (startedAt, task)
        }
    }

    private func replyLimitPassed(for id: String) {
        let unanswered = state.withLock { state -> (Request, ModuleContext)? in
            // The connection may have been lost meanwhile, and the wait may even have begun again.
            guard let request = state.requests[id], let timer = request.timer, let context = state.connection?.context,
                  timing.now() - timer.startedAt >= request.remaining else { return nil }
            state.requests[id] = nil
            return (request, context)
        }
        guard let (request, context) = unanswered else { return }
        log.debug("A call's request stayed without a reply, sid: \(request.callID)")
        context.emitEvent(.callSessionChanged(.answered(sid: request.callID, requestID: id, .unanswered)))
    }
}
