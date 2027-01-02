import DuckoXMPP
import Testing

/// Shared in-memory ``XMPPTransport`` mock for both DuckoCoreTests and DuckoXMPPTests. Records sent bytes,
/// replays scripted server stanzas via ``simulateReceive(_:)``, and supports connect-error injection, send
/// failures, and send-blocking (to hold a specific stanza off the wire while a test observes gated behavior).
///
/// Models receive phases like the real transport: `stopReceiving()` finishes the current stream and `upgradeTLS`
/// returns a fresh one, which ``simulateReceive(_:)`` then feeds.
public actor MockTransport: XMPPTransport {
    public nonisolated let receivedData: AsyncStream<[UInt8]>
    /// Continuation of the current receive phase's stream: `receivedData`'s until `upgradeTLS` replaces it.
    private var receivedContinuation: AsyncStream<[UInt8]>.Continuation
    private var isReceivingStopped = false
    public private(set) var sentBytes: [[UInt8]] = []
    public private(set) var isConnected = false
    /// Every `connect`/`connectWithTLS` attempt, including those that throw.
    public private(set) var connectCount = 0
    /// Completed `disconnect()` calls, counted once any disconnect gate releases. Calls on a mock that never connected
    /// count too.
    public private(set) var disconnectCount = 0
    public private(set) var isTLSUpgraded = false
    public private(set) var connectedHost: String?
    public private(set) var connectedPort: UInt16?
    /// The most recent TLS server name (SNI) passed to `connectWithTLS`/`upgradeTLS`.
    public private(set) var tlsServerName: String?

    private var bindings: [ChannelBindingType: [UInt8]] = [:]
    private var storedTLSInfo: TLSInfo?
    private var connectGate: (entered: AsyncSemaphore, release: AsyncSemaphore)?
    private var disconnectGate: (entered: AsyncSemaphore, release: AsyncSemaphore)?
    private let connectError: (any Error)?
    private var nextConnectError: (error: any Error, afterOpening: Bool)?
    private var matchingSendFailure: (fragment: String, error: any Error)?
    private var sendFailure: (any Error)?
    private var sentWaiters: [Int: (count: Int, continuation: CheckedContinuation<Void, Never>)] = [:]
    private var nextSentWaiterID = 0
    private struct PredicateSentWaiter {
        let predicate: @Sendable (String) -> Bool
        let continuation: CheckedContinuation<String?, Never>
    }

    private var nextPredicateSentWaiterID = 0
    private var predicateSentWaiters: [Int: PredicateSentWaiter] = [:]
    private var blockPredicate: (@Sendable (String) -> Bool)?
    private var blockedSends: [(stanza: String, continuation: CheckedContinuation<Void, any Error>)] = []
    private var blockedSendWaiters: [CheckedContinuation<Void, Never>] = []
    private var blockedReleased = false
    /// Whether the sending task was cancelled by the time `releaseBlockedSends()` let its held send through, for the
    /// latest such send. It is set before the send is recorded, so it is current once `waitForSent` returns that send.
    public private(set) var lastBlockedSendWasCancelled: Bool?
    /// The latest stanza `blockSends(where:)` held, readable while it is still held.
    public private(set) var lastBlockedStanza: String?
    private var autoReplies: [@Sendable (String) -> String?] = []

    /// A connected server answers the client's `</stream:stream>` with its own (RFC 6120 §4.4), so the mock does
    /// too unless `repliesToStreamClose` is `false`.
    public init(connectError: (any Error)? = nil, repliesToStreamClose: Bool = true) {
        let (stream, continuation) = AsyncStream.makeStream(of: [UInt8].self)
        self.receivedData = stream
        self.receivedContinuation = continuation
        self.connectError = connectError
        if repliesToStreamClose {
            autoReplies.append { $0.hasPrefix("</stream:stream>") ? "</stream:stream>" : nil }
        }
    }

    public func connect(host: String, port: UInt16) async throws {
        let failureAfterOpening = try await beginConnect()
        isConnected = true
        connectedHost = host
        connectedPort = port
        if let failureAfterOpening {
            throw failureAfterOpening
        }
    }

    public func connectWithTLS(host: String, port: UInt16, serverName: String) async throws {
        let failureAfterOpening = try await beginConnect()
        isConnected = true
        isTLSUpgraded = true
        connectedHost = host
        connectedPort = port
        tlsServerName = serverName
        if let failureAfterOpening {
            throw failureAfterOpening
        }
    }

    /// Counts the attempt, waits at any connect gate, and throws any error due before the connection opens. Returns the
    /// error due once it is open. The permanent `init(connectError:)` error takes precedence, throws before opening, and
    /// is never consumed.
    private func beginConnect() async throws -> (any Error)? {
        connectCount += 1
        try await passConnectGate()
        if let connectError {
            throw connectError
        }
        let next = nextConnectError
        nextConnectError = nil
        if let next, !next.afterOpening {
            throw next.error
        }
        guard !isConnected else {
            throw XMPPClientError.alreadyConnected
        }
        return next?.error
    }

    /// Bytes simulated before the next `upgradeTLS` are dropped, standing in for bytes left unread in the socket.
    public func stopReceiving() {
        receivedContinuation.finish()
        isReceivingStopped = true
    }

    public func upgradeTLS(serverName: String) throws -> AsyncStream<[UInt8]> {
        guard isConnected else {
            throw XMPPClientError.notConnected
        }
        guard isReceivingStopped else {
            throw XMPPClientError.tlsNegotiationFailed("Reading had not stopped before the secure connection started")
        }
        isTLSUpgraded = true
        tlsServerName = serverName
        let (stream, continuation) = AsyncStream.makeStream(of: [UInt8].self)
        receivedContinuation = continuation
        isReceivingStopped = false
        return stream
    }

    public func send(_ bytes: [UInt8]) async throws {
        guard isConnected else {
            throw XMPPClientError.notConnected
        }
        let stanza = String(decoding: bytes, as: UTF8.self)
        if let failure = matchingSendFailure, stanza.contains(failure.fragment) {
            matchingSendFailure = nil
            throw failure.error
        }
        if let sendFailure {
            throw sendFailure
        }
        if let blockPredicate, !blockedReleased, blockPredicate(stanza) {
            lastBlockedStanza = stanza
            try await withCheckedThrowingContinuation { continuation in
                blockedSends.append((stanza, continuation))
                let waiters = blockedSendWaiters
                blockedSendWaiters.removeAll()
                for waiter in waiters {
                    waiter.resume()
                }
            }
            lastBlockedSendWasCancelled = Task.isCancelled
        }
        sentBytes.append(bytes)
        for id in sentWaiters.compactMap({ $0.value.count <= sentBytes.count ? $0.key : nil }) {
            sentWaiters.removeValue(forKey: id)?.continuation.resume()
        }
        for id in predicateSentWaiters.compactMap({ $0.value.predicate(stanza) ? $0.key : nil }) {
            predicateSentWaiters.removeValue(forKey: id)?.continuation.resume(returning: stanza)
        }
        for reply in autoReplies {
            if let reply = reply(stanza) {
                simulateReceive(reply)
            }
        }
    }

    public func disconnect() async {
        if let gate = disconnectGate {
            disconnectGate = nil
            await gate.entered.signal()
            await gate.release.wait()
        }
        isConnected = false
        receivedContinuation.finish()
        disconnectCount += 1
    }

    /// Holds the next `connect`/`connectWithTLS` before it opens: it signals `entered`, then waits for `release`. A
    /// cancelled attempt stops waiting and throws `CancellationError`, leaving the transport not connected.
    public func installConnectGate(entered: AsyncSemaphore, release: AsyncSemaphore) {
        connectGate = (entered, release)
    }

    private func passConnectGate() async throws {
        guard let gate = connectGate else { return }
        connectGate = nil
        await gate.entered.signal()
        await withTaskCancellationHandler {
            await gate.release.wait()
        } onCancel: {
            Task { await gate.release.signal() }
        }
        try Task.checkCancellation()
    }

    public func installDisconnectGate(entered: AsyncSemaphore, release: AsyncSemaphore) {
        disconnectGate = (entered, release)
    }

    /// What `setChannelBindings(_:)` stored, as TLS would supply it.
    public func channelBindings() async -> [ChannelBindingType: [UInt8]] {
        bindings
    }

    /// What `setTLSInfo(_:)` stored, as TLS would supply it.
    public var tlsInfo: TLSInfo? {
        storedTLSInfo
    }

    // MARK: - Test Helpers

    public func setChannelBindings(_ bindings: [ChannelBindingType: [UInt8]]) {
        self.bindings = bindings
    }

    public func setTLSInfo(_ info: TLSInfo?) {
        storedTLSInfo = info
    }

    /// Makes the next `connect`/`connectWithTLS` throw `error`, unless a permanent `init(connectError:)` error overrides
    /// it. By default the attempt throws before `isConnected` is set, so the transport stays not-connected and its
    /// `receivedData` stream is left untouched for a same-instance reconnect. With `afterOpening`, the attempt opens the
    /// connection and then throws, leaving it open as a transport that does not close its own failed connect would.
    /// The caller must then `disconnect()` it.
    public func failNextConnect(_ error: any Error, afterOpening: Bool = false) {
        nextConnectError = (error, afterOpening)
    }

    /// Suspends until `sentBytes.count >= count`, or until the awaiting task is cancelled. When `arrivalTimeout` passes
    /// first, it records an issue at the caller and returns, so a send that never comes fails the test instead of
    /// hanging the run.
    public func waitForSent(count: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        if sentBytes.count >= count { return }
        let id = nextSentWaiterID
        nextSentWaiterID += 1
        let deadline = Task {
            try await Task.sleep(for: arrivalTimeout)
            self.expireSentWaiter(id, sourceLocation: sourceLocation)
        }
        defer { deadline.cancel() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume()
                    return
                }
                sentWaiters[id] = (count, continuation)
            }
        } onCancel: {
            Task { await self.cancelSentWaiter(id) }
        }
    }

    private func cancelSentWaiter(_ id: Int) {
        sentWaiters.removeValue(forKey: id)?.continuation.resume()
    }

    private func expireSentWaiter(_ id: Int, sourceLocation: SourceLocation) {
        guard let waiter = sentWaiters.removeValue(forKey: id) else { return }
        Issue.record("waitForSent(count: \(waiter.count)) timed out with \(sentBytes.count) sent", sourceLocation: sourceLocation)
        waiter.continuation.resume()
    }

    /// Suspends until a sent stanza satisfies `predicate`, returning the matching stanza, or `nil` if the
    /// awaiting task is cancelled (e.g. a timeout race). Already-sent bytes are scanned before registering, so
    /// a send that lands before the waiter registers is not missed — actor isolation makes the wait
    /// deterministic with no polling.
    public func waitForSent(matching predicate: @escaping @Sendable (String) -> Bool) async -> String? {
        let id = nextPredicateSentWaiterID
        nextPredicateSentWaiterID += 1
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: nil)
                    return
                }
                if let match = sentBytes.lazy.map({ String(decoding: $0, as: UTF8.self) }).first(where: predicate) {
                    continuation.resume(returning: match)
                    return
                }
                predicateSentWaiters[id] = PredicateSentWaiter(predicate: predicate, continuation: continuation)
            }
        } onCancel: {
            Task { await self.cancelPredicateSentWaiter(id) }
        }
    }

    private func cancelPredicateSentWaiter(_ id: Int) {
        predicateSentWaiters.removeValue(forKey: id)?.continuation.resume(returning: nil)
    }

    /// Simulates receiving a UTF-8 string from the network.
    public func simulateReceive(_ string: String) {
        receivedContinuation.yield(Array(string.utf8))
    }

    /// Simulates the remote end closing the connection.
    public func simulateDisconnect() {
        receivedContinuation.finish()
    }

    public func failNextSend(matching fragment: String, error: any Error) {
        matchingSendFailure = (fragment, error)
    }

    public func simulateSendFailure(_ error: (any Error)?) {
        sendFailure = error
    }

    /// Clears the recorded sent bytes for isolation in tests. A pending `waitForSent(count:)` then counts only the
    /// sends that follow.
    public func clearSentBytes() {
        sentBytes.removeAll()
        for waiter in predicateSentWaiters.values {
            waiter.continuation.resume(returning: nil)
        }
        predicateSentWaiters.removeAll()
    }

    /// Holds any send whose serialized stanza matches `predicate` until `releaseBlockedSends()` is called,
    /// so a test can keep a specific stanza (e.g. the entity-caps presence) off the wire while it observes
    /// gated behavior.
    public func blockSends(where predicate: @escaping @Sendable (String) -> Bool) {
        blockPredicate = predicate
        blockedReleased = false
    }

    public func releaseBlockedSends() {
        resumeBlockedSends(with: .success(()))
    }

    /// Lets only the held sends out whose stanza matches `predicate`. The others stay held, and so does any later match
    /// of `blockSends(where:)`.
    public func releaseBlockedSends(where predicate: @Sendable (String) -> Bool) {
        resumeBlockedSends(where: predicate, with: .success(()))
    }

    /// Like `releaseBlockedSends()`, but each held send throws `error` instead of going out.
    public func failBlockedSends(with error: any Error) {
        resumeBlockedSends(with: .failure(error))
    }

    /// Like `releaseBlockedSends(where:)`, but each of these held sends throws `error` instead of going out. Later matches
    /// stay held as well.
    public func failBlockedSends(with error: any Error, where predicate: @Sendable (String) -> Bool) {
        resumeBlockedSends(where: predicate, with: .failure(error))
    }

    private func resumeBlockedSends(where predicate: (String) -> Bool, with result: Result<Void, any Error>) {
        let resumed = blockedSends.filter { predicate($0.stanza) }
        blockedSends.removeAll { predicate($0.stanza) }
        for send in resumed {
            send.continuation.resume(with: result)
        }
    }

    /// How many sends `blockSends(where:)` holds at the moment.
    public var blockedSendCount: Int {
        blockedSends.count
    }

    /// Suspends until `blockSends(where:)` holds a send, so a test acts on it only once it is actually in flight.
    public func waitForBlockedSend() async {
        guard blockedSends.isEmpty else { return }
        await withCheckedContinuation { blockedSendWaiters.append($0) }
    }

    private func resumeBlockedSends(with result: Result<Void, any Error>) {
        blockedReleased = true
        resumeBlockedSends(where: { _ in true }, with: result)
    }

    /// Feeds `reply`'s result for a sent stanza back as received, from inside `send`, so a scripted server reply
    /// cannot land before the stanza it answers.
    public func autoReply(_ reply: @escaping @Sendable (String) -> String?) {
        autoReplies.append(reply)
    }

    /// Answers each disco#info request sent to `entity` with a result from `entity` that lists `features`.
    public func answerDiscoInfo(of entity: String, features: [String] = []) {
        let featureElements = features.map { "<feature var='\($0)'/>" }.joined()
        replyToDiscoInfo(of: entity) { id in
            "<iq type='result' id='\(id)' from='\(entity)'><query xmlns='\(XMPPNamespaces.discoInfo)'>\(featureElements)</query></iq>"
        }
    }

    /// Answers each disco#info request sent to `entity` with a `service-unavailable` error from `entity`.
    public func refuseDiscoInfo(of entity: String) {
        replyToDiscoInfo(of: entity) { id in
            "<iq type='error' id='\(id)' from='\(entity)'><error type='cancel'>"
                + "<service-unavailable xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
        }
    }

    private func replyToDiscoInfo(of entity: String, with reply: @escaping @Sendable (String) -> String) {
        autoReply { stanza in
            guard stanza.hasPrefix("<iq "), stanza.contains("type=\"get\""), stanza.contains("to=\"\(entity)\""),
                  stanza.contains(XMPPNamespaces.discoInfo), let id = extractIQID(from: stanza) else { return nil }
            return reply(id)
        }
    }

    /// Plays a server whose upload service grants each request a slot at `link`.
    public func grantUploads(to link: String) {
        autoReply { stanza in
            guard let id = stanza.firstMatch(of: /\sid=["']([^"']+)["']/)?.output.1,
                  let to = stanza.firstMatch(of: /\sto=["']([^"']+)["']/)?.output.1 else { return nil }
            let body: String? = if stanza.contains("disco#items") {
                "<query xmlns='http://jabber.org/protocol/disco#items'><item jid='upload.example.com'/></query>"
            } else if stanza.contains("disco#info"), to == "upload.example.com" {
                "<query xmlns='http://jabber.org/protocol/disco#info'><feature var='urn:xmpp:http:upload:0'/></query>"
            } else if stanza.contains("urn:xmpp:http:upload:0") {
                "<slot xmlns='urn:xmpp:http:upload:0'><put url='\(link)'/><get url='\(link)'/></slot>"
            } else {
                nil
            }
            return body.map { "<iq type='result' id='\(id)' from='\(to)'>\($0)</iq>" }
        }
    }

    /// Answers each stream-management `<r/>` with an `<a/>` carrying `sm`'s outgoing counter as it stands when the
    /// request is sent, which is what a server that processed every stanza would report.
    public func ackSyncRequests(from sm: StreamManagementModule) {
        autoReply { stanza in
            guard stanza.hasPrefix("<r "), let counter = sm.resumeState?.outgoingCounter else { return nil }
            return "<a xmlns='urn:xmpp:sm:3' h='\(counter)'/>"
        }
    }
}
