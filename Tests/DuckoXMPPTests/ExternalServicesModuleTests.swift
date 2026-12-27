import DuckoTestSupport
import os
import Testing
@testable import DuckoXMPP

private typealias Service = ExternalServicesModule.Service
private typealias Credentials = ExternalServicesModule.Credentials

/// A server at example.com that lists `services` and answers each request for credentials with `credentials`.
private struct Server {
    var features = [XMPPNamespaces.externalServices]
    var services = ""
    var credentials: @Sendable (XMLElement) throws -> String = { _ in throw XMPPStanzaError(errorType: .cancel, condition: .itemNotFound) }

    /// The module of a client signed in here, and the payloads of what it asked the server.
    func module() -> (ExternalServicesModule, asked: OSAllocatedUnfairLock<[XMLElement]>) {
        let asked = OSAllocatedUnfairLock<[XMLElement]>(initialState: [])
        let module = ExternalServicesModule()
        module.setUp(makeStubModuleContext(sendIQ: { iq, _ in
            guard iq.isGet, iq.to == JID.parse("example.com"), let payload = iq.childElement else { return nil }
            asked.withLock { $0.append(payload) }
            switch (payload.name, payload.namespace) {
            case ("query", XMPPNamespaces.discoInfo):
                return try stanza("<query>\(features.map { "<feature var='\($0)'/>" }.joined())</query>")
            case ("services", XMPPNamespaces.externalServices):
                return try stanza("<services>\(services)</services>")
            case ("credentials", XMPPNamespaces.externalServices):
                return try stanza("<credentials>\(credentials(#require(payload.child(named: "service"))))</credentials>")
            default:
                return nil
            }
        }))
        return (module, asked)
    }
}

private extension [XMLElement] {
    func named(_ name: String) -> [XMLElement] {
        filter { $0.name == name }
    }
}

struct ExternalServicesModuleTests {
    @Test
    func `The server's STUN and TURN services are found with their credentials`() async throws {
        let (module, _) = Server(services: """
        <service type='stun' host='stun.example.com' port='3479' transport='udp'/>\
        <service type='turn' host='192.0.2.1' port='8889' transport='tcp' username='user-1' password='secret-1' expires='2026-12-25T12:00:00Z' restricted='1'/>\
        <service type='turns' host='2001:db8::1' port='443' transport='tcp' username='user-2' password='secret-2'/>\
        <service type='ftp' host='ftp.example.com' port='20' transport='tcp' username='guest' password='guest'/>
        """).module()

        let services = try await module.services()

        #expect(services == [
            Service(type: .stun, host: "stun.example.com", port: 3479, transport: .udp, credentials: nil),
            Service(
                type: .turn, host: "192.0.2.1", port: 8889, transport: .tcp,
                credentials: Credentials(username: "user-1", password: "secret-1", expires: "2026-12-25T12:00:00Z")
            ),
            Service(type: .turns, host: "2001:db8::1", port: 443, transport: .tcp, credentials: Credentials(username: "user-2", password: "secret-2", expires: nil))
        ])
    }

    @Test
    func `Each call asks the server once again`() async throws {
        let (module, asked) = Server(services: "<service type='stun' host='stun.example.com'/>").module()

        for calls in 1 ... 2 {
            _ = try await module.services()
            #expect(asked.withLock { $0 }.named("services").count == calls)
        }
    }

    @Test
    func `A server that does not list external services is not asked for them`() async throws {
        let (module, asked) = Server(features: [], services: "<service type='stun' host='stun.example.com'/>").module()

        #expect(try await module.services().isEmpty)
        #expect(asked.withLock { $0 }.named("services").isEmpty)
    }

    /// Asking for a direct connection because the question failed would show an address a relay could have hidden.
    @Test
    func `A failure to ask is no answer`() async {
        let module = ExternalServicesModule()
        module.setUp(makeStubModuleContext(sendIQ: { _, _ in throw XMPPClientError.timeout }))

        await #expect(throws: XMPPClientError.self) { try await module.services() }
    }

    @Test
    func `Credentials are requested for a restricted service listed without any`() async throws {
        let (module, asked) = Server(
            services: "<service type='turn' host='turn.example.com' port='3478' transport='udp' restricted='true'/>",
            credentials: { _ in """
            <service type='turn' host='turn.example.com' port='5000' username='other' password='other'/>\
            <service type='turn' host='turn.example.com' port='3478' username='user' password='secret' expires='2026-12-25T12:00:00Z'/>
            """ }
        ).module()

        let services = try await module.services()

        #expect(services.map(\.credentials) == [Credentials(username: "user", password: "secret", expires: "2026-12-25T12:00:00Z")])
        let request = try #require(asked.withLock { $0 }.named("credentials").first?.child(named: "service"))
        #expect(request.attributes == ["type": "turn", "host": "turn.example.com", "port": "3478"])
    }

    @Test
    func `A service the server gives no credentials for leaves the others usable`() async throws {
        let (module, _) = Server(
            services: ["refused", "granted"].map { "<service type='turn' host='\($0).example.com' restricted='1'/>" }.joined(),
            credentials: { service in
                guard service.attribute("host") == "granted.example.com" else { throw XMPPStanzaError(errorType: .cancel, condition: .itemNotFound) }
                return "<service type='turn' host='granted.example.com' username='user' password='secret'/>"
            }
        ).module()

        #expect(try await module.services().map(\.host) == ["granted.example.com"])
    }

    /// The engine refuses a whole call over one such relay.
    @Test
    func `A relay that names no credentials is left out`() async throws {
        let (module, asked) = Server(services: "<service type='turn' host='turn.example.com'/>").module()

        #expect(try await module.services().isEmpty)
        #expect(asked.withLock { $0 }.named("credentials").isEmpty)
    }

    @Test(arguments: [
        ("stun", UInt16(3478), Service.Transport.udp),
        ("turn", 3478, .udp),
        ("turns", 5349, .tcp)
    ])
    func `A service without port and transport has its type's defaults`(type: String, port: UInt16, transport: ExternalServicesModule.Service.Transport) async throws {
        let (module, _) = Server(services: "<service type='\(type)' host='relay.example.com' username='user' password='secret'/>").module()

        let service = try #require(try await module.services().first)
        #expect(service.port == port)
        #expect(service.transport == transport)
    }

    @Test(arguments: [
        "host=''", "host='relay.example.com?transport=tcp'", "host='relay.example.com:80'", "host='user@relay.example.com'",
        "host='fe80::1%en0'", "host='[2001:db8::1]'", "port='3478'",
        "host='relay.example.com' port='0'", "host='relay.example.com' port='65536'", "host='relay.example.com' port='3478?'",
        "host='relay.example.com' transport='sctp'"
    ])
    func `A service whose address is not valid is left out`(attributes: String) async throws {
        let (module, _) = Server(services: "<service type='stun' \(attributes)/><service type='stun' host='good.example.com'/>").module()

        #expect(try await module.services().map(\.host) == ["good.example.com"])
    }

    @Test
    func `A described service names neither user nor password`() {
        let service = Service(
            type: .turn, host: "turn.example.com", port: 3478, transport: .udp, credentials: Credentials(username: "user-1", password: "secret-1", expires: nil)
        )

        for text in ["\([service])", String(reflecting: service)] {
            #expect(text.contains("turn.example.com"))
            #expect(!text.contains("user-1") && !text.contains("secret-1"))
        }
    }

    // MARK: - Pushes

    @Test(arguments: [
        ("from='example.com'", "result"), ("", "result"),
        ("from='mallory@example.com/phone'", "error"), ("from='evil.example'", "error"), ("from='example.com/other'", "error")
    ])
    func `Only the server's push is acknowledged`(from: String, reply: String) async throws {
        let mock = MockTransport()
        let client = XMPPClient(
            domain: "example.com", credentials: .init(username: "user", password: "pass"), transport: mock, requireTLS: false, allowsPLAIN: true
        )
        await client.register(ExternalServicesModule())
        let connectTask = Task { try await client.connect(host: "example.com", port: 5222) }
        await simulateNoTLSConnect(mock)
        try await connectTask.value

        let answer = await awaitSentResponse(
            on: mock,
            afterReceiving: """
            <iq type='set' id='push-1' \(from)><services xmlns='urn:xmpp:extdisco:2' type='turn'>\
            <service action='add' type='turn' host='turn.example.com' username='user' password='secret'/></services></iq>
            """,
            matching: { $0.contains("id=\"push-1\"") }
        )

        #expect(try #require(answer).contains("type=\"\(reply)\""))
        await disconnectFast(client)
    }
}
