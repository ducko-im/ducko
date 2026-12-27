import Logging
import struct os.OSAllocatedUnfairLock

private let log = Logger(label: "im.ducko.xmpp.calls")

/// Signals calls as Jingle RTP sessions (XEP-0167). `JingleModule` alone claims Jingle requests and hands over those that
/// are a call's. What a call needs to know between two stanzas is in `JingleCallSessions`, which outlives this module.
public final class JingleCallModule: XMPPModule, Sendable {
    private let context = OSAllocatedUnfairLock<ModuleContext?>(initialState: nil)
    private let sessions: JingleCallSessions
    /// Tells this module's client from the ones before and after it.
    private let connectionID = makeOfferID()

    /// XEP-0353 defines no feature. Conversations sends call messages only to a client that lists their namespace.
    public var features: [String] {
        [XMPPNamespaces.jingleRTP, XMPPNamespaces.jingleRTPAudio, XMPPNamespaces.jingleRTPVideo,
         XMPPNamespaces.jingleICEUDP, XMPPNamespaces.jingleDTLS,
         XMPPNamespaces.jingleRTCPFeedback, XMPPNamespaces.jingleRTPHeaderExtensions,
         XMPPNamespaces.sdpGrouping, XMPPNamespaces.sdpSourceAttributes,
         XMPPNamespaces.jingleMessage, XMPPNamespaces.twoVideos]
    }

    public init(sessions: JingleCallSessions) {
        self.sessions = sessions
    }

    public func setUp(_ context: ModuleContext) {
        self.context.withLock { $0 = context }
    }

    // MARK: - Lifecycle

    /// Starts writing what waits. Nothing awaits that: a message goes out only once the session is set up, for which the
    /// client waits for every module.
    public func handleSessionEstablished(resumed: Bool) {
        guard let context = context.withLock({ $0 }) else { return }
        sessions.connect(connectionID, context: context, resumed: resumed)
    }

    public func prepareForDisconnect() async {
        await sessions.awaitGoodbyes(through: connectionID)
    }

    public func handleDisconnect() async {
        sessions.disconnect(connectionID)
    }

    // MARK: - Replies

    /// Takes the replies to the calls' requests, which can arrive on a later client than the one that sent the request.
    public func handleIQ(_ iq: XMPPIQ) -> Bool {
        guard iq.isResult || iq.isError, let ownJID = context.withLock({ $0 })?.connectedJID(),
              let request = sessions.claimRequest(answeredBy: iq, ownJID: ownJID) else { return false }
        let error = iq.isResult ? nil : XMPPStanzaError.parse(from: iq.element.child(named: "error"))
            ?? XMPPStanzaError(errorType: .cancel, condition: .undefinedCondition)
        handleReply(to: request, id: iq.id ?? "", error: error)
        return true
    }

    private func handleReply(to request: JingleCallSessions.Request, id: String, error: XMPPStanzaError?) {
        if let error {
            log.debug("A call's request was refused with \(error.condition.rawValue), sid: \(request.callID)")
            let unknownSession = error.applicationCondition?.namespace == XMPPNamespaces.jingleErrors
                && error.applicationCondition?.name == JingleErrorCondition.unknownSession.rawValue
            if request.kind == .essential || unknownSession {
                sessions.end(request.callID)
                emit(.ended(sid: request.callID, .failed(error)))
                return
            }
        }
        switch request.kind {
        case .change: emit(.answered(sid: request.callID, requestID: id, error.map(JingleRequestOutcome.refused) ?? .accepted))
        case .essential, .notice: break
        }
    }

    // MARK: - Requests

    /// Whether a call holds `sid`, so that every request for it is the call's.
    func holds(_ sid: String) -> Bool {
        sessions.holds(sid)
    }

    /// Answers a request for a call's `sid`, or an offer of a call under one that nothing holds.
    func handle(_ action: JingleAction, jingle: XMLElement, iq: XMPPIQ, sid: String) {
        if action == .sessionInitiate {
            handleOffer(jingle, iq: iq, sid: sid)
            return
        }
        guard let session = sessions.session(sid), iq.from == .full(session.peer) else {
            log.debug("Rejecting \(action.rawValue) for an unknown call, sid: \(sid)")
            sessions.refuseUnknownSession(iq, of: sid)
            return
        }
        switch action {
        case .sessionAccept:
            handleAccept(jingle, iq: iq, sid: sid)
        case .sessionTerminate:
            sessions.acknowledge(iq, of: sid)
            sessions.end(sid)
            emit(.ended(sid: sid, .byPeer(CallEndReason(in: jingle))))
        case .sessionInfo:
            handleSessionInfo(jingle, iq: iq, sid: sid)
        case .transportInfo:
            request(iq, sid: sid) { try .transports(JingleTransportUpdate.updates(in: jingle)) }
        case .contentAdd:
            handleContentAdd(jingle, from: session.role.other, iq: iq, sid: sid)
        case .contentAccept:
            request(iq, sid: sid) { try .accept(JingleCallDescription(from: jingle, author: session.role.other)) }
        case .contentReject:
            request(iq, sid: sid) { try .reject(Self.contentNames(in: jingle)) }
        case .contentModify:
            request(iq, sid: sid) { try .modify(Self.contentSenders(in: jingle)) }
        case .contentRemove:
            request(iq, sid: sid) { try .remove(Self.contentNames(in: jingle)) }
        case .transportReplace:
            // The media goes over ICE or not at all.
            sessions.acknowledge(iq, of: sid)
            sessions.rejectTransports(of: jingle.children(named: "content").map(Self.outline), of: sid)
        case .transportAccept, .transportReject:
            sessions.refuse(iq, of: sid, condition: .unexpectedRequest, jingleCondition: .outOfOrder)
        case .descriptionInfo, .securityInfo:
            sessions.refuse(iq, of: sid, condition: .featureNotImplemented, jingleCondition: .unsupportedInfo)
        case .sessionInitiate:
            sessions.refuse(iq, of: sid, condition: .featureNotImplemented)
        }
    }

    private func handleOffer(_ jingle: XMLElement, iq: XMPPIQ, sid: String) {
        switch sessions.claimOffer(sid, from: iq.from, isCall: JingleModule.offersCall(jingle)) {
        case .held:
            log.debug("Rejecting session-initiate for a call's sid: \(sid)")
            sessions.refuse(iq, of: sid, condition: .conflict, jingleCondition: .tieBreak)
        case .unexpected:
            log.debug("Rejecting session-initiate nobody here expects, sid: \(sid)")
            sessions.refuseUnknownSession(iq, of: sid)
        case .taken:
            guard case let .full(peer) = iq.from else { return }
            do {
                let offer = try JingleCallDescription(from: jingle, author: .initiator)
                try offer.requireFingerprints(accepted: nil)
                guard offer.contents.contains(where: { $0.description.media == .audio }) else { throw JingleCallError.unsupportedApplication }
                sessions.acknowledge(iq, of: sid)
                emit(.offered(sid: sid, from: peer, offer))
            } catch {
                refuseSession(iq, sid: sid, error: error)
            }
        }
    }

    private func handleAccept(_ jingle: XMLElement, iq: XMPPIQ, sid: String) {
        guard let session = sessions.claimAccept(sid) else {
            sessions.refuse(iq, of: sid, condition: .unexpectedRequest, jingleCondition: .outOfOrder)
            return
        }
        do {
            let answer = try JingleCallDescription(from: jingle, author: .responder)
            try answer.requireFingerprints(accepted: JingleAcceptedBundle(offered: session.offeredBundle, answered: answer.bundle))
            sessions.acknowledge(iq, of: sid)
            emit(.accepted(sid: sid, answer))
        } catch {
            refuseSession(iq, sid: sid, error: error)
        }
    }

    /// Ends the session whose offer or accept cannot be used.
    private func refuseSession(_ iq: XMPPIQ, sid: String, error: any Error) {
        let error = error as? JingleCallError ?? .malformed
        log.debug("Refusing a call's session: \(error), sid: \(sid)")
        if error == .malformed {
            sessions.refuse(iq, of: sid, condition: .badRequest)
        } else {
            sessions.acknowledge(iq, of: sid)
        }
        let reason = CallEndReason(error.endCondition)
        sessions.end(sid, terminating: reason)
        emit(.ended(sid: sid, .refused(reason)))
    }

    /// Hands `change` on to whoever negotiates the media, unless it cannot be read.
    private func request(_ iq: XMPPIQ, sid: String, _ change: () throws -> JingleChangeRequest.Change) {
        guard let change = try? change() else {
            sessions.refuse(iq, of: sid, condition: .badRequest)
            return
        }
        emit(.requested(JingleChangeRequest(sid: sid, change: change, iq: iq)))
    }

    /// Hands added contents on, and rejects those that nothing here could use, such as ones without encryption.
    private func handleContentAdd(_ jingle: XMLElement, from author: JingleParty, iq: XMPPIQ, sid: String) {
        do {
            let added = try JingleCallDescription(from: jingle, author: author)
            try added.requireFingerprints(accepted: nil)
            emit(.requested(JingleChangeRequest(sid: sid, change: .add(added), iq: iq)))
        } catch {
            let error = error as? JingleCallError ?? .malformed
            guard error != .malformed else {
                sessions.refuse(iq, of: sid, condition: .badRequest)
                return
            }
            sessions.acknowledge(iq, of: sid)
            sessions.rejectContents(jingle.children(named: "content").map(Self.outline), of: sid, reason: CallEndReason(error.endCondition))
        }
    }

    private static func contentNames(in jingle: XMLElement) throws -> [String] {
        let contents = try jingle.children(named: "content", atMost: JingleLimits.contents)
        guard !contents.isEmpty else { throw JingleCallError.malformed }
        return try contents.map { try $0.jingleContentIdentity().name }
    }

    private static func contentSenders(in jingle: XMLElement) throws -> [String: JingleContentSenders] {
        let names = try contentNames(in: jingle)
        let senders = try jingle.children(named: "content").map { try $0.jingleContentSenders() }
        guard Set(names).count == names.count, senders.count == names.count else { throw JingleCallError.malformed }
        return Dictionary(uniqueKeysWithValues: zip(names, senders))
    }

    /// Names `content` without repeating what is in it. Conversations compares the media too, and refuses one without a
    /// transport.
    private static func outline(of content: XMLElement) -> XMLElement {
        var outline = XMLElement(name: content.name, attributes: content.attributes)
        for description in content.children(named: "description") {
            outline.addChild(XMLElement(name: description.name, namespace: description.namespace, attributes: description.attributes))
        }
        for transport in content.children(named: "transport") {
            outline.addChild(XMLElement(name: transport.name, namespace: transport.namespace))
        }
        return outline
    }

    /// Takes the payloads of XEP-0167 §8. An empty session-info is a ping (XEP-0166 §6.8).
    private func handleSessionInfo(_ jingle: XMLElement, iq: XMPPIQ, sid: String) {
        let payloads = jingle.children.compactMap { if case let .element(payload) = $0 { payload } else { nil } }
        let isUnderstood = payloads.allSatisfy {
            $0.namespace == XMPPNamespaces.jingleRTPInfo && ["active", "hold", "unhold", "mute", "unmute", "ringing"].contains($0.name)
        }
        guard isUnderstood else {
            sessions.refuse(iq, of: sid, condition: .featureNotImplemented, jingleCondition: .unsupportedInfo)
            return
        }
        sessions.acknowledge(iq, of: sid)
        for payload in payloads {
            switch payload.name {
            case "mute": emit(.muteChanged(sid: sid, isMuted: true, contentName: payload.attribute("name")))
            case "unmute": emit(.muteChanged(sid: sid, isMuted: false, contentName: payload.attribute("name")))
            case "active": emit(.muteChanged(sid: sid, isMuted: false, contentName: nil))
            default: break
            }
        }
    }

    private func emit(_ event: CallSessionEvent) {
        context.withLock { $0 }?.emitEvent(.callSessionChanged(event))
    }
}

public extension JingleCallError {
    /// The reason a session ends with when its description fails with this error.
    var endCondition: CallEndReason.Condition {
        switch self {
        case .missingFingerprint: .securityError
        case .unsupportedApplication: .unsupportedApplications
        case .unsupportedTransport: .unsupportedTransports
        case .malformed, .rejectedContent, .mismatchedAnswer: .failedApplication
        }
    }
}
