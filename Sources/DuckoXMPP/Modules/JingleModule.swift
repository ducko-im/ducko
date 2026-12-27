// Split candidate.
// swiftlint:disable file_length
import Logging
import struct os.OSAllocatedUnfairLock

private let log = Logger(label: "im.ducko.xmpp.jingle")

/// How long a Jingle transfer waits for each end it cannot force.
public struct JingleTiming: Sendable {
    /// How long a receive that holds every byte, or whose peer ended it, waits for the stream to end.
    public let endOfStreamWait: Duration
    /// How long a finished receive waits for a checksum the offer promised.
    public let checksumWait: Duration
    /// How long received data or a peer's end waits for this side to claim the receive.
    public let unclaimedReceiveExpiry: Duration
    /// How long a finished send waits for the receiver to confirm it.
    public let senderConfirmationWait: Duration
    /// How long a dial to a nominated proxy may take before it counts as a proxy error. Shorter than the socket's own
    /// default, because a proxy is optional: waiting on an unreachable one only delays the IBB fallback that follows.
    public let proxyConnectWait: Duration
    /// How long a send the peer accepted waits for a transport to become ready before it gives up.
    public let transportReadyWait: Duration
    /// How long a SOCKS5 send waits for the peer to take more bytes before it gives up.
    public let sendStallWait: Duration
    /// How long a receive waits for the peer to send more bytes before it gives up.
    public let receiveStallWait: Duration
    /// How long a session not yet carrying data outlives its peer's unavailable presence, so a peer that comes back or
    /// keeps negotiating is not cut off by a presence flicker.
    public let peerUnavailableGrace: Duration
    /// How long a transfer whose bytestream broke waits for the peer's session-terminate, so the reason the peer ended it
    /// wins over the broken stream.
    public let peerEndGrace: Duration

    public init(
        endOfStreamWait: Duration = .seconds(15),
        checksumWait: Duration = .seconds(10),
        unclaimedReceiveExpiry: Duration = .seconds(60),
        senderConfirmationWait: Duration = .seconds(30),
        proxyConnectWait: Duration = .seconds(2),
        transportReadyWait: Duration = .seconds(120),
        sendStallWait: Duration = .seconds(30),
        receiveStallWait: Duration = .seconds(30),
        peerUnavailableGrace: Duration = .seconds(10),
        peerEndGrace: Duration = .seconds(3)
    ) {
        self.endOfStreamWait = endOfStreamWait
        self.checksumWait = checksumWait
        self.unclaimedReceiveExpiry = unclaimedReceiveExpiry
        self.senderConfirmationWait = senderConfirmationWait
        self.proxyConnectWait = proxyConnectWait
        self.transportReadyWait = transportReadyWait
        self.sendStallWait = sendStallWait
        self.receiveStallWait = receiveStallWait
        self.peerUnavailableGrace = peerUnavailableGrace
        self.peerEndGrace = peerEndGrace
    }
}

/// Implements XEP-0166 Jingle and XEP-0234 Jingle File Transfer —
/// handles session negotiation for peer-to-peer file transfers.
///
/// Also handles XEP-0260 SOCKS5 transport negotiation: discovers Proxy65
/// services, builds transport candidates, and orchestrates SOCKS5 connections.
///
/// Removing a session under the state lock is a session's terminal commit, and only the path that removes it reports the
/// outcome. A successful end is committed by the task that owns the transfer (the receive's claim or a running send); peer
/// stanzas and wait limits only record it and wake that owner.
public final class JingleModule: XMPPModule, Sendable { // swiftlint:disable:this type_body_length
    // MARK: - Types

    /// Errors from the Jingle module.
    public enum JingleError: Error, Equatable {
        case notConnected
        case sessionNotFound
        case noConnectedJID
        case alreadyAccepted
        case transportNegotiationFailed(String)
        case transportFailed(String)
        /// The session of an offer ended before the offer's initiation returned, and the session's failure event says why.
        case sessionEnded
    }

    enum ChecksumResult: Equatable {
        case verified
        case mismatch(expected: String, computed: String)
        case unsupportedAlgorithm(String)
    }

    struct ProxyInfo {
        let jid: String
        let host: String
        let port: UInt16
    }

    /// A proxy bytestream this side has connected to but which carries nothing until the offering party activates it
    /// (XEP-0260 §2.4). Kept separate from the session's active connection so neither a transport wait nor a claim can take it early.
    struct PendingProxy {
        let connection: SOCKS5Connection
        let cid: String
    }

    private struct TerminateSnapshot {
        let session: JingleSession
        let resources: SessionResources
    }

    /// How the peer ended a receive without failing it.
    enum PeerEnd {
        case ibbClosed
        case terminatedSuccess
    }

    /// The receiving side of a session. The transfer contract is copied in when the session is created.
    struct ReceiveState {
        let expectedSize: Int64
        let offeredChecksum: JingleChecksumInfo?
        let checksumPromised: Bool
        var sessionInfoChecksum: JingleChecksumInfo?
        var peerEnd: PeerEnd?
        var isClaimed = false
        /// Wakes a claimed receive: an IBB receive once its stream ended, its end-of-stream wait elapsed, or its
        /// blocks stalled, and a SOCKS5 receive whose read ended short once the peer ended the session or the peer-end
        /// grace elapsed.
        var wake: CheckedContinuation<Void, Error>?
        var checksumWait: CheckedContinuation<Void, Error>?
        var expiryTask: Task<Void, Never>?
        var endOfStreamTask: Task<Void, Never>?
        /// When the last IBB block arrived, from which a claimed receive's stall wait counts.
        var lastBlockAt: ContinuousClock.Instant?
        var stallTask: Task<Void, Never>?

        init(content: JingleContent) {
            let description = content.description
            self.expectedSize = description.size
            self.offeredChecksum = description.hash.map {
                JingleChecksumInfo(contentName: content.name, algo: description.hashAlgo ?? "", hash: $0)
            }
            self.checksumPromised = description.hashUsed
        }
    }

    /// How the receiver confirmed a send.
    enum SendConfirmation {
        case received
        case terminatedSuccess
    }

    /// The sending side of a session, created when a send starts and kept until the session ends.
    struct SendState {
        let transport: JingleTransportKind
        var confirmation: SendConfirmation?
        /// Set while `sendFileData` runs, which then owns committing the session's successful end.
        var isOwnerActive = true
        var wait: CheckedContinuation<Void, Error>?
        /// Ends the session once the confirmation wait elapses. Cancelled with the session, so it can never end a later
        /// session that reuses this sid.
        var cleanupTask: Task<Void, Never>?
    }

    /// How a claimed receive reads its bytes.
    private enum ReceiveTransport {
        case socks5(SOCKS5Connection)
        case ibb
    }

    /// What a send needs, captured when it starts.
    struct SendStart {
        let context: ModuleContext
        /// The session this send started on, so it acts on no later session that reused the sid.
        let offerID: String
        let peer: FullJID
        let connection: SOCKS5Connection?
        let ibbState: IBBSessionState?
    }

    /// What a claim task needs, captured when it claims the receive.
    private struct ReceiveClaim {
        let context: ModuleContext
        let expectedSize: Int64
        let transport: ReceiveTransport
        let expiryTask: Task<Void, Never>?
        /// The session this claim was taken against, so its owner cannot commit an end against a later session that
        /// reused the sid while the owner was waiting.
        let offerID: String
    }

    /// A receive removed by its owner, with what its notifications need.
    private struct CommittedReceive {
        let peer: FullJID
        let content: JingleContent
        let peerEnd: PeerEnd?
        let resources: SessionResources
    }

    /// Outcome of registering a wait under the lock.
    enum WaitRegistration {
        case gone
        case ready
        case waiting
    }

    /// How a send's start resolved under the lock.
    private enum SendStartResolution {
        case started(SendStart)
        case refused(JingleError)
        /// The transport was not ready, so the session was removed in the same critical section that found it so.
        case unready(SessionResources, ModuleContext)
    }

    /// Sentinel CID for connections accepted by the local listener.
    static let listenerCID = "direct-listener"

    /// Default block size for IBB transport (bytes per data chunk).
    private static let defaultIBBBlockSize = 16384

    // MARK: - State

    struct SessionResources {
        let offerID: String
        var session: JingleSession?
        var connection: SOCKS5Connection?
        var pendingProxy: PendingProxy?
        /// A connection this side's listener accepted that the peer has not yet nominated with candidate-used. It carries
        /// nothing until then (XEP-0260 §2.4), so a peer's candidate-error can still switch the session to IBB.
        var pendingDirect: SOCKS5Connection?
        /// The direct candidate the peer nominated with candidate-used, kept so a connection the listener accepts
        /// afterwards is promoted at once.
        var nominatedDirectCID: String?
        var nomination = CandidateNomination()
        var listener: SOCKS5Listener?
        var ibb: IBBSessionState?
        var transportWait: CheckedContinuation<Void, Error>?
        var receive: ReceiveState?
        var send: SendState?
        /// Abandons a send the peer accepted once no transport became ready in time.
        var transportDeadline: Task<Void, Never>?
        var progressMeter: TransferProgressMeter?
        /// Ends the session once its peer went unavailable and stayed silent for the grace period.
        var peerGoneTask: Task<Void, Never>?

        var continuations: SessionContinuations {
            SessionContinuations(
                transport: transportWait, wake: receive?.wake, checksumWait: receive?.checksumWait, sendWait: send?.wait,
                tasks: [
                    receive?.expiryTask, receive?.endOfStreamTask, receive?.stallTask, send?.cleanupTask, transportDeadline, peerGoneTask
                ].compactMap(\.self)
            )
        }

        func closeTransport() async {
            await connection?.close()
            await pendingProxy?.connection.close()
            await pendingDirect?.close()
            await nomination.dialed?.close()
            await listener?.close()
        }

        func cancel(with error: any Error) {
            continuations.cancel(with: error)
            Task { await closeTransport() }
        }

        mutating func takeTransportWait() -> CheckedContinuation<Void, Error>? {
            defer { transportWait = nil }
            return transportWait
        }

        mutating func takePendingProxy() -> PendingProxy? {
            defer { pendingProxy = nil }
            return pendingProxy
        }

        mutating func takePendingDirect() -> SOCKS5Connection? {
            defer { pendingDirect = nil }
            return pendingDirect
        }

        mutating func takeListener() -> SOCKS5Listener? {
            defer { listener = nil }
            return listener
        }
    }

    struct State {
        var context: ModuleContext?
        var resources: [String: SessionResources] = [:]
        var cachedProxy65: ProxyInfo?
        var ibbSIDToJingleSID: [String: String] = [:]
        /// Set once the connection is closing, after which no session starts.
        var isClosing = false
    }

    let state: OSAllocatedUnfairLock<State>
    let timing: JingleTiming
    /// Takes the requests of calls, which share the Jingle namespace with file transfers.
    let callModule: JingleCallModule?
    private let localAddresses: @Sendable () -> [NetworkInterfaces.Address]
    private let startListener: @Sendable (SOCKS5Listener) async throws -> UInt16

    public var features: [String] {
        [XMPPNamespaces.jingle, XMPPNamespaces.jingleFileTransfer,
         XMPPNamespaces.jingleS5B, XMPPNamespaces.jingleIBB,
         XMPPNamespaces.hashes2] + HashAlgorithm.allCases.map(\.feature)
    }

    /// - Parameter offersDirectCandidates: When `false`, no session offers this host's addresses as candidates. A
    ///   transfer this side starts then needs the server's proxy, a candidate the peer offers, or the in-band fallback.
    public convenience init(callModule: JingleCallModule? = nil, timing: JingleTiming = .init(), offersDirectCandidates: Bool = true) {
        self.init(
            callModule: callModule,
            timing: timing,
            localAddresses: { offersDirectCandidates ? NetworkInterfaces.localAddresses() : [] },
            startListener: { try await $0.start() }
        )
    }

    init(
        callModule: JingleCallModule? = nil,
        timing: JingleTiming = .init(),
        localAddresses: @escaping @Sendable () -> [NetworkInterfaces.Address],
        startListener: @escaping @Sendable (SOCKS5Listener) async throws -> UInt16
    ) {
        self.callModule = callModule
        self.timing = timing
        self.localAddresses = localAddresses
        self.startListener = startListener
        self.state = OSAllocatedUnfairLock(initialState: State())
    }

    public func setUp(_ context: ModuleContext) {
        state.withLock { $0.context = context }
    }

    // MARK: - IQ Handling

    public func handleIQ(_ iq: XMPPIQ) throws -> Bool {
        guard iq.isSet, let child = iq.childElement else { return false }

        if child.name == "jingle", child.namespace == XMPPNamespaces.jingle {
            handleJingleIQ(iq, jingle: child)
            return true
        } else if child.namespace == XMPPNamespaces.ibb {
            handleIBBIQ(iq, child: child)
            return true
        }
        return false
    }

    private func handleJingleIQ(_ iq: XMPPIQ, jingle: XMLElement) {
        guard let context = state.withLock({ $0.context }) else { return }
        guard let actionStr = jingle.attribute("action"),
              let action = JingleAction(rawValue: actionStr),
              let sid = jingle.attribute("sid") else {
            log.debug("Rejecting a Jingle request without a known action or a sid")
            replyBadRequest(to: iq, context: context)
            return
        }

        let (session, hasResources) = state.withLock { ($0.resources[sid]?.session, $0.resources[sid] != nil) }
        if !hasResources, handOverToCalls(action, jingle: jingle, iq: iq, sid: sid) { return }

        // `XMPPClient` dispatches IQs serially, so the sender stays verified for the handler below, and the conflict check
        // keeps a live sid from being replaced.
        if action == .sessionInitiate {
            guard !hasResources else {
                log.debug("Rejecting session-initiate for a live sid: \(sid)")
                reply(.tieBreak, to: iq, context: context)
                return
            }
        } else {
            guard let session, iq.from == .full(session.peer) else {
                log.debug("Rejecting \(actionStr) for an unknown session, sid: \(sid)")
                replyError(to: iq, type: .cancel, condition: .itemNotFound, jingleCondition: .unknownSession, context: context)
                return
            }
            notePeerActivity(sid: sid)
        }

        if let refusal = refusal(of: jingle, action: action, sid: sid) {
            log.debug("Refusing \(actionStr), sid: \(sid)")
            reply(refusal, to: iq, context: context)
            return
        }
        handle(action, jingle: jingle, iq: iq, sid: sid, context: context)
    }

    /// Handles a request that passed the session and payload checks, first acknowledging the actions that get no reply
    /// of their own.
    private func handle(_ action: JingleAction, jingle: XMLElement, iq: XMPPIQ, sid: String, context: ModuleContext) {
        switch action {
        case .sessionInitiate, .sessionAccept, .sessionTerminate, .sessionInfo,
             .transportInfo, .transportReplace, .contentAdd:
            acknowledgeIQ(iq, context: context)
        case .transportAccept, .transportReject, .contentAccept, .contentModify, .contentReject, .contentRemove,
             .descriptionInfo, .securityInfo:
            break
        }

        switch action {
        case .sessionInitiate:
            handleSessionInitiate(jingle, from: iq.from, sid: sid, context: context)
        case .sessionAccept:
            handleSessionAccept(jingle, sid: sid, context: context)
        case .sessionTerminate:
            handleSessionTerminate(jingle, sid: sid, context: context)
        case .transportInfo:
            handleTransportInfo(jingle, sid: sid, context: context)
        case .transportReplace:
            handleTransportReplace(jingle, sid: sid, from: iq.from, context: context)
        case .transportAccept:
            handleTransportAccept(iq, jingle: jingle, sid: sid, context: context)
        case .transportReject:
            handleTransportReject(iq, sid: sid, context: context)
        case .sessionInfo:
            handleSessionInfo(jingle, sid: sid, context: context)
        case .contentAdd:
            handleContentAdd(jingle, sid: sid, context: context)
        case .contentAccept, .contentReject:
            replyOutOfOrder(to: iq, context: context)
        case .contentModify:
            // A file transfer keeps the direction it was offered with (XEP-0166 §7.2 lets the recipient refuse).
            replyError(to: iq, type: .cancel, condition: .notAcceptable, context: context)
        case .contentRemove:
            handleContentRemove(jingle, iq: iq, sid: sid, context: context)
        case .descriptionInfo, .securityInfo:
            reply(.unsupportedInfo, to: iq, context: context)
        }
    }

    func acknowledgeIQ(_ iq: XMPPIQ, context: ModuleContext) {
        guard let result = XMPPIQ.resultReply(for: iq) else { return }
        Task {
            do {
                try await context.sendStanza(result)
            } catch {
                log.warning("Failed to acknowledge IQ: \(error)")
            }
        }
    }

    /// Replies to `iq` with an error holding a stanza `condition` and, for Jingle errors, a `jingleCondition`.
    func replyError(
        to iq: XMPPIQ,
        type: XMPPStanzaError.ErrorType,
        condition: XMPPStanzaError.Condition,
        jingleCondition: JingleErrorCondition? = nil,
        context: ModuleContext
    ) {
        guard let errorIQ = XMPPIQ.errorReply(
            for: iq, type: type, condition: condition, applicationCondition: jingleCondition?.element
        ) else { return }
        Task {
            do {
                try await context.sendStanza(errorIQ)
            } catch {
                log.warning("Failed to send IQ error: \(error)")
            }
        }
    }

    private func replyOutOfOrder(to iq: XMPPIQ, context: ModuleContext) {
        replyError(to: iq, type: .cancel, condition: .unexpectedRequest, jingleCondition: .outOfOrder, context: context)
    }

    // MARK: - Action Handlers

    private func handleSessionInitiate(_ jingle: XMLElement, from: JID?, sid: String, context: ModuleContext) {
        guard let from,
              case let .full(fullJID) = from else {
            log.warning("Invalid session-initiate: missing or bare from JID")
            return
        }

        guard let contentElement = jingle.child(named: "content"),
              let content = JingleContent(from: contentElement) else {
            log.debug("Declining a session-initiate with missing or malformed content, sid: \(sid)")
            refuseSessionInitiate(sid: sid, peer: fullJID, reason: .decline, context: context)
            return
        }

        switch content.effectiveSenders {
        case .initiator, .both:
            break
        case .responder, .none:
            // This side only receives files the peer offers, so a request for a file is declined.
            log.debug("Declining a session-initiate that offers no file, sid: \(sid)")
            refuseSessionInitiate(sid: sid, peer: fullJID, reason: .decline, context: context)
            return
        }

        guard !Self.requiresUnsupportedRange(jingle, fullSize: content.description.size) else {
            // Nothing here resumes a transfer, so a partial offer would land a fragment under the whole file's name.
            log.debug("Declining a session-initiate that offers only part of a file, sid: \(sid)")
            refuseSessionInitiate(sid: sid, peer: fullJID, reason: .decline, context: context)
            return
        }

        let session = JingleSession(peer: fullJID, role: .responder, content: content)
        let admission = state.withLock { state -> (isClosing: Bool, offerID: String?) in
            guard !state.isClosing else { return (true, nil) }
            return (false, Self.addSession(session, sid: sid, state: &state))
        }
        guard !admission.isClosing else {
            log.debug("Refusing a session-initiate while the connection closes, sid: \(sid)")
            refuseSessionInitiate(sid: sid, peer: fullJID, reason: .gone, context: context)
            return
        }
        guard let offerID = admission.offerID else {
            log.debug("Refusing a session-initiate whose IBB stream another session holds, sid: \(sid)")
            refuseSessionInitiate(sid: sid, peer: fullJID, reason: .failedTransport, context: context)
            return
        }

        let offer = JingleFileOffer(
            offerID: offerID,
            sid: sid,
            from: fullJID,
            fileName: content.description.name,
            fileSize: content.description.size,
            mediaType: content.description.mediaType
        )
        context.emitEvent(.jingleFileTransferReceived(offer))
    }

    /// Ends a session-initiate this side will not take. Nothing was stored for it, so its sid stays free.
    private func refuseSessionInitiate(sid: String, peer: FullJID, reason: JingleTerminateReason, context: ModuleContext) {
        Task {
            do {
                try await sendSessionTerminate(sid: sid, peer: peer, reason: reason, context: context)
            } catch {
                log.warning("Failed to refuse a session-initiate: \(error)")
            }
        }
    }

    /// Stores a new session, stamped so a later session reusing this sid is distinguishable. A responder's session
    /// also gets its receiving state, and a session offered over IBB its stream. Returns the session's offer id, or
    /// `nil` when another session holds that stream. Must be called within a state.withLock.
    @discardableResult
    private static func addSession(_ session: JingleSession, sid: String, state: inout State) -> String? {
        if case let .ibb(transport) = session.content.transport, state.ibbSIDToJingleSID[transport.sid] != nil { return nil }
        var stamped = session
        let offerID = state.resources[sid]?.offerID ?? makeOfferID()
        if state.resources[sid] == nil { state.resources[sid] = SessionResources(offerID: offerID) }
        stamped.offerID = offerID
        state.resources[sid]?.session = stamped
        if stamped.role == .responder {
            state.resources[sid]?.receive = ReceiveState(content: stamped.content)
        }
        if case let .ibb(transport) = stamped.content.transport { adoptIBBStream(transport, sid: sid, state: &state) }
        return stamped.offerID
    }

    /// Makes `transport` the session's stream, releasing one it replaces. Must be called within a state.withLock.
    private static func adoptIBBStream(_ transport: IBBTransport, sid: String, state: inout State) {
        if let previous = state.resources[sid]?.ibb, state.ibbSIDToJingleSID[previous.ibbSID] == sid {
            state.ibbSIDToJingleSID.removeValue(forKey: previous.ibbSID)
        }
        state.resources[sid]?.ibb = IBBSessionState(ibbSID: transport.sid, blockSize: transport.blockSize)
        state.ibbSIDToJingleSID[transport.sid] = sid
        state.resources[sid]?.session?.selectedTransport = .ibb
    }

    /// The session under `sid`, when it is the one `offerID` names. A nil `offerID` names whichever session holds the sid.
    static func session(_ sid: String, offerID: String?, in state: State) -> JingleSession? {
        guard let session = state.resources[sid]?.session, offerID == nil || session.offerID == offerID else { return nil }
        return session
    }

    private func handleSessionInfo(_ jingle: XMLElement, sid: String, context: ModuleContext) {
        if let checksum = jingle.child(named: "checksum", namespace: XMPPNamespaces.jingleFileTransfer) {
            let contentName = checksum.attribute("name") ?? ""
            guard let file = checksum.child(named: "file"),
                  let hashElement = HashAlgorithm.preferredHash(in: file),
                  let algo = hashElement.attribute("algo"),
                  let hashValue = hashElement.textContent else {
                log.warning("session-info checksum: malformed element for sid: \(sid)")
                return
            }
            let info = JingleChecksumInfo(contentName: contentName, algo: algo, hash: hashValue)
            let checksumWait = state.withLock { state -> CheckedContinuation<Void, Error>? in
                guard var receive = state.resources[sid]?.receive else { return nil }
                receive.sessionInfoChecksum = info
                let wait = receive.checksumWait
                receive.checksumWait = nil
                state.resources[sid]?.receive = receive
                return wait
            }
            checksumWait?.resume()
            context.emitEvent(.jingleChecksumReceived(sid: sid, checksum: info))
            return
        }

        if jingle.child(named: "received", namespace: XMPPNamespaces.jingleFileTransfer) != nil {
            let sendWait = state.withLock { state -> CheckedContinuation<Void, Error>? in
                guard var send = state.resources[sid]?.send else { return nil }
                if send.confirmation == nil {
                    send.confirmation = .received
                }
                let wait = send.wait
                send.wait = nil
                state.resources[sid]?.send = send
                return wait
            }
            sendWait?.resume()
        }
    }

    // MARK: - Content Action Handlers

    /// Adding contents to a session is unsupported, so every offered content is rejected.
    private func handleContentAdd(_ jingle: XMLElement, sid: String, context: ModuleContext) {
        let contents = jingle.children(named: "content").compactMap { element -> XMLElement? in
            guard let name = element.attribute("name"), let creator = element.attribute("creator") else { return nil }
            return XMLElement(name: "content", attributes: ["creator": creator, "name": name])
        }
        let peer = state.withLock { $0.resources[sid]?.session?.peer }
        guard !contents.isEmpty, let peer else {
            log.warning("content-add without content elements for sid: \(sid)")
            return
        }

        Task {
            var iq = XMPPIQ(type: .set, to: .full(peer), id: context.generateID())
            var jingle = XMLElement(
                name: "jingle",
                namespace: XMPPNamespaces.jingle,
                attributes: ["action": JingleAction.contentReject.rawValue, "sid": sid]
            )
            for content in contents {
                jingle.addChild(content)
            }
            iq.element.addChild(jingle)
            do {
                try await context.sendStanza(iq)
            } catch {
                log.warning("Failed to send content-reject: \(error)")
            }
        }
    }

    private func handleContentRemove(_ jingle: XMLElement, iq: XMPPIQ, sid: String, context: ModuleContext) {
        let names = jingle.children(named: "content").compactMap { $0.attribute("name") }
        let session = state.withLock { $0.resources[sid]?.session }
        guard let session, !names.isEmpty, names.allSatisfy({ $0 == session.content.name }) else {
            replyOutOfOrder(to: iq, context: context)
            return
        }

        acknowledgeIQ(iq, context: context)
        abandonTransport(sid: sid, offerID: session.offerID, reason: .cancel, terminateReason: .cancel, context: context)
    }

    private func handleSessionAccept(_ jingle: XMLElement, sid: String, context: ModuleContext) {
        let accepted = state.withLock { state -> JingleSession? in
            guard let session = state.resources[sid]?.session, session.role == .initiator else { return nil }
            // Armed before the range check: a rejected range abandons the session, which cancels the deadline with it.
            startTransportDeadline(sid: sid, offerID: session.offerID, state: &state)
            Self.takeResponderCandidates(in: jingle, sid: sid, state: &state)
            return session
        }
        guard let accepted else {
            log.debug("Ignoring session-accept for a session this side did not initiate, sid: \(sid)")
            return
        }

        guard !Self.requiresUnsupportedRange(jingle, fullSize: accepted.content.description.size) else {
            // Sending a slice would need a resume this side does not implement, and sending the whole file would not be
            // what the peer accepted.
            log.debug("Failing a session-accept that asks for part of the file, sid: \(sid)")
            abandonTransport(sid: sid, offerID: accepted.offerID, reason: .cancel, terminateReason: .cancel, context: context)
            return
        }

        Task { await beginTransportConnection(sid: sid, offerID: accepted.offerID, context: context) }
    }

    /// Starts the deadline by which a send the peer accepted needs a ready transport. A repeated session-accept keeps the
    /// first one. Must be called within a state.withLock.
    private func startTransportDeadline(sid: String, offerID: String, state: inout State) {
        guard state.resources[sid]?.transportDeadline == nil else { return }
        let wait = timing.transportReadyWait
        state.resources[sid]?.transportDeadline = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self else { return }
            transportDeadlineExpired(sid: sid, offerID: offerID)
        }
    }

    private func transportDeadlineExpired(sid: String, offerID: String) {
        guard let context = state.withLock({ $0.context }) else { return }
        abandonTransport(sid: sid, offerID: offerID, reason: .timeout, terminateReason: .timeout, context: context) { state in
            !Self.isTransportReady(sid: sid, in: state)
        }
    }

    /// Whether any content's `<range/>` asks for anything but the whole file: every present `offset` must be zero and
    /// every present `length` the full size. Read from the raw elements, so content that fails to parse cannot slip a
    /// range past the check.
    private static func requiresUnsupportedRange(_ jingle: XMLElement, fullSize: Int64) -> Bool {
        jingle.children(named: "content").contains { content in
            guard let description = content.child(named: "description", namespace: XMPPNamespaces.jingleFileTransfer),
                  let range = description.child(named: "file")?.child(named: "range") else { return false }
            if let offset = range.attribute("offset"), Int64(offset) != 0 { return true }
            if let length = range.attribute("length"), Int64(length) != fullSize { return true }
            return false
        }
    }

    private func handleSessionTerminate(_ jingle: XMLElement, sid: String, context: ModuleContext) {
        guard let failure = JingleTransferFailureReason(terminationReason: parseTerminateReason(jingle)) else {
            handleSuccessTerminate(sid: sid, context: context)
            return
        }

        // The peer's stanza names whichever session holds the sid as it arrives.
        let removed = state.withLock { state -> SessionResources? in
            guard state.resources[sid]?.session != nil else { return nil }
            return detachSessionResources(sid: sid, state: &state)
        }
        guard let removed else {
            log.debug("Ignoring session-terminate for unknown sid: \(sid)")
            return
        }
        // Whoever is waiting learns the peer's reason, such as a decline, rather than that the session went missing.
        removed.cancel(with: JingleError.transportFailed(failure.displayText))
        context.emitEvent(.jingleFileTransferFailed(sid: sid, offerID: removed.offerID, reason: failure))
    }

    private func handleSuccessTerminate(sid: String, context: ModuleContext) {
        let role = state.withLock { $0.resources[sid]?.session?.role }
        switch role {
        case nil:
            log.debug("Ignoring session-terminate for unknown sid: \(sid)")
        case .initiator?:
            handleSenderSuccessTerminate(sid: sid, context: context)
        case .responder?:
            handlePeerSuccessEnd(sid: sid, end: .terminatedSuccess, context: context)
        }
    }

    /// Outcome of a receiver's success terminate on a sending session.
    private enum SenderTerminateResolution {
        case recorded(CheckedContinuation<Void, Error>?)
        case committed(JingleTransportKind, SessionResources)
        case notStarted(offerID: String)
    }

    private func handleSenderSuccessTerminate(sid: String, context: ModuleContext) {
        let resolution = state.withLock { state -> SenderTerminateResolution? in
            guard let offerID = state.resources[sid]?.session?.offerID else { return nil }
            guard var send = state.resources[sid]?.send else { return .notStarted(offerID: offerID) }
            guard !send.isOwnerActive else {
                send.confirmation = .terminatedSuccess
                let wait = send.wait
                send.wait = nil
                state.resources[sid]?.send = send
                return .recorded(wait)
            }
            guard let resources = detachSessionResources(sid: sid, state: &state) else { return nil }
            return .committed(send.transport, resources)
        }

        switch resolution {
        case nil:
            log.debug("Ignoring session-terminate for unknown sid: \(sid)")
        case let .recorded(wait):
            wait?.resume()
        case let .committed(transport, resources):
            resources.cancel(with: JingleError.sessionNotFound)
            context.emitEvent(.jingleFileTransferCompleted(sid: sid, offerID: resources.offerID, transport: transport))
        case let .notStarted(offerID):
            abandonTransport(sid: sid, offerID: offerID, reason: .cancel, terminateReason: nil, context: context)
        }
    }

    /// Outcome of a peer's successful end on a receiving session.
    private enum PeerSuccessEndResolution {
        case recorded(wake: CheckedContinuation<Void, Error>?)
        case nothingClaimable(offerID: String)
    }

    /// Records a peer's successful end of a receive and wakes its claim, or fails a receive with nothing left to claim.
    private func handlePeerSuccessEnd(sid: String, end: PeerEnd, context: ModuleContext) {
        let resolution = state.withLock { state -> PeerSuccessEndResolution? in
            guard let offerID = state.resources[sid]?.session?.offerID, var receive = state.resources[sid]?.receive else { return nil }
            let hasBufferedBytes = state.resources[sid]?.ibb?.receivedData.isEmpty == false
            let hasConnection = state.resources[sid]?.connection != nil
            guard hasBufferedBytes || receive.isClaimed || hasConnection else { return .nothingClaimable(offerID: offerID) }

            if receive.peerEnd == nil || end == .terminatedSuccess {
                receive.peerEnd = end
            }
            let wake = receive.wake
            receive.wake = nil
            if !receive.isClaimed {
                startUnclaimedExpiry(sid: sid, offerID: offerID, receive: &receive)
            } else if wake == nil, hasConnection {
                armEndOfStream(sid: sid, offerID: offerID, receive: &receive)
            }
            state.resources[sid]?.receive = receive
            return .recorded(wake: wake)
        }

        switch resolution {
        case nil:
            log.debug("Ignoring a peer's end for an unknown receive, sid: \(sid)")
        case let .recorded(wake):
            wake?.resume()
        case let .nothingClaimable(offerID):
            abandonTransport(sid: sid, offerID: offerID, reason: .incomplete, terminateReason: nil, context: context)
        }
    }

    private func handleTransportInfo(_ jingle: XMLElement, sid: String, context: ModuleContext) {
        switch TransportInfoPayload(in: jingle) {
        case let .candidateUsed(cid)?:
            handleCandidateUsed(sid: sid, cid: cid, context: context)
        case .candidateError?:
            handleCandidateError(sid: sid, context: context)
        case .proxyError?:
            handleProxyError(sid: sid, context: context)
        case let .activated(cid)?:
            handleProxyActivated(sid: sid, cid: cid)
        case nil:
            log.warning("transport-info without a transport payload for sid: \(sid)")
        }
    }

    private func handleCandidateUsed(sid: String, cid: String, context: ModuleContext) {
        let session = state.withLock { $0.resources[sid]?.session }
        guard let session, Self.acceptsSOCKS5Outcome(session) else { return }

        // Only the initiator settles the nomination, and as responder this side offers no candidates to be used.
        guard session.role == .initiator, case let .socks5(transport) = session.content.transport,
              let candidate = transport.candidates.first(where: { $0.cid == cid }) else { return }
        recordPeerReport(.used(candidate), sid: sid, session: session, context: context)
    }

    /// Uses this side's candidate that the peer chose, once the nomination settled on it.
    func usePeerCandidate(_ candidate: SOCKS5Transport.Candidate, sid: String, session: JingleSession, context: ModuleContext) {
        switch candidate.type {
        case .direct:
            // The peer nominated this side's listener. Its connection carries the file once the listener has also
            // accepted it, in either order. The transport attempt closes the listener once its accept returns.
            let publication = state.withLock { state -> SOCKS5Publication? in
                guard Self.socks5OutcomeOpen(sid: sid, offerID: session.offerID, in: state) else { return nil }
                state.resources[sid]?.nominatedDirectCID = candidate.cid
                return Self.promoteNominatedDirect(sid: sid, state: &state)
            }
            publication?.commit()
        case .proxy:
            guard case let .socks5(transport) = session.content.transport else { return }
            Task {
                await connectAndActivateProxy(
                    sid: sid, candidate: candidate, transportSID: transport.sid, session: session, context: context
                )
            }
        }
    }

    /// A proxy-error means the nominated proxy's bytestream is dead (XEP-0260 §2.4). Both sides close a proxy socket they
    /// parked, and the initiator falls back to IBB itself. A responder cannot replace the transport, so it waits for the
    /// initiator's transport-replace.
    private func handleProxyError(sid: String, context: ModuleContext) {
        log.debug("Peer reported a proxy error for sid: \(sid)")
        let session = state.withLock { $0.resources[sid]?.session }
        switch session?.role {
        case .initiator?:
            releasePendingProxy(sid: sid)
            if let session { fallBackToIBB(sid: sid, offerID: session.offerID, context: context) }
        case .responder?:
            releasePendingProxy(sid: sid)
        case nil:
            log.debug("Ignoring a proxy-error for an unknown session, sid: \(sid)")
        }
    }

    /// `SOCKS5Connection.connect` counts its timeout in seconds, while the module's waits are `Duration`s.
    static func seconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }

    /// Whether `cid` names a proxy candidate of the transport this session offered.
    private static func isProxyCandidate(cid: String, in session: JingleSession) -> Bool {
        guard case let .socks5(transport) = session.content.transport,
              let candidate = transport.candidates.first(where: { $0.cid == cid }) else { return false }
        if case .proxy = candidate.type { return true }
        return false
    }

    /// The offering side activated the proxy it nominated, so the socket parked when this side connected is now a live
    /// bytestream (XEP-0260 §2.4). Publishing it here is what lets the transport wait and the claim reach it.
    private func handleProxyActivated(sid: String, cid: String?) {
        let promoted = state.withLock { state -> (publication: SOCKS5Publication?, stale: SOCKS5Connection?) in
            guard let pending = state.resources[sid]?.takePendingProxy() else { return (nil, nil) }
            // An activation can arrive after this session already settled on IBB, and promoting the parked socket then
            // would have the claim read a proxy stream nobody writes to while the bytes that did arrive sit unread.
            guard let session = state.resources[sid]?.session, Self.acceptsSOCKS5Outcome(session) else {
                return (nil, pending.connection)
            }
            return (Self.publishSOCKS5(pending.connection, type: .proxy, cid: cid ?? pending.cid, sid: sid, state: &state), nil)
        }
        if let stale = promoted.stale {
            Task { await stale.close() }
        }
        promoted.publication?.commit()
    }

    /// Connects to the proxy the peer nominated, activates it, and only then announces it (XEP-0260 §2.4-2.5).
    /// Announcing first would leave the peer reading a bytestream this side has no connection to write to.
    private func connectAndActivateProxy(
        sid: String,
        candidate: SOCKS5Transport.Candidate,
        transportSID: String,
        session: JingleSession,
        context: ModuleContext
    ) async {
        // The candidate was looked up by this cid, so it carries the one to announce and to record.
        let cid = candidate.cid
        let connection = SOCKS5Connection()
        do {
            try await connection.connect(
                host: candidate.host, port: candidate.port,
                destinationAddress: destinationAddress(in: session, candidateOfferedBy: .initiator),
                timeout: Self.seconds(timing.proxyConnectWait)
            )
            try await activateProxy(
                proxyJID: candidate.jid, targetJID: session.peer.description,
                transportSID: transportSID, context: context
            )
        } catch {
            log.info("Proxy activation failed: \(Self.socks5FailureText(error))")
            log.debug("The failed proxy activation was for sid \(sid): \(error)")
            await connection.close()
            // A dial that fails after its session ended or switched to IBB decides nothing: falling back would close the
            // transport that is carrying the file.
            let isCurrent = state.withLock { Self.socks5OutcomeOpen(sid: sid, offerID: session.offerID, in: $0) }
            guard isCurrent else { return }
            // XEP-0260 §2.4 asks the failing side to say so, and both sides to fall back rather than give up.
            sendTransportInfo(
                sid: sid, session: session, context: context, transportChild: XMLElement(name: "proxy-error")
            )
            fallBackToIBB(sid: sid, offerID: session.offerID, context: context)
            return
        }

        sendTransportInfo(
            sid: sid, session: session, context: context,
            transportChild: XMLElement(name: "activated", attributes: ["cid": cid])
        )

        let published = state.withLock { state -> (publication: SOCKS5Publication, unselected: SOCKS5Connection?)? in
            // A dial that finishes after its session ended or switched to IBB publishes nothing, and closes its own
            // connection below.
            guard Self.socks5OutcomeOpen(sid: sid, offerID: session.offerID, in: state) else { return nil }
            let unselected = state.resources[sid]?.takePendingDirect()
            return (Self.publishSOCKS5(connection, type: .proxy, cid: cid, sid: sid, state: &state), unselected)
        }
        guard let published else {
            await connection.close()
            return
        }
        // The peer chose the proxy, so a connection it made to this side's listener carries nothing.
        await published.unselected?.close()
        published.publication.commit()
    }

    /// The initiator's candidate-error decides nothing on a responder: the initiator follows it with a transport-replace
    /// or a session-terminate.
    private func handleCandidateError(sid: String, context: ModuleContext) {
        guard let session = state.withLock({ $0.resources[sid]?.session }), session.role == .initiator else { return }
        recordPeerReport(.error, sid: sid, session: session, context: context)
    }

    /// Proposes IBB in place of the SOCKS5 transport that failed for the session of `offerID`. A connection already
    /// published or awaiting proxy activation keeps the session; one the listener accepted without a nomination is
    /// dropped with the rest.
    func fallBackToIBB(sid: String, offerID: String, context: ModuleContext) {
        let transport = IBBTransport(sid: Self.makeStreamID(), blockSize: Self.defaultIBBBlockSize)
        let fallback = state.withLock { state -> (session: JingleSession, released: ReleasedSOCKS5)? in
            guard let session = Self.session(sid, offerID: offerID, in: state), session.role == .initiator,
                  Self.socks5OutcomeOpen(sid: sid, offerID: offerID, in: state) else {
                return nil
            }
            // Propose IBB fallback. Switching before the SOCKS5 resources close makes their late outcomes stale.
            state.resources[sid]?.session?.transportState = .replacePending
            Self.adoptIBBStream(transport, sid: sid, state: &state)
            return (session, Self.releaseSOCKS5(sid: sid, state: &state))
        }
        guard let fallback else {
            log.debug("Ignoring a SOCKS5 failure that calls for no fallback, sid: \(sid)")
            return
        }
        fallback.released.close()
        sendTransportReplace(sid: sid, ibbTransport: transport, session: fallback.session, context: context)
    }

    /// Whether a SOCKS5 outcome still applies, which stops once the session switches to IBB. An outcome for a session that
    /// ended or was abandoned finds no session before reaching this check.
    private static func acceptsSOCKS5Outcome(_ session: JingleSession) -> Bool {
        session.selectedTransport != .ibb
    }

    /// Whether a SOCKS5 outcome can still decide the transport of the session under `sid` (the one `offerID` names, when
    /// given): it still takes SOCKS5, and no connection is published or parked awaiting activation to own it. Must be
    /// called within a state.withLock.
    static func socks5OutcomeOpen(sid: String, offerID: String?, in state: State) -> Bool {
        guard let session = session(sid, offerID: offerID, in: state), acceptsSOCKS5Outcome(session) else { return false }
        return state.resources[sid]?.connection == nil && state.resources[sid]?.pendingProxy == nil
    }

    /// Publishes the listener's connection once the peer both reached it and nominated it. Must be called within a
    /// state.withLock.
    private static func promoteNominatedDirect(sid: String, state: inout State) -> SOCKS5Publication? {
        guard let cid = state.resources[sid]?.nominatedDirectCID, let connection = state.resources[sid]?.takePendingDirect() else {
            return nil
        }
        return publishSOCKS5(connection, type: .direct, cid: cid, sid: sid, state: &state)
    }

    /// Makes `connection`, reached through a candidate of `type`, the session's transport. The caller commits the returned
    /// publication outside the lock. Must be called within a state.withLock.
    static func publishSOCKS5(
        _ connection: SOCKS5Connection, type: SOCKS5Transport.CandidateType, cid: String, sid: String, state: inout State
    ) -> SOCKS5Publication {
        state.resources[sid]?.connection = connection
        state.resources[sid]?.session?.transportState = .connected(candidateCID: cid)
        state.resources[sid]?.session?.selectedTransport = .socks5
        return SOCKS5Publication(type: type, wake: state.resources[sid]?.takeTransportWait())
    }

    private func parseTerminateReason(_ jingle: XMLElement) -> JingleTerminateReason? {
        guard let reasonElement = jingle.child(named: "reason") else { return nil }
        for case let .element(child) in reasonElement.children {
            if let reason = JingleTerminateReason(rawValue: child.name) {
                return reason
            }
        }
        return nil
    }

    // MARK: - Transport Replace/Accept/Reject

    /// Outcome of a transport-replace under the lock.
    private enum TransportReplaceResolution {
        case unknown
        case rejected
        case accepted(CheckedContinuation<Void, Error>?)
    }

    private func handleTransportReplace(_ jingle: XMLElement, sid: String, from: JID?, context: ModuleContext) {
        let transportElement = Self.transportElement(in: jingle)
        guard let transportElement,
              let ibbTransport = IBBTransport(from: transportElement) else {
            log.warning("transport-replace without valid IBB transport for sid: \(sid)")
            sendTransportReject(sid: sid, context: context)
            return
        }

        guard let from, case .full = from else {
            log.warning("transport-replace with invalid from JID")
            return
        }

        let resolution = state.withLock { state -> TransportReplaceResolution in
            guard state.resources[sid]?.session != nil else { return .unknown }
            // An IBB sid owned by another session, an open SOCKS5 connection, or a claimed receive keeps its transport.
            if let owner = state.ibbSIDToJingleSID[ibbTransport.sid], owner != sid { return .rejected }
            guard state.resources[sid]?.connection == nil, state.resources[sid]?.receive?.isClaimed != true else { return .rejected }

            Self.adoptIBBStream(ibbTransport, sid: sid, state: &state)
            state.resources[sid]?.session?.transportState = .pending
            return .accepted(state.resources[sid]?.takeTransportWait())
        }

        switch resolution {
        case .unknown:
            log.debug("Ignoring transport-replace for unknown sid: \(sid)")
        case .rejected:
            log.debug("Rejecting transport-replace that would displace a transport, sid: \(sid)")
            sendTransportReject(sid: sid, context: context)
        case let .accepted(continuation):
            Self.logCommittedTransport(.inBand)
            sendTransportAccept(sid: sid, ibbTransport: ibbTransport, context: context)
            continuation?.resume()
        }
    }

    private func handleTransportAccept(_ iq: XMPPIQ, jingle: XMLElement, sid: String, context: ModuleContext) {
        let accepted = state.withLock { state -> (isExpected: Bool, wake: CheckedContinuation<Void, Error>?) in
            // Only a replace this side proposed can be accepted; an unrequested one must not unsettle a transport in use.
            guard Self.isReplacePending(sid: sid, in: state) else { return (false, nil) }
            state.resources[sid]?.ibb?.adoptBlockSize(acceptedIn: jingle)
            state.resources[sid]?.session?.transportState = .pending
            return (true, state.resources[sid]?.takeTransportWait())
        }
        guard accepted.isExpected else {
            replyOutOfOrder(to: iq, context: context)
            return
        }
        Self.logCommittedTransport(.inBand)
        acknowledgeIQ(iq, context: context)
        accepted.wake?.resume()
    }

    private func handleTransportReject(_ iq: XMPPIQ, sid: String, context: ModuleContext) {
        // Only a replace this side proposed can be rejected; an unrequested reject must not end a transfer in progress.
        let offerID = state.withLock { $0.resources[sid]?.session?.offerID }
        guard let offerID,
              abandonTransport(sid: sid, offerID: offerID, reason: .transportReject, context: context, if: { Self.isReplacePending(sid: sid, in: $0) }) else {
            replyOutOfOrder(to: iq, context: context)
            return
        }
        acknowledgeIQ(iq, context: context)
    }

    /// Fails the session of `offerID` under `sid`, which no owner can end: reports `reason` locally and, unless
    /// `terminateReason` is `nil` because the peer already ended it, notifies the peer. The session is removed, so
    /// anything that later addresses the sid finds no session. Does nothing and returns `false` when that session already
    /// ended or `applies` rejects it.
    ///
    /// The offer id is required because a timer or a path resuming from an await outlives the session it started on, and
    /// the sid alone could name a later session that reused it.
    @discardableResult
    func abandonTransport(
        sid: String,
        offerID: String,
        reason: JingleTransferFailureReason,
        terminateReason: JingleTerminateReason? = .failedTransport,
        context: ModuleContext,
        if applies: @Sendable (State) -> Bool = { _ in true }
    ) -> Bool {
        let resources = state.withLock { state -> SessionResources? in
            guard Self.session(sid, offerID: offerID, in: state) != nil, applies(state) else { return nil }
            return detachSessionResources(sid: sid, state: &state)
        }
        guard let resources else { return false }
        endAbandonedSession(sid: sid, resources: resources, reason: reason, terminateReason: terminateReason, context: context)
        return true
    }

    /// Ends a session already detached on a failure: reports `reason` locally and, unless `terminateReason` is `nil`,
    /// notifies the peer.
    func endAbandonedSession(
        sid: String,
        resources: SessionResources,
        reason: JingleTransferFailureReason,
        terminateReason: JingleTerminateReason?,
        context: ModuleContext
    ) {
        resources.cancel(with: JingleError.transportNegotiationFailed(reason.displayText))
        context.emitEvent(.jingleFileTransferFailed(sid: sid, offerID: resources.offerID, reason: reason))
        guard let terminateReason, let peer = resources.session?.peer else { return }
        Task {
            do {
                try await sendSessionTerminate(sid: sid, peer: peer, reason: terminateReason, context: context)
            } catch {
                log.warning("Failed to send session-terminate for an abandoned transport: \(error)")
            }
        }
    }

    private func sendTransportReplace(sid: String, ibbTransport: IBBTransport, session: JingleSession, context: ModuleContext) {
        Task {
            var iq = XMPPIQ(type: .set, to: .full(session.peer), id: context.generateID())
            var jingle = XMLElement(
                name: "jingle",
                namespace: XMPPNamespaces.jingle,
                attributes: ["action": JingleAction.transportReplace.rawValue, "sid": sid]
            )
            var content = XMLElement(
                name: "content",
                attributes: ["creator": session.content.creator, "name": session.content.name]
            )
            content.addChild(ibbTransport.toXML())
            jingle.addChild(content)
            iq.element.addChild(jingle)
            do {
                try await context.sendStanza(iq)
            } catch {
                log.warning("Failed to send transport-replace: \(error)")
                abandonTransport(sid: sid, offerID: session.offerID, reason: .transportReplaceFailed, context: context)
            }
        }
    }

    private func sendTransportAccept(sid: String, ibbTransport: IBBTransport, context: ModuleContext) {
        let session = state.withLock { $0.resources[sid]?.session }
        guard let session else { return }
        Task {
            var iq = XMPPIQ(type: .set, to: .full(session.peer), id: context.generateID())
            var jingle = XMLElement(
                name: "jingle",
                namespace: XMPPNamespaces.jingle,
                attributes: ["action": JingleAction.transportAccept.rawValue, "sid": sid]
            )
            var content = XMLElement(
                name: "content",
                attributes: ["creator": session.content.creator, "name": session.content.name]
            )
            content.addChild(ibbTransport.toXML())
            jingle.addChild(content)
            iq.element.addChild(jingle)
            do {
                try await context.sendStanza(iq)
            } catch {
                log.warning("Failed to send transport-accept: \(error)")
            }
        }
    }

    private func sendTransportReject(sid: String, context: ModuleContext) {
        let session = state.withLock { $0.resources[sid]?.session }
        guard let session else { return }
        Task {
            var iq = XMPPIQ(type: .set, to: .full(session.peer), id: context.generateID())
            let jingle = XMLElement(
                name: "jingle",
                namespace: XMPPNamespaces.jingle,
                attributes: ["action": JingleAction.transportReject.rawValue, "sid": sid]
            )
            iq.element.addChild(jingle)
            do {
                try await context.sendStanza(iq)
            } catch {
                log.warning("Failed to send transport-reject: \(error)")
            }
        }
    }

    // MARK: - IBB IQ Handling

    private func handleIBBIQ(_ iq: XMPPIQ, child: XMLElement) {
        let context = state.withLock { $0.context }
        guard let context else { return }
        notePeerActivity(ibbSID: child.attribute("sid"), from: iq.from)

        switch child.name {
        case "open":
            handleIBBOpen(iq, open: child, context: context)
        case "data":
            handleIBBData(iq, data: child, context: context)
        case "close":
            handleIBBClose(iq, context: context)
        default:
            replyBadRequest(to: iq, context: context)
        }
    }

    /// The session an IBB stanza addresses, when its sender is that session's peer. Must be called within a state.withLock.
    static func ibbSessionID(for ibbSID: String, from: JID?, state: State) -> String? {
        guard let sid = state.ibbSIDToJingleSID[ibbSID],
              let session = state.resources[sid]?.session,
              from == .full(session.peer) else { return nil }
        return sid
    }

    private func replyIBBItemNotFound(to iq: XMPPIQ, ibbSID: String, context: ModuleContext) {
        log.debug("Rejecting IBB stanza for an unknown stream, ibb-sid: \(ibbSID)")
        replyError(to: iq, type: .cancel, condition: .itemNotFound, context: context)
    }

    /// Closes a bytestream whose data cannot be trusted and fails the transfer with it, so the sender stops sending
    /// blocks the receive will never use.
    private func failIBBStream(sid: String, offerID: String, context: ModuleContext) {
        let target = state.withLock { state -> (ibbSID: String, peer: FullJID)? in
            guard let session = Self.session(sid, offerID: offerID, in: state), let ibbState = state.resources[sid]?.ibb else { return nil }
            return (ibbState.ibbSID, session.peer)
        }
        if let target {
            Task {
                do {
                    try await sendIBBClose(ibbSID: target.ibbSID, peer: target.peer, context: context)
                } catch {
                    log.warning("Failed to close a broken IBB stream")
                    log.debug("Failed to close a broken IBB stream: \(error)")
                }
            }
        }
        abandonTransport(sid: sid, offerID: offerID, reason: .failedTransport, context: context)
    }

    private func handleIBBOpen(_ iq: XMPPIQ, open element: XMLElement, context: ModuleContext) {
        guard let open = IBBOpenRequest(from: element) else {
            replyBadRequest(to: iq, context: context)
            return
        }
        let from = iq.from
        let negotiatedBlockSize = state.withLock { state -> Int? in
            guard let sid = Self.ibbSessionID(for: open.ibbSID, from: from, state: state) else { return nil }
            return state.resources[sid]?.ibb?.blockSize
        }
        guard let negotiatedBlockSize else {
            replyIBBItemNotFound(to: iq, ibbSID: open.ibbSID, context: context)
            return
        }
        answer(open, negotiatedBlockSize: negotiatedBlockSize, to: iq, context: context)
    }

    /// Outcome of an IBB data stanza under the lock.
    private enum IBBDataOutcome {
        case unknownStream
        case notAccepted(sid: String, offerID: String)
        case reusedSequence(sid: String, offerID: String)
        case badRequest(sid: String, offerID: String)
        case brokenStream(sid: String, offerID: String)
        case appended(sid: String, offerID: String, total: Int64, progress: TransferProgressMeter.Emission?)
    }

    private func handleIBBData(_ iq: XMPPIQ, data element: XMLElement, context: ModuleContext) {
        guard let ibbSID = element.attribute("sid"),
              let seq = element.attribute("seq").flatMap(UInt16.init),
              let base64Content = element.textContent else {
            replyBadRequest(to: iq, context: context)
            return
        }

        let decoded = Base64.decodeStrict(base64Content)
        let from = iq.from
        let now = ContinuousClock.now
        let outcome = state.withLock { state -> IBBDataOutcome in
            // A stream the peer closed, or a session it ended, is closed to further data (XEP-0047 §2.3).
            guard let sid = Self.ibbSessionID(for: ibbSID, from: from, state: state), let offerID = state.resources[sid]?.offerID,
                  var receive = state.resources[sid]?.receive, receive.peerEnd == nil,
                  var ibbState = state.resources[sid]?.ibb else { return .unknownStream }

            // Bytes are only worth holding once the user has taken the offer; until then the peer is sending uninvited.
            guard state.resources[sid]?.session?.isAccepted == true else {
                log.debug("IBB data before the transfer was accepted, ibb-sid: \(ibbSID)")
                return .notAccepted(sid: sid, offerID: offerID)
            }

            guard let decoded, decoded.count <= ibbState.blockSize else {
                log.debug("IBB data: invalid base64 or a block over the negotiated block-size for ibb-sid: \(ibbSID)")
                return .badRequest(sid: sid, offerID: offerID)
            }
            guard seq == ibbState.nextExpectedSeq else {
                log.debug("IBB data: unexpected seq \(seq), expected \(ibbState.nextExpectedSeq)")
                // A sequence number just consumed is a retransmit, which XEP-0047 answers with unexpected-request;
                // anything else means blocks were lost and the stream cannot be trusted.
                return seq == ibbState.nextExpectedSeq &- 1 ? .reusedSequence(sid: sid, offerID: offerID) : .brokenStream(sid: sid, offerID: offerID)
            }
            guard Int64(ibbState.receivedData.count + decoded.count) <= receive.expectedSize else {
                log.debug("IBB data: more bytes than the offer declared, ibb-sid: \(ibbSID)")
                return .brokenStream(sid: sid, offerID: offerID)
            }

            ibbState.receivedData.append(contentsOf: decoded)
            ibbState.nextExpectedSeq &+= 1
            state.resources[sid]?.ibb = ibbState
            receive.lastBlockAt = now

            let transferred = Int64(ibbState.receivedData.count)
            if !receive.isClaimed {
                startUnclaimedExpiry(sid: sid, offerID: offerID, receive: &receive)
            } else if receive.peerEnd == nil, receive.wake != nil, transferred >= receive.expectedSize {
                armEndOfStream(sid: sid, offerID: offerID, receive: &receive)
            }
            state.resources[sid]?.receive = receive
            var meter = state.resources[sid]?.progressMeter ?? TransferProgressMeter(startedAt: now)
            let progress = meter.record(bytesTransferred: transferred, totalBytes: receive.expectedSize, at: now)
            state.resources[sid]?.progressMeter = meter
            return .appended(sid: sid, offerID: offerID, total: receive.expectedSize, progress: progress)
        }

        replyIBBData(outcome, to: iq, ibbSID: ibbSID, context: context)
    }

    private func replyIBBData(_ outcome: IBBDataOutcome, to iq: XMPPIQ, ibbSID: String, context: ModuleContext) {
        switch outcome {
        case .unknownStream:
            replyIBBItemNotFound(to: iq, ibbSID: ibbSID, context: context)
        case let .notAccepted(sid, offerID):
            replyError(to: iq, type: .cancel, condition: .unexpectedRequest, context: context)
            // The session goes with the refusal. Left alive, its offer would still be acceptable, and accepting it would
            // wait on a stream this side has already told the sender to stop.
            abandonTransport(sid: sid, offerID: offerID, reason: .cancel, terminateReason: .cancel, context: context)
        case let .reusedSequence(sid, offerID):
            replyError(to: iq, type: .cancel, condition: .unexpectedRequest, context: context)
            failIBBStream(sid: sid, offerID: offerID, context: context)
        case let .badRequest(sid, offerID):
            replyError(to: iq, type: .cancel, condition: .badRequest, context: context)
            failIBBStream(sid: sid, offerID: offerID, context: context)
        case let .brokenStream(sid, offerID):
            acknowledgeIQ(iq, context: context)
            failIBBStream(sid: sid, offerID: offerID, context: context)
        case let .appended(sid, offerID, total, progress):
            acknowledgeIQ(iq, context: context)
            if let progress {
                context.emitEvent(.jingleFileTransferProgress(
                    sid: sid, offerID: offerID, bytesTransferred: progress.bytesTransferred, totalBytes: total,
                    bytesPerSecond: progress.bytesPerSecond
                ))
            }
        }
    }

    private func handleIBBClose(_ iq: XMPPIQ, context: ModuleContext) {
        guard let ibbSID = iq.childElement?.attribute("sid") else {
            replyBadRequest(to: iq, context: context)
            return
        }

        let from = iq.from
        let target = state.withLock { state -> (sid: String, session: JingleSession)? in
            guard let sid = Self.ibbSessionID(for: ibbSID, from: from, state: state),
                  let session = state.resources[sid]?.session else { return nil }
            return (sid, session)
        }
        guard let target else {
            replyIBBItemNotFound(to: iq, ibbSID: ibbSID, context: context)
            return
        }

        acknowledgeIQ(iq, context: context)
        if target.session.role == .initiator {
            // The peer closed the stream this side sends on.
            abandonTransport(sid: target.sid, offerID: target.session.offerID, reason: .cancel, terminateReason: .cancel, context: context)
        } else {
            handlePeerSuccessEnd(sid: target.sid, end: .ibbClosed, context: context)
        }
    }

    // MARK: - Session State Cleanup

    /// Removes the complete lifetime record under the lock; callers release its captured resources outside it.
    func detachSessionResources(sid: String, state: inout State) -> SessionResources? {
        guard let resources = state.resources.removeValue(forKey: sid) else { return nil }
        if let ibb = resources.ibb, state.ibbSIDToJingleSID[ibb.ibbSID] == sid {
            state.ibbSIDToJingleSID.removeValue(forKey: ibb.ibbSID)
        }
        return resources
    }

    /// Holds the waits and tasks cleanup detached, for the caller to end outside the lock with its own error.
    struct SessionContinuations {
        let transport: CheckedContinuation<Void, Error>?
        let wake: CheckedContinuation<Void, Error>?
        let checksumWait: CheckedContinuation<Void, Error>?
        let sendWait: CheckedContinuation<Void, Error>?
        let tasks: [Task<Void, Never>]

        func cancel(with error: Error) {
            for task in tasks {
                task.cancel()
            }
            for continuation in [transport, wake, checksumWait, sendWait].compactMap(\.self) {
                continuation.resume(throwing: error)
            }
        }
    }

    // MARK: - Receive Waits

    /// Arms the wait after which the claimed receive of `offerID` stops waiting for its stream to end. Must be called
    /// within a state.withLock.
    private func armEndOfStream(sid: String, offerID: String, receive: inout ReceiveState) {
        receive.stallTask?.cancel()
        receive.stallTask = nil
        guard receive.endOfStreamTask == nil else { return }
        let wait = timing.endOfStreamWait
        receive.endOfStreamTask = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self else { return }
            await endOfStreamWaitElapsed(sid: sid, offerID: offerID)
        }
    }

    /// Wakes a waiting IBB claim, or closes a SOCKS5 claim's connection so its read ends. The claim finalizes either way.
    /// The timer outlives an ended session, so it only acts on the receive that armed it.
    private func endOfStreamWaitElapsed(sid: String, offerID: String) async {
        let (wake, connection) = state.withLock { state -> (CheckedContinuation<Void, Error>?, SOCKS5Connection?) in
            guard Self.session(sid, offerID: offerID, in: state) != nil else { return (nil, nil) }
            let wake = state.resources[sid]?.receive?.wake
            state.resources[sid]?.receive?.wake = nil
            return (wake, wake == nil ? state.resources[sid]?.connection : nil)
        }
        wake?.resume()
        await connection?.close()
    }

    /// Starts the expiry that fails the receive of `offerID` if nobody claims it. Must be called within a state.withLock.
    private func startUnclaimedExpiry(sid: String, offerID: String, receive: inout ReceiveState) {
        guard receive.expiryTask == nil else { return }
        let expiry = timing.unclaimedReceiveExpiry
        receive.expiryTask = Task { [weak self] in
            try? await Task.sleep(for: expiry)
            guard !Task.isCancelled, let self else { return }
            unclaimedReceiveExpired(sid: sid, offerID: offerID)
        }
    }

    private func unclaimedReceiveExpired(sid: String, offerID: String) {
        let (context, peerEnd) = state.withLock { ($0.context, $0.resources[sid]?.receive?.peerEnd) }
        guard let context else { return }
        let terminateReason: JingleTerminateReason? = peerEnd == .terminatedSuccess ? nil : .timeout
        abandonTransport(sid: sid, offerID: offerID, reason: .timeout, terminateReason: terminateReason, context: context) { state in
            state.resources[sid]?.receive?.isClaimed == false
        }
    }

    // MARK: - Public API

    /// Waits until the transport is ready for data transfer (SOCKS5 connected or IBB established). Given `offerID`, it waits
    /// only on the session of that offer, so a later session reusing the sid is not mistaken for it.
    public func awaitTransportReady(sid: String, offerID: String? = nil) async throws {
        try await withCheckedThrowingContinuation { continuation in
            // A wait for a session that no longer exists fails at once instead of hanging. A second wait fails instead of
            // displacing the first one's continuation.
            let readiness = state.withLock { state -> Result<Bool, JingleError> in
                guard Self.session(sid, offerID: offerID, in: state) != nil else { return .failure(.sessionNotFound) }
                if Self.isTransportReady(sid: sid, in: state) { return .success(true) }
                guard state.resources[sid]?.transportWait == nil else {
                    return .failure(.transportFailed("The transfer is already waiting for a connection"))
                }
                state.resources[sid]?.transportWait = continuation
                return .success(false)
            }
            switch readiness {
            case .success(true): continuation.resume()
            case .success(false): break
            case let .failure(error): continuation.resume(throwing: error)
            }
        }
    }

    /// Whether data can flow: a SOCKS5 connection is up, or an IBB stream is set up that the peer is not still being asked
    /// to accept.
    private static func isTransportReady(sid: String, in state: State) -> Bool {
        guard let session = state.resources[sid]?.session else { return false }
        switch session.transportState {
        case .connected:
            return true
        case .replacePending:
            return false
        case .pending, .connecting, .failed:
            return state.resources[sid]?.ibb != nil
        }
    }

    /// Offers `file` to the given peer and returns the session ID once the peer acknowledged the offer. When the peer
    /// rejects the offer, the session ends and the rejection is thrown. Given `offerID`, the session and its events carry
    /// that id, so the caller knows them before this returns.
    ///
    /// Once the offer's session exists, a path that ends it reports that with a failure event, and it can do so before
    /// this returns. Unless the call was cancelled, this then throws `sessionEnded`, whatever the offer's own exchange
    /// did, and the event says why.
    public func initiateFileTransfer(to peer: FullJID, file: JingleFileDescription, offerID: String? = nil) async throws -> String {
        guard let context = state.withLock({ $0.context }) else {
            throw JingleError.notConnected
        }

        let sid = Self.makeStreamID()
        let offerID = offerID ?? makeOfferID()
        try state.withLock { state in
            guard !state.isClosing else { throw JingleError.notConnected }
            state.resources[sid] = SessionResources(offerID: offerID)
        }
        return try await withTaskCancellationHandler {
            var hasSession = false
            do {
                return try await prepareFileTransfer(to: peer, file: file, preparation: (sid, offerID), hasSession: &hasSession, context: context)
            } catch {
                if let resources = detachPreparation(sid: sid, offerID: offerID) {
                    resources.continuations.cancel(with: error)
                    await endPreparation(sid: sid, resources: resources, context: context)
                    throw error
                }
                // Short of this call's own cancellation, another path removed the session and reported the end with a
                // failure event. Only a local terminate ends a session without one, and it needs the sid this call has
                // not returned yet.
                if hasSession, !Task.isCancelled { throw JingleError.sessionEnded }
                throw error
            }
        } onCancel: {
            guard let resources = self.detachPreparation(sid: sid, offerID: offerID) else { return }
            resources.continuations.cancel(with: CancellationError())
            Task { await self.endPreparation(sid: sid, resources: resources, context: context) }
        }
    }

    /// Closes a dropped preparation's transport. A preparation that already has its session has sent its offer, so the
    /// peer is told the offer is withdrawn rather than left waiting on it.
    private func endPreparation(sid: String, resources: SessionResources, context: ModuleContext) async {
        await resources.closeTransport()
        guard let peer = resources.session?.peer else { return }
        try? await sendSessionTerminate(sid: sid, peer: peer, reason: .cancel, context: context)
    }

    private func detachPreparation(sid: String, offerID: String) -> SessionResources? {
        state.withLock { state in
            guard state.resources[sid]?.offerID == offerID else { return nil }
            return detachSessionResources(sid: sid, state: &state)
        }
    }

    /// Sets `hasSession` once the offer's session exists, which is when a path ending it reports that with an event.
    private func prepareFileTransfer(
        to peer: FullJID, file: JingleFileDescription, preparation: (sid: String, offerID: String), hasSession: inout Bool, context: ModuleContext
    ) async throws -> String {
        guard let myJID = context.connectedJID() else { throw JingleError.noConnectedJID }
        let (sid, offerID) = preparation
        let transportSID = Self.makeStreamID()
        let candidates = try await buildCandidates(sid: sid, offerID: offerID, context: context)

        let transport = JingleTransportDescription.socks5(SOCKS5Transport(sid: transportSID, candidates: candidates))
        let content = JingleContent(
            name: "a-file-offer",
            creator: "initiator",
            senders: .initiator,
            description: file,
            transport: transport
        )

        let session = JingleSession(peer: peer, role: .initiator, content: content)
        try Task.checkCancellation()
        try state.withLock { state in
            guard !state.isClosing else { throw JingleError.notConnected }
            guard state.resources[sid]?.offerID == offerID else { throw JingleError.sessionNotFound }
            Self.addSession(session, sid: sid, state: &state)
        }
        hasSession = true

        var iq = XMPPIQ(type: .set, to: .full(peer), id: context.generateID())
        var jingle = XMLElement(
            name: "jingle",
            namespace: XMPPNamespaces.jingle,
            attributes: [
                "action": JingleAction.sessionInitiate.rawValue,
                "initiator": myJID.description,
                "sid": sid
            ]
        )
        jingle.addChild(content.toXML())
        iq.element.addChild(jingle)

        try await sendJingleIQ(iq, context: context, failure: JingleError.transportNegotiationFailed)
        try Task.checkCancellation()
        guard state.withLock({ $0.resources[sid]?.offerID == offerID }) else { throw JingleError.sessionNotFound }
        return sid
    }

    /// A random session or stream ID. The clients of one account each count their own IDs, so a peer that tells sessions
    /// apart by ID alone would see counted IDs collide.
    private static func makeStreamID() -> String {
        hexString((0 ..< 16).map { _ in UInt8.random(in: .min ... .max) })
    }

    /// Accepts a pending incoming file transfer. Given `offerID`, it accepts only the session of that offer, so an accept
    /// the user gave one offer cannot take a later one that reused its sid.
    public func acceptFileTransfer(sid: String, offerID: String? = nil) async throws {
        guard let context = state.withLock({ $0.context }) else { throw JingleError.notConnected }
        guard let myJID = context.connectedJID() else {
            throw JingleError.noConnectedJID
        }

        let session = try claimAcceptance(sid: sid, offerID: offerID)

        var iq = XMPPIQ(type: .set, to: .full(session.peer), id: context.generateID())
        var jingle = XMLElement(
            name: "jingle",
            namespace: XMPPNamespaces.jingle,
            attributes: [
                "action": JingleAction.sessionAccept.rawValue,
                "responder": myJID.description,
                "sid": sid
            ]
        )
        jingle.addChild(Self.acceptedContent(from: session.content).toXML())
        iq.element.addChild(jingle)

        do {
            try await context.sendStanza(iq)
        } catch {
            // Only this session's own acceptance is rolled back: a sid freed and re-offered while the send was in
            // flight belongs to a later session, and this failure says nothing about whether that one was accepted.
            state.withLock { state in
                guard state.resources[sid]?.session?.offerID == session.offerID else { return }
                state.resources[sid]?.session?.isAccepted = false
            }
            throw error
        }

        // An offer made in band has its transport once accepted, so that is logged here. One made over SOCKS5 is logged
        // when its transport settles.
        if case .ibb = session.content.transport { Self.logCommittedTransport(.inBand) }
        // Responder begins transport connection after sending session-accept
        Task { await beginTransportConnection(sid: sid, offerID: session.offerID, context: context) }
    }

    /// The content to echo back in a session-accept. XEP-0260 §2.2 forbids the responder from offering any host and port
    /// the initiator already offered, so the initiator's candidate list is dropped while the transport's stream id and
    /// the file description are echoed unchanged. This side dials rather than listening, so it advertises none of its
    /// own in their place. The senders are stated even when the offer left them to XEP-0166's default, for a peer that
    /// does not apply it.
    private static func acceptedContent(from content: JingleContent) -> JingleContent {
        let transport: JingleTransportDescription = if case let .socks5(socks5) = content.transport {
            .socks5(SOCKS5Transport(sid: socks5.sid))
        } else {
            content.transport
        }
        return JingleContent(
            name: content.name, creator: content.creator, senders: content.effectiveSenders,
            description: content.description, transport: transport
        )
    }

    /// Must run before `acceptFileTransfer` first suspends, so a concurrent repeated accept can't send a second
    /// session-accept.
    private func claimAcceptance(sid: String, offerID: String?) throws -> JingleSession {
        let claim = state.withLock { state -> Result<JingleSession, JingleError> in
            guard let session = Self.session(sid, offerID: offerID, in: state) else { return .failure(.sessionNotFound) }
            guard !session.isAccepted else { return .failure(.alreadyAccepted) }
            state.resources[sid]?.session?.isAccepted = true
            return .success(session)
        }
        return try claim.get()
    }

    /// Sends a `session-info` IQ with `<received/>` per XEP-0234 §5.1 after file reception.
    private func sendReceivedSessionInfo(sid: String, peer: FullJID, content: JingleContent, context: ModuleContext) async throws {
        var iq = XMPPIQ(type: .set, to: .full(peer), id: context.generateID())
        var jingle = XMLElement(
            name: "jingle",
            namespace: XMPPNamespaces.jingle,
            attributes: [
                "action": JingleAction.sessionInfo.rawValue,
                "sid": sid
            ]
        )
        jingle.addChild(XMLElement(
            name: "received",
            namespace: XMPPNamespaces.jingleFileTransfer,
            attributes: ["creator": content.creator, "name": content.name]
        ))
        iq.element.addChild(jingle)

        try await context.sendStanza(iq)
    }

    static func verifyChecksum(_ info: JingleChecksumInfo, data: [UInt8]) -> ChecksumResult {
        guard let algorithm = HashAlgorithm(rawValue: info.algo) else { return .unsupportedAlgorithm(info.algo) }
        let computed = Base64.encode(algorithm.hash(data))
        return computed == info.hash ? .verified : .mismatch(expected: info.hash, computed: computed)
    }

    /// Declines a pending incoming file transfer. Given `offerID`, it declines only the session of that offer.
    public func declineFileTransfer(sid: String, offerID: String? = nil) async throws {
        try await terminateSession(sid: sid, reason: .decline, offerID: offerID)
    }

    /// Terminates a Jingle session with the given reason. A transfer waiting on the session fails with `sessionNotFound`,
    /// and no event is emitted. Given `offerID`, it ends only the session of that offer.
    public func terminateSession(sid: String, reason: JingleTerminateReason, offerID: String? = nil) async throws {
        let (context, snapshot) = state.withLock { state -> (ModuleContext?, TerminateSnapshot?) in
            guard let session = Self.session(sid, offerID: offerID, in: state), let resources = detachSessionResources(sid: sid, state: &state) else { return (state.context, nil) }
            return (state.context, TerminateSnapshot(session: session, resources: resources))
        }
        guard let context else { throw JingleError.notConnected }
        guard let snapshot else { throw JingleError.sessionNotFound }

        snapshot.resources.continuations.cancel(with: JingleError.sessionNotFound)
        await snapshot.resources.closeTransport()

        try await sendSessionTerminate(sid: sid, peer: snapshot.session.peer, reason: reason, context: context)
    }

    func sendSessionTerminate(sid: String, peer: FullJID, reason: JingleTerminateReason, context: ModuleContext) async throws {
        var iq = XMPPIQ(type: .set, to: .full(peer), id: context.generateID())
        var jingle = XMLElement(
            name: "jingle",
            namespace: XMPPNamespaces.jingle,
            attributes: [
                "action": JingleAction.sessionTerminate.rawValue,
                "sid": sid
            ]
        )

        var reasonElement = XMLElement(name: "reason")
        reasonElement.addChild(XMLElement(name: reason.rawValue))
        jingle.addChild(reasonElement)
        iq.element.addChild(jingle)

        try await context.sendStanza(iq)
    }

    // MARK: - File Data Transfer

    /// Sends a file's `totalBytes` bytes from `source` over the established transport (SOCKS5 or IBB) for a session.
    /// Returns once the receiver confirmed the data, and fails the session as unconfirmed when the confirmation wait
    /// elapses with nothing confirmed. Given `offerID`, it sends only on that offer's session. Either way, it acts only
    /// on the session it started on, whatever later reuses the sid.
    public func sendFileData(sid: String, offerID: String? = nil, source: some JingleFileSource, totalBytes: Int64) async throws {
        let resolution = state.withLock { state -> SendStartResolution in
            guard let context = state.context else { return .refused(.notConnected) }
            guard let session = Self.session(sid, offerID: offerID, in: state) else { return .refused(.sessionNotFound) }
            // An unnominated connection or an IBB switch the peer has not accepted carries nothing yet.
            guard Self.isTransportReady(sid: sid, in: state) else {
                guard let resources = detachSessionResources(sid: sid, state: &state) else { return .refused(.sessionNotFound) }
                return .unready(resources, context)
            }
            let connection = state.resources[sid]?.connection
            let ibbState = state.resources[sid]?.ibb
            // Recording starts before the first byte, so a confirmation that arrives mid-write is kept.
            state.resources[sid]?.send = SendState(transport: connection == nil ? .ibb : .socks5)
            state.resources[sid]?.progressMeter = TransferProgressMeter(startedAt: .now)
            return .started(SendStart(
                context: context, offerID: session.offerID, peer: session.peer, connection: connection, ibbState: ibbState
            ))
        }
        let started: SendStart
        switch resolution {
        case let .started(start):
            started = start
        case let .refused(error):
            throw error
        case let .unready(resources, context):
            // Ended here so the owner's error comes with the session's failure event.
            endAbandonedSession(sid: sid, resources: resources, reason: .failedTransport, terminateReason: .failedTransport, context: context)
            throw JingleError.transportFailed("No connection is open for the transfer")
        }
        let offerID = started.offerID

        var writeError: (any Error)?
        do {
            if let connection = started.connection {
                try await sendSOCKS5Data(
                    session: (sid, offerID), source: source, totalBytes: totalBytes, connection: connection, context: started.context
                )
            } else if let ibbState = started.ibbState {
                try await sendIBBData(sid: sid, source: source, totalBytes: totalBytes, ibbState: ibbState, start: started)
            }
        } catch {
            writeError = error
        }

        try await finishSend(sid: sid, offerID: offerID, writeError: writeError, context: started.context)
    }

    /// Writes the file over `connection`, reporting progress, then ends this side's half of the stream.
    func sendSOCKS5Data(
        session: (sid: String, offerID: String), source: some JingleFileSource, totalBytes: Int64, connection: SOCKS5Connection,
        context: ModuleContext
    ) async throws {
        let (sid, offerID) = session
        let chunkSize: Int64 = 65536
        var offset: Int64 = 0

        while offset < totalBytes {
            let chunk = try await source.nextChunk(upTo: Int(min(chunkSize, totalBytes - offset)))
            do {
                try await connection.send(chunk, stallTimeout: timing.sendStallWait)
            } catch let error as SOCKS5Connection.SOCKS5Error {
                throw JingleError.transportFailed(error.displayText)
            }
            offset += Int64(chunk.count)
            recordProgress(sid: sid, offerID: offerID, bytesTransferred: offset, totalBytes: totalBytes, context: context)
        }
        // A relay such as a Proxy65 can hold back the last bytes it took until the stream ends.
        await connection.finishSending()
    }

    /// Sends an IQ, reporting a failed exchange as the `JingleError` that `failure` makes from its readable detail.
    func sendJingleIQ(_ iq: XMPPIQ, context: ModuleContext, failure: (String) -> JingleError) async throws {
        do {
            _ = try await context.sendIQ(iq)
        } catch let error as XMPPStanzaError {
            throw failure(error.displayText)
        } catch XMPPClientError.notConnected {
            throw JingleError.notConnected
        } catch let XMPPClientError.sendFailed(reason) {
            throw failure(reason)
        } catch XMPPClientError.timeout {
            throw failure("The contact did not respond in time")
        }
    }

    /// Receives file data over the established transport (SOCKS5 or IBB) for a session, and returns it once every expected
    /// byte arrived intact. A short or corrupted receive fails the transfer and throws. Given `offerID`, it receives only
    /// the session of that offer.
    public func receiveFileData(sid: String, offerID: String? = nil) async throws -> [UInt8] {
        let claim = try claimReceive(sid: sid, offerID: offerID)
        claim.expiryTask?.cancel()

        switch claim.transport {
        case let .socks5(connection):
            // The read throws only before the full count, so a failed read has no bytes worth keeping.
            let data = await (try? receiveSOCKS5Data(
                sid: sid, offerID: claim.offerID, expectedSize: claim.expectedSize, connection: connection, context: claim.context
            )) ?? []
            if Int64(data.count) < claim.expectedSize {
                try? await awaitPeerEnd(sid: sid, offerID: claim.offerID)
            }
            return try await finalizeReceive(sid: sid, offerID: claim.offerID, socks5Data: data, context: claim.context)
        case .ibb:
            try await awaitIBBEnd(sid: sid, offerID: claim.offerID)
            return try await finalizeReceive(sid: sid, offerID: claim.offerID, socks5Data: nil, context: claim.context)
        }
    }

    /// Claims the receive for the calling task, which from then on alone commits its successful end.
    private func claimReceive(sid: String, offerID: String?) throws -> ReceiveClaim {
        let claim = state.withLock { state -> Result<ReceiveClaim, JingleError> in
            guard let context = state.context else { return .failure(.notConnected) }
            guard let session = Self.session(sid, offerID: offerID, in: state), var receive = state.resources[sid]?.receive else { return .failure(.sessionNotFound) }
            guard receive.expectedSize > 0 else { return .failure(.transportFailed("The file size is invalid")) }
            guard !receive.isClaimed else { return .failure(.transportFailed("The transfer is already being received")) }

            let transport: ReceiveTransport
            if let connection = state.resources[sid]?.connection {
                transport = .socks5(connection)
            } else if state.resources[sid]?.ibb != nil {
                transport = .ibb
            } else {
                return .failure(.transportFailed("No connection is open for the transfer"))
            }

            receive.isClaimed = true
            let expiryTask = receive.expiryTask
            receive.expiryTask = nil
            if case .socks5 = transport {
                state.resources[sid]?.progressMeter = TransferProgressMeter(startedAt: .now)
                if receive.peerEnd == .terminatedSuccess {
                    armEndOfStream(sid: sid, offerID: session.offerID, receive: &receive)
                }
            }
            state.resources[sid]?.receive = receive
            return .success(ReceiveClaim(
                context: context, expectedSize: receive.expectedSize, transport: transport,
                expiryTask: expiryTask, offerID: session.offerID
            ))
        }
        return try claim.get()
    }

    /// Waits until a claimed IBB receive's stream ended, its end-of-stream wait elapsed, or its blocks stalled.
    private func awaitIBBEnd(sid: String, offerID: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let registration = state.withLock { state -> WaitRegistration in
                guard let session = Self.session(sid, offerID: offerID, in: state), var receive = state.resources[sid]?.receive else { return .gone }
                guard receive.peerEnd == nil else { return .ready }
                receive.wake = continuation
                if Int64(state.resources[sid]?.ibb?.receivedData.count ?? 0) >= receive.expectedSize {
                    armEndOfStream(sid: sid, offerID: session.offerID, receive: &receive)
                } else {
                    armIBBStall(sid: sid, offerID: session.offerID, receive: &receive)
                }
                state.resources[sid]?.receive = receive
                return .waiting
            }
            switch registration {
            case .gone:
                continuation.resume(throwing: JingleError.sessionNotFound)
            case .ready:
                continuation.resume()
            case .waiting:
                break
            }
        }
    }

    /// Verifies a claimed receive and commits its end. `socks5Data` holds a SOCKS5 read's bytes; `nil` reads the IBB
    /// buffer. `offerID` binds the commit to the session the claim was taken against.
    private func finalizeReceive(sid: String, offerID: String, socks5Data: [UInt8]?, context: ModuleContext) async throws -> [UInt8] {
        let captured = state.withLock { state -> (data: [UInt8], receive: ReceiveState)? in
            guard state.resources[sid]?.session?.offerID == offerID, let receive = state.resources[sid]?.receive else { return nil }
            return (socks5Data ?? state.resources[sid]?.ibb?.receivedData ?? [], receive)
        }
        guard let captured else { throw JingleError.sessionNotFound }

        let failure = try await verifyReceivedData(sid: sid, offerID: offerID, data: captured.data, receive: captured.receive)

        let committed = state.withLock { state -> CommittedReceive? in
            guard state.resources[sid]?.session?.offerID == offerID,
                  let resources = detachSessionResources(sid: sid, state: &state), let session = resources.session else { return nil }
            let peerEnd = resources.receive?.peerEnd
            return CommittedReceive(
                peer: session.peer, content: session.content, peerEnd: peerEnd,
                resources: resources
            )
        }
        guard let committed else { throw JingleError.sessionNotFound }
        committed.resources.cancel(with: JingleError.sessionNotFound)
        let peer = committed.peer
        let peerTerminated = committed.peerEnd == .terminatedSuccess

        if let failure {
            context.emitEvent(.jingleFileTransferFailed(sid: sid, offerID: offerID, reason: failure))
            if !peerTerminated {
                Task {
                    do {
                        try await sendSessionTerminate(sid: sid, peer: peer, reason: .cancel, context: context)
                    } catch {
                        log.warning("Failed to send session-terminate for a failed receive: \(error)")
                    }
                }
            }
            throw JingleError.transportFailed(failure.displayText)
        }

        context.emitEvent(.jingleFileTransferCompleted(sid: sid, offerID: offerID, transport: socks5Data == nil ? .ibb : .socks5))
        Task {
            do {
                try await sendReceivedSessionInfo(sid: sid, peer: peer, content: committed.content, context: context)
            } catch {
                log.warning("Failed to send received session-info: \(error)")
            }
            guard !peerTerminated else { return }
            do {
                try await sendSessionTerminate(sid: sid, peer: peer, reason: .success, context: context)
            } catch {
                log.warning("Failed to send session-terminate for a completed receive: \(error)")
            }
        }
        return captured.data
    }

    /// The failure a receive's bytes amount to, or `nil` when they arrived intact or cannot be verified. Throws when the
    /// session ended while waiting for a promised checksum, so a torn-down receive is not read as one that simply
    /// arrived without a checksum to verify against.
    private func verifyReceivedData(
        sid: String, offerID: String, data: [UInt8], receive: ReceiveState
    ) async throws -> JingleTransferFailureReason? {
        guard Int64(data.count) == receive.expectedSize else { return .incomplete }

        var checksum = receive.sessionInfoChecksum ?? receive.offeredChecksum
        if checksum == nil, receive.checksumPromised {
            checksum = try await awaitPromisedChecksum(sid: sid, offerID: offerID)
        }
        guard let checksum else {
            log.debug("Completing a receive without a checksum to verify, sid: \(sid)")
            return nil
        }

        switch Self.verifyChecksum(checksum, data: data) {
        case .verified:
            return nil
        case .mismatch:
            return .checksumMismatch
        case let .unsupportedAlgorithm(algo):
            log.debug("Completing a receive unverified, unsupported hash algorithm \(algo), sid: \(sid)")
            return nil
        }
    }

    /// Waits up to the checksum wait for a checksum the offer promised, returning it if it arrived. Throws when the
    /// session ended while waiting.
    private func awaitPromisedChecksum(sid: String, offerID: String) async throws -> JingleChecksumInfo? {
        let wait = timing.checksumWait
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let registration = state.withLock { state -> WaitRegistration in
                guard state.resources[sid]?.session?.offerID == offerID, let receive = state.resources[sid]?.receive else { return .gone }
                guard receive.sessionInfoChecksum == nil else { return .ready }
                state.resources[sid]?.receive?.checksumWait = continuation
                return .waiting
            }
            switch registration {
            case .gone:
                continuation.resume(throwing: JingleError.sessionNotFound)
            case .ready:
                continuation.resume()
            case .waiting:
                Task { [weak self] in
                    try? await Task.sleep(for: wait)
                    // The timer outlives an ended session, so it only releases the wait of the session that started it.
                    let checksumWait = self?.state.withLock { state -> CheckedContinuation<Void, Error>? in
                        guard state.resources[sid]?.session?.offerID == offerID else { return nil }
                        let checksumWait = state.resources[sid]?.receive?.checksumWait
                        state.resources[sid]?.receive?.checksumWait = nil
                        return checksumWait
                    }
                    checksumWait?.resume()
                }
            }
        }
        return state.withLock { $0.resources[sid]?.receive?.sessionInfoChecksum }
    }

    func receiveSOCKS5Data(
        sid: String, offerID: String, expectedSize: Int64, connection: SOCKS5Connection, context: ModuleContext
    ) async throws -> [UInt8] {
        var received: [UInt8] = []
        let chunkSize = 65536
        let total = Int(expectedSize)
        // Reserve for a modest file and let a larger one grow as it arrives, rather than turning the size the peer
        // declared into one allocation.
        received.reserveCapacity(min(total, 8 * 1024 * 1024))

        while received.count < total {
            let remaining = total - received.count
            let toRead = min(chunkSize, remaining)
            let chunk: [UInt8]
            do {
                chunk = try await connection.receive(toRead, stallTimeout: timing.receiveStallWait)
            } catch let error as SOCKS5Connection.SOCKS5Error {
                throw JingleError.transportFailed(error.displayText)
            }
            received.append(contentsOf: chunk)
            recordProgress(sid: sid, offerID: offerID, bytesTransferred: Int64(received.count), totalBytes: expectedSize, context: context)
        }

        return received
    }

    // MARK: - Transport Connection Orchestration

    /// Starts the transport attempt of the session of `offerID`, which runs from a task that can start after a later
    /// session took the sid.
    private func beginTransportConnection(sid: String, offerID: String, context: ModuleContext) async {
        let (session, listener) = state.withLock { state -> (JingleSession?, SOCKS5Listener?) in
            guard let session = Self.session(sid, offerID: offerID, in: state), Self.acceptsSOCKS5Outcome(session),
                  !session.isTransportAttemptStarted else {
                return (nil, nil)
            }
            state.resources[sid]?.session?.isTransportAttemptStarted = true
            state.resources[sid]?.session?.transportState = .connecting
            let listener = state.resources[sid]?.listener
            return (session, listener)
        }
        guard let session else { return }

        switch session.role {
        case .initiator:
            await connectAsInitiator(sid: sid, session: session, listener: listener, context: context)
        case .responder:
            let dstAddr = destinationAddress(in: session, candidateOfferedBy: .initiator)
            // A session that ended or settled its transport meanwhile dials none of the remaining candidates.
            if case let .socks5(transport) = session.content.transport, !transport.candidates.isEmpty,
               let result = await tryConnectCandidates(transport.candidates.sorted { $0.priority > $1.priority }, dstAddr: dstAddr, while: { _ in
                   self.state.withLock { Self.socks5OutcomeOpen(sid: sid, offerID: session.offerID, in: $0) }
               }) {
                handleConnectionSuccess(sid: sid, result: (result.connection, result.candidate.cid), session: session, context: context)
                return
            }
            sendCandidateError(sid: sid, session: session, context: context)
        }
    }

    /// The SOCKS5 sockets and listener a session gave up, for the caller to close outside the lock.
    struct ReleasedSOCKS5 {
        let connections: [SOCKS5Connection]
        let listener: SOCKS5Listener?

        func close() {
            for connection in connections {
                Task { await connection.close() }
            }
            if let listener {
                Task { await listener.close() }
            }
        }
    }

    /// Takes every SOCKS5 socket and the listener of the session under `sid`. Must be called within a state.withLock.
    private static func releaseSOCKS5(sid: String, state: inout State) -> ReleasedSOCKS5 {
        let connection = state.resources[sid]?.connection
        state.resources[sid]?.connection = nil
        let connections = [
            connection, state.resources[sid]?.takePendingDirect(), state.resources[sid]?.nomination.takeDialed(),
            state.resources[sid]?.takePendingProxy()?.connection
        ].compactMap(\.self)
        return ReleasedSOCKS5(connections: connections, listener: state.resources[sid]?.takeListener())
    }

    /// Drops a proxy socket that never became live, leaving the session, its receive state and its transport waiter in
    /// place so the peer's transport-replace can still switch this transfer to IBB.
    private func releasePendingProxy(sid: String) {
        let pending = state.withLock { $0.resources[sid]?.takePendingProxy() }
        if let pending {
            Task { await pending.connection.close() }
        }
    }

    /// Closes the listener of the session of `offerID`, which a later session reusing the sid does not share.
    func cleanupListener(sid: String, offerID: String) {
        let listener = state.withLock { state -> SOCKS5Listener? in
            guard state.resources[sid]?.offerID == offerID else { return nil }
            return state.resources[sid]?.takeListener()
        }
        if let listener {
            Task { await listener.close() }
        }
    }

    func handleConnectionSuccess(
        sid: String,
        result: (connection: SOCKS5Connection, cid: String),
        session: JingleSession,
        context: ModuleContext
    ) {
        // A proxy bytestream carries nothing until the offering side activates it (XEP-0260 §2.4), so its socket waits
        // where no transport wait and no claim can take it, and goes live only on the peer's `<activated/>`.
        let isProxy = Self.isProxyCandidate(cid: result.cid, in: session)
        let (isCurrent, publication) = state.withLock { state -> (Bool, SOCKS5Publication?) in
            // A transport already in place owns the session, including a nominated proxy still awaiting activation. An
            // attempt that finishes after it closes its own connection instead of replacing that one.
            guard Self.socks5OutcomeOpen(sid: sid, offerID: session.offerID, in: state) else { return (false, nil) }
            guard !isProxy else {
                state.resources[sid]?.pendingProxy = PendingProxy(connection: result.connection, cid: result.cid)
                return (true, nil)
            }
            // This side's listener was reached, but only the peer's candidate-used makes that connection the transport.
            guard session.role == .responder else {
                state.resources[sid]?.pendingDirect = result.connection
                return (true, Self.promoteNominatedDirect(sid: sid, state: &state))
            }
            return (true, Self.publishSOCKS5(result.connection, type: .direct, cid: result.cid, sid: sid, state: &state))
        }
        guard isCurrent else {
            Task { await result.connection.close() }
            return
        }
        publication?.commit()
        switch session.role {
        case .responder:
            sendCandidateUsed(sid: sid, cid: result.cid, session: session, context: context)
        case .initiator:
            // The peer reached this side's listener, which says nothing about the peer's candidates: this side's report
            // comes from its own dial.
            break
        }
    }

    func sendCandidateUsed(sid: String, cid: String, session: JingleSession, context: ModuleContext) {
        sendTransportInfo(sid: sid, session: session, context: context,
                          transportChild: XMLElement(name: "candidate-used", attributes: ["cid": cid]))
    }

    private func sendCandidateError(sid: String, session: JingleSession, context: ModuleContext) {
        let isCurrent = state.withLock { state -> Bool in
            // A dial that finishes after its session switched to IBB or ended reports nothing, since the transport is
            // decided or the sid may name a later session.
            guard Self.socks5OutcomeOpen(sid: sid, offerID: session.offerID, in: state) else { return false }
            state.resources[sid]?.session?.transportState = .failed
            return true
        }
        guard isCurrent else {
            log.debug("Ignoring stale SOCKS5 failure for sid: \(sid)")
            return
        }
        sendTransportInfo(sid: sid, session: session, context: context,
                          transportChild: XMLElement(name: "candidate-error"))
    }

    func sendTransportInfo(sid: String, session: JingleSession, context: ModuleContext, transportChild: XMLElement) {
        guard case let .socks5(transport) = session.content.transport else { return }
        Task {
            var iq = XMPPIQ(type: .set, to: .full(session.peer), id: context.generateID())
            var jingle = XMLElement(
                name: "jingle",
                namespace: XMPPNamespaces.jingle,
                attributes: ["action": JingleAction.transportInfo.rawValue, "sid": sid]
            )
            var transportElement = XMLElement(name: "transport", namespace: XMPPNamespaces.jingleS5B, attributes: ["sid": transport.sid])
            transportElement.addChild(transportChild)
            var content = XMLElement(name: "content", attributes: ["creator": session.content.creator, "name": session.content.name])
            content.addChild(transportElement)
            jingle.addChild(content)
            iq.element.addChild(jingle)
            do {
                try await context.sendStanza(iq)
            } catch {
                log.warning("Failed to send transport-info: \(error)")
            }
        }
    }

    // MARK: - Proxy65 Discovery

    private func discoverProxy65(context: ModuleContext) async throws -> ProxyInfo? {
        let cached = state.withLock { $0.cachedProxy65 }
        if let cached { return cached }

        guard let domainJID = JID.parse(context.domain) else { return nil }
        let items = try await ServiceDiscoveryModule.queryItems(for: domainJID, context: context)

        for item in items {
            guard let info = try? await ServiceDiscoveryModule.queryInfo(for: item.jid, context: context),
                  info.features.contains(XMPPNamespaces.bytestreams) else { continue }

            if let proxy = try? await queryStreamhost(jid: item.jid, context: context) {
                state.withLock { $0.cachedProxy65 = proxy }
                log.info("Discovered a Proxy65 streamhost")
                log.debug("The Proxy65 streamhost is \(proxy.jid) at \(proxy.host):\(proxy.port)")
                return proxy
            }
        }

        return nil
    }

    private func queryStreamhost(jid: JID, context: ModuleContext) async throws -> ProxyInfo? {
        var iq = XMPPIQ(type: .get, to: jid, id: context.generateID())
        let query = XMLElement(name: "query", namespace: XMPPNamespaces.bytestreams)
        iq.element.addChild(query)

        guard let result = try await context.sendIQ(iq), let streamhost = result.child(named: "streamhost"),
              let host = streamhost.attribute("host"),
              let portStr = streamhost.attribute("port"),
              let port = UInt16(portStr) else { return nil }

        return ProxyInfo(jid: jid.description, host: host, port: port)
    }

    // MARK: - Candidate Building

    /// Builds SOCKS5 candidates for a session and registers its direct-candidate listener.
    private func buildCandidates(
        sid: String, offerID: String, context: ModuleContext
    ) async throws -> [SOCKS5Transport.Candidate] {
        try checkPreparation(sid: sid, offerID: offerID)
        var candidates: [SOCKS5Transport.Candidate] = []
        let addresses = localAddresses().filter(\.isIPv4)
        if !addresses.isEmpty {
            let listener = SOCKS5Listener()
            let registered = state.withLock { state in
                guard state.resources[sid]?.offerID == offerID else { return false }
                state.resources[sid]?.listener = listener
                return true
            }
            guard registered else { throw JingleError.sessionNotFound }
            let port = try? await startListener(listener)
            do {
                try checkPreparation(sid: sid, offerID: offerID)
            } catch {
                // A close before start cannot prevent that later start from opening its descriptors.
                await listener.close()
                throw error
            }
            if let port {
                let myJID = context.connectedJID()?.description ?? ""
                for (index, address) in addresses.enumerated() {
                    candidates.append(SOCKS5Transport.Candidate(
                        cid: context.generateID(), host: address.ip, port: port, jid: myJID,
                        priority: SOCKS5Transport.CandidateType.direct.priority(localPreference: UInt16(clamping: 65535 - index)), type: .direct
                    ))
                }
            } else {
                await listener.close()
            }
        }

        let proxy = try? await discoverProxy65(context: context)
        try checkPreparation(sid: sid, offerID: offerID)
        if let proxy {
            candidates.append(SOCKS5Transport.Candidate(
                cid: context.generateID(), host: proxy.host, port: proxy.port, jid: proxy.jid,
                priority: SOCKS5Transport.CandidateType.proxy.priority(localPreference: .max), type: .proxy
            ))
        }
        return candidates
    }

    private func checkPreparation(sid: String, offerID: String) throws {
        try Task.checkCancellation()
        guard state.withLock({ $0.resources[sid]?.offerID == offerID }) else { throw JingleError.sessionNotFound }
    }

    // MARK: - Proxy Activation

    private func activateProxy(
        proxyJID: String,
        targetJID: String,
        transportSID: String,
        context: ModuleContext
    ) async throws {
        guard let proxyJ = JID.parse(proxyJID) else {
            throw JingleError.transportNegotiationFailed("The file transfer proxy address is invalid")
        }

        var iq = XMPPIQ(type: .set, to: proxyJ, id: context.generateID())
        var query = XMLElement(name: "query", namespace: XMPPNamespaces.bytestreams, attributes: ["sid": transportSID])
        var activate = XMLElement(name: "activate")
        activate.addText(targetJID)
        query.addChild(activate)
        iq.element.addChild(query)

        _ = try await context.sendIQ(iq)
    }
}
