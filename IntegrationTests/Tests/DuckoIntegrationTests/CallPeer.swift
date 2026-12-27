import DuckoXMPP
import Foundation
import os
import Testing

/// One device of a person who takes part in calls by its signalling alone, without any media. It keeps everything the
/// server delivers to it as it arrived, so a test can tell what the other side gave away.
@MainActor
final class CallPeer {
    let jid: FullJID
    private let client: XMPPClient
    private let sessions: JingleCallSessions
    private let recorder: StanzaRecorder

    /// Signs in and returns once the server counts this device as available, so that a call to the account reaches it.
    /// With a `port` it connects there instead of resolving the account's domain. `harness` signs it out again.
    init(_ credential: TestCredentials.Credential, in harness: TestHarness, port: UInt16? = nil) async throws {
        let sessions = JingleCallSessions(), recorder = StanzaRecorder()
        let callModule = JingleCallModule(sessions: sessions)
        let (client, jid) = try await harness.buildStandaloneSession(
            for: credential, resource: "call-peer", port: port,
            modules: [PresenceModule(), JingleModule(callModule: callModule), callModule, ExternalServicesModule()], interceptors: [recorder]
        )
        self.client = client
        self.sessions = sessions
        self.recorder = recorder
        self.jid = jid
        _ = try await received { $0.name == "presence" && $0.attribute("from") == jid.description ? true : nil }
    }

    // MARK: - What This Device Does

    /// Calls `contact` and returns the call's id.
    func call(_ contact: BareJID, media: [JingleMedia] = [.audio]) -> String {
        let id = UUID().uuidString.lowercased()
        _ = sessions.propose(media, id: id, to: contact)
        return id
    }

    /// Gives up the call `id` to `contact`, which nobody answered.
    func cancel(_ id: String, to contact: BareJID) {
        sessions.end(id, telling: .bare(contact), [.retract(CallEndReason(.cancel))])
    }

    /// Answers the call `id` that came from `caller`, and takes the session it then offers without accepting it.
    func answer(_ id: String, from caller: FullJID) {
        sessions.proceed(id, to: caller, policy: .relayOnly)
    }

    /// The host of the TURN relay the account's server offers.
    func relayHost() async throws -> String {
        let module = try #require(await client.module(ofType: ExternalServicesModule.self))
        return try #require(await module.services().first { $0.type == .turn }).host
    }

    /// Returns once the server has answered this device, which then has everything the server had routed to it before.
    func awaitServer() async throws {
        var ping = XMPPIQ(type: .get, id: UUID().uuidString)
        ping.element.addChild(DuckoXMPP.XMLElement(name: "ping", namespace: "urn:xmpp:ping"))
        _ = try await client.sendIQ(ping)
    }

    // MARK: - What It Received

    /// The messages about calls, with who sent each, in the order they arrived.
    var callMessages: [(from: FullJID, message: CallMessage)] {
        recorder.stanzas.compactMap(Self.callMessage)
    }

    /// Every stanza that belongs to a call: messages about it and requests of its session.
    var callStanzas: [DuckoXMPP.XMLElement] {
        recorder.stanzas.filter { Self.callMessage($0) != nil || $0.child(named: "jingle") != nil }
    }

    /// The addresses the other side announced for its media.
    var candidates: [DuckoXMPP.XMLElement] {
        recorder.stanzas.flatMap(Self.candidates)
    }

    /// Waits until the other side has announced an address.
    func receivedCandidate() async throws {
        _ = try await received(timeout: TestTimeout.call) { Self.candidates(in: $0).first }
    }

    /// Waits for a message about a call for which `extract` returns a value.
    @discardableResult
    func receivedCallMessage<T>(timeout: Duration = TestTimeout.event, _ extract: (FullJID, CallMessage) -> T?) async throws -> T {
        try await received(timeout: timeout) { Self.callMessage($0).flatMap { extract($0.from, $0.message) } }
    }

    /// Waits for a stanza for which `extract` returns a value.
    func received<T>(timeout: Duration = TestTimeout.event, _ extract: (DuckoXMPP.XMLElement) -> T?) async throws -> T {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while true {
            let isLast = ContinuousClock.now >= deadline
            if let value = recorder.stanzas.lazy.compactMap(extract).first { return value }
            guard !isLast else { throw TestHarnessError.timeout }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private static func candidates(in stanza: DuckoXMPP.XMLElement) -> [DuckoXMPP.XMLElement] {
        (stanza.child(named: "jingle")?.children(named: "content") ?? [])
            .flatMap { $0.children(named: "transport") }.flatMap { $0.children(named: "candidate") }
    }

    private static func callMessage(_ stanza: DuckoXMPP.XMLElement) -> (from: FullJID, message: CallMessage)? {
        guard stanza.name == "message" else { return nil }
        let message = XMPPMessage(element: stanza)
        guard case let .full(sender) = message.from, let callMessage = CallMessage(message) else { return nil }
        return (sender, callMessage)
    }
}

/// Keeps every stanza the client reads.
private final class StanzaRecorder: StanzaInterceptor {
    private let recorded = OSAllocatedUnfairLock(initialState: [DuckoXMPP.XMLElement]())

    var stanzas: [DuckoXMPP.XMLElement] {
        recorded.withLock { $0 }
    }

    func processIncoming(_ element: DuckoXMPP.XMLElement) -> Bool {
        recorded.withLock { $0.append(element) }
        return false
    }

    func processOutgoing(_: DuckoXMPP.XMLElement) {}
}
