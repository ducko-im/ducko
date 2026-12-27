/// Tells the requests of calls from those of file transfers.
extension JingleModule {
    /// Hands a request for a `sid` that no file transfer holds to the calls, when a call holds it or the request offers one.
    /// Returns whether it did.
    ///
    /// No sid ends up with both. The offers of peers arrive one after the other, and the sid of an own file transfer is
    /// random and held before a peer learns it.
    func handOverToCalls(_ action: JingleAction, jingle: XMLElement, iq: XMPPIQ, sid: String) -> Bool {
        guard let callModule, callModule.holds(sid) || (action == .sessionInitiate && Self.offersCall(jingle)) else { return false }
        callModule.handle(action, jingle: jingle, iq: iq, sid: sid)
        return true
    }

    static func offersCall(_ jingle: XMLElement) -> Bool {
        jingle.children(named: "content").contains { $0.child(named: "description", namespace: XMPPNamespaces.jingleRTP) != nil }
    }
}
