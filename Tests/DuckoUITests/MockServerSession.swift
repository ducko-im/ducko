import DuckoCore
import DuckoTestSupport
import Foundation
import Testing

/// Plays the server's side of a connection over a `MockTransport`: it answers the handshake, and hands a test each
/// stanza the client sends once.
@MainActor
final class MockServerSession {
    let transport: MockTransport
    private var seen: Set<String> = []

    init(transport: MockTransport) {
        self.transport = transport
    }

    /// Connects the account and answers its handshake, offering `postAuthFeatures` once it has signed in. Returns once
    /// the account counts as connected. `afterBind` answers what the account's modules ask for before the sign-in
    /// finishes.
    func connect(
        _ environment: AppEnvironment, accountID: UUID, postAuthFeatures: String = testFeaturesBind,
        afterBind: (MockServerSession) async throws -> Void = { _ in }
    ) async throws {
        let connection = Task { try await environment.accountService.connect(accountID: accountID, password: "local-fixture") }
        try await exchange("<stream:stream", testServerStreamOpen + testFeaturesNoTLS)
        try await exchange("<auth", "<success xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/>")
        try await exchange("<stream:stream", testServerStreamOpen + postAuthFeatures)
        let bind = try await next("urn:ietf:params:xml:ns:xmpp-bind")
        await reply(to: bind, contents: "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><jid>alice@example.com/fixture</jid></bind>")
        try await afterBind(self)
        try await connection.value
        try await awaitConnected(accountID, on: environment.accountService)
    }

    /// The earliest sent stanza containing `fragment` whose IQ id this session has not handed out yet.
    func next(_ fragment: String) async throws -> String {
        let seen = seen
        let stanza = try await awaitSent(on: transport) { $0.contains(fragment) && !seen.contains(extractIQID(from: $0) ?? "") }
        if let id = extractIQID(from: stanza) { self.seen.insert(id) }
        return stanza
    }

    func exchange(_ fragment: String, _ reply: String) async throws {
        _ = try await next(fragment)
        await transport.clearSentBytes()
        await transport.simulateReceive(reply)
    }

    /// Answers as the account's own server, or as `sender` when given.
    func reply(to stanza: String, from sender: String? = nil, type: String = "result", contents: String = "") async {
        guard let id = extractIQID(from: stanza) else { Issue.record("Missing id"); return }
        let from = sender.map { " from='\($0)'" } ?? ""
        await transport.simulateReceive("<iq type='\(type)' id='\(id)'\(from)>\(contents)</iq>")
    }

    /// Lets the user into a room as `occupant`, `room@service/nick`.
    func admit(_ occupant: String) async {
        await transport.simulateReceive(
            "<presence from='\(occupant)'><x xmlns='http://jabber.org/protocol/muc#user'>"
                + "<item affiliation='member' role='participant'/><status code='110'/></x></presence>"
        )
    }
}
