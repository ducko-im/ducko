import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing

// MARK: - Handshake Simulation

// The stream-open and features constants used below live in `DuckoTestSupport/HandshakeFixtures.swift`
// (shared with DuckoXMPPTests). `testBindResult` stays per-target because its bound JID differs.

/// Bind result with a full JID.
let testBindResult = """
<iq type='result' id='ducko-1'>\
<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'>\
<jid>alice@example.com/ducko</jid>\
</bind>\
</iq>
"""

/// Plays a SCRAM sign-in on `transport` and binds a resource, answering the bind with `bindReply`.
func playSCRAMSession(on transport: MockTransport, bindReply: String = testBindResult) async throws {
    var server = SCRAMTestServer(password: "secret")
    try await server.playSASL1SignIn(on: transport)
    await transport.waitForSent(count: 4) // post-auth stream opening
    await transport.simulateReceive(testServerStreamOpen)
    await transport.simulateReceive(testFeaturesBind)
    await transport.waitForSent(count: 5) // bind IQ
    await transport.simulateReceive(bindReply)
}

/// Simulates a connect handshake without TLS.
func simulateNoTLSConnect(_ transport: MockTransport, postAuthFeatures: String = testFeaturesBind) async {
    await authenticate(on: transport, postAuthFeatures: postAuthFeatures)
    await transport.waitForSent(count: 4) // bind IQ sent
    await transport.simulateReceive(testBindResult)
}

/// Plays a sign-in without TLS on `transport` until the server offers `postAuthFeatures` on the authenticated stream.
func authenticate(on transport: MockTransport, postAuthFeatures: String) async {
    await transport.waitForSent(count: 1) // stream opening sent
    await transport.simulateReceive(testServerStreamOpen + testFeaturesNoTLS)
    await transport.waitForSent(count: 2) // auth element sent
    await transport.simulateReceive("<success xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/>")
    await transport.waitForSent(count: 3) // post-auth stream opening sent
    await transport.simulateReceive(testServerStreamOpen + postAuthFeatures)
}

/// Answers the bind request on `transport`, which sent `count` times before it, and waits for the `<enable/>` that
/// follows.
func bindAwaitingEnable(on transport: MockTransport, sentBefore count: Int) async {
    await transport.waitForSent(count: count + 1) // bind IQ sent
    await transport.simulateReceive(testBindResult)
    await transport.waitForSent(count: count + 2) // SM <enable> sent
}

/// Waits until the sign-in in `connecting` has finished and `service` counts the account as connected, and returns the
/// account's ID.
@MainActor
func connectedAccountID(
    from connecting: Task<UUID, any Error>, on service: AccountService, sourceLocation: SourceLocation = #_sourceLocation
) async throws -> UUID {
    let accountID = try await connecting.value
    try await awaitConnected(accountID, on: service, sourceLocation: sourceLocation)
    return accountID
}

/// Drives a full mock handshake for an already-loaded account until its client reaches `.connected`, returning
/// the connected client and the still-running connect task (cancel it and `disconnect` during teardown). Set
/// `awaitInitialPresence` when the test inspects sent presence — it waits for the initial available presence and
/// entity caps to flush so a later `clearSentBytes()` can't race those still-in-flight stanzas (requires the
/// factory to register `PresenceModule` + `CapsModule`). Consolidates the connect-and-poll setup the presence
/// suites repeat.
@MainActor
func driveMockConnect(
    _ service: AccountService,
    accountID: UUID,
    password: String = "secret",
    transport: MockTransport,
    awaitInitialPresence: Bool = false,
    postAuthFeatures: String = testFeaturesBind
) async throws -> (client: XMPPClient, task: Task<Void, any Error>) {
    let task = Task { @MainActor in
        try await service.connect(accountID: accountID, password: password)
    }
    await simulateNoTLSConnect(transport, postAuthFeatures: postAuthFeatures)
    if awaitInitialPresence {
        // The handshake sends 4 stanzas through bind; the client then sends the initial available presence
        // (stanza 5), so a cumulative count of 5 means it has flushed.
        await transport.waitForSent(count: 5)
    }
    try await awaitConnected(accountID, on: service)
    let client = try #require(service.connectedClient(for: accountID))
    return (client, task)
}

/// Connects a loaded account over STARTTLS, so its client reports the TLS info set on `transport`.
@MainActor
func driveMockTLSConnect(_ service: AccountService, accountID: UUID, transport: MockTransport) async throws {
    let connecting = Task { @MainActor in try await service.connect(accountID: accountID, password: "secret") }
    try await exchange(
        transport, matching: "<stream:stream",
        response: testServerStreamOpen + "<stream:features><starttls xmlns='urn:ietf:params:xml:ns:xmpp-tls'/></stream:features>"
    )
    try await exchange(transport, matching: "<starttls", response: "<proceed xmlns='urn:ietf:params:xml:ns:xmpp-tls'/>")
    try await exchange(transport, matching: "<stream:stream", response: testServerStreamOpen + testFeaturesNoTLS)
    try await exchange(transport, matching: "<auth", response: "<success xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/>")
    try await exchange(transport, matching: "<stream:stream", response: testServerStreamOpen + testFeaturesBind)
    try await exchange(transport, matching: "<bind", response: testBindResult)
    try await connecting.value
    try await awaitConnected(accountID, on: service)
}

/// Waits, within `awaitSent`'s deadline, for a stanza containing `fragment` on `transport`, including one already sent.
func sentStanza(on transport: MockTransport, containing fragment: String) async throws -> String {
    try await sentStanza(on: transport, matching: { $0.contains(fragment) }, "Nothing sent containing \(fragment)")
}

/// Waits, within `awaitSent`'s deadline, for a stanza matching `predicate` on `transport`, including one already sent.
/// Fails the test with `comment` when none is sent in time.
func sentStanza(
    on transport: MockTransport,
    matching predicate: @escaping @Sendable (String) -> Bool,
    _ comment: Comment = "Nothing sent matching the predicate"
) async throws -> String {
    try #require(try? await awaitSent(on: transport, matching: predicate), comment)
}

/// Answers the sign-in pass's bookmarks fetch on `transport` with an auto-join bookmark for each of `rooms`.
func answerBookmarksFetch(on transport: MockTransport, autoJoin rooms: [BareJID]) async throws {
    let fetch = try await sentStanza(on: transport, containing: XMPPNamespaces.bookmarks2)
    let id = try #require(extractIQID(from: fetch))
    let items = rooms.map { "<item id='\($0)'><conference xmlns='urn:xmpp:bookmarks:1' autojoin='true'/></item>" }.joined()
    await transport.simulateReceive("""
    <iq type='result' id='\(id)'>\
    <pubsub xmlns='http://jabber.org/protocol/pubsub'><items node='urn:xmpp:bookmarks:1'>\(items)</items></pubsub>\
    </iq>
    """)
}

/// Parks every resume ahead of `.streamResumed`, so a test can deliver what the server replays first.
final class ResumeGate: XMPPModule {
    let entered = AsyncSemaphore()
    let release = AsyncSemaphore()
    func setUp(_ context: ModuleContext) {}
    func handleResume() async throws {
        await entered.signal(); await release.wait()
    }
}

// MARK: - Registration

/// Negotiates a registration's stream on `transport`: STARTTLS, then `postTLSFeatures`.
func negotiateRegistrationStream(on transport: MockTransport, postTLSFeatures: String = testFeaturesNoTLS) async {
    await transport.waitForSent(count: 1) // stream opening
    await transport.simulateReceive(testServerStreamOpen)
    await transport.simulateReceive("<stream:features><starttls xmlns='urn:ietf:params:xml:ns:xmpp-tls'/></stream:features>")
    await transport.waitForSent(count: 2) // starttls element
    await transport.simulateReceive("<proceed xmlns='urn:ietf:params:xml:ns:xmpp-tls'/>")
    await transport.waitForSent(count: 3) // post-TLS stream opening
    await transport.simulateReceive(testServerStreamOpen)
    await transport.simulateReceive(postTLSFeatures)
}

/// The registration form request `transport` sent, and its id.
func registrationFormRequest(on transport: MockTransport) async throws -> (id: String, stanza: String) {
    let get = try #require(await transport.waitForSent { $0.contains(XMPPNamespaces.register) && $0.contains("type=\"get\"") })
    return try (#require(extractIQID(from: get)), get)
}

/// Registers over STARTTLS on `transport`: the form asks for the username and password, and the submission succeeds.
func completeRegistration(on transport: MockTransport) async throws {
    await negotiateRegistrationStream(on: transport)
    let get = try await registrationFormRequest(on: transport)
    await transport.simulateReceive(
        "<iq type='result' id='\(get.id)'><query xmlns='\(XMPPNamespaces.register)'><username/><password/></query></iq>"
    )
    let submission = try #require(await transport.waitForSent { $0.contains(XMPPNamespaces.register) && $0.contains("type=\"set\"") })
    try await transport.simulateReceive("<iq type='result' id='\(#require(extractIQID(from: submission)))'/>")
}
