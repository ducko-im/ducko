/// What happened in the Jingle session of a call. `sid` is the call's id.
public enum CallSessionEvent: Sendable {
    /// The caller sent the session this side waited for after it answered the call.
    case offered(sid: String, from: FullJID, JingleCallDescription)
    /// The peer accepted the session this side offered.
    case accepted(sid: String, JingleCallDescription)
    /// The peer asks for a change, which waits for `JingleCallSessions.accept(_:)` or `refuse(_:with:)`.
    case requested(JingleChangeRequest)
    /// The peer stopped or resumed sending the content `contentName`, or all of its contents without a name.
    case muteChanged(sid: String, isMuted: Bool, contentName: String?)
    /// What became of the change this side asked for with the request `requestID`.
    case answered(sid: String, requestID: String, JingleRequestOutcome)
    /// The session is gone, and nothing more is sent or taken for it.
    case ended(sid: String, CallSessionEnding)
}

public enum CallSessionEnding: Sendable {
    /// The peer ended it.
    case byPeer(CallEndReason?)
    /// This side refused what the peer offered or accepted.
    case refused(CallEndReason)
    /// The peer or a server answered with an error that leaves no session.
    case failed(XMPPStanzaError)
}

/// A peer's request that only whoever negotiates the media can answer.
public struct JingleChangeRequest: Sendable {
    public enum Change: Sendable {
        /// More candidates, or new credentials, which restart ICE. Which of them depends on what was negotiated before.
        case transports([JingleTransportUpdate])
        case add(JingleCallDescription)
        /// The peer takes contents this side added.
        case accept(JingleCallDescription)
        /// The peer turns down the contents with these names, which this side added.
        case reject([String])
        /// Who sends in each of the named contents from now on.
        case modify([String: JingleContentSenders])
        case remove([String])
    }

    public let sid: String
    public let change: Change
    let iq: XMPPIQ
}

/// Why this side refuses a peer's change.
public enum JingleRequestRefusal: Sendable {
    /// It crossed a change of this side that wins.
    case tieBreak
    /// It names a content the session does not have.
    case unknownContent
    /// It contradicts itself or the session.
    case malformed
    /// Nothing in the session's state calls for it.
    case outOfOrder
    /// This side cannot do it in this session.
    case unsupported
}

public enum JingleRequestOutcome: Sendable {
    case accepted
    case refused(XMPPStanzaError)
    /// No reply came while this side was connected for as long as one may take.
    case unanswered
}
