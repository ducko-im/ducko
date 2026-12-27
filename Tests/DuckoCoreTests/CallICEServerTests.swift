import Testing
@testable import DuckoCore
@testable import DuckoXMPP

struct CallICEServerTests {
    typealias Service = ExternalServicesModule.Service

    struct Case {
        let type: Service.ServiceType
        let host: String
        let transport: Service.Transport
        let url: String?
    }

    @Test(arguments: [
        Case(type: .stun, host: "stun.example.com", transport: .udp, url: "stun:stun.example.com:3478"),
        Case(type: .turn, host: "192.0.2.1", transport: .udp, url: "turn:192.0.2.1:3478?transport=udp"),
        Case(type: .turn, host: "2001:db8::1", transport: .tcp, url: "turn:[2001:db8::1]:3478?transport=tcp"),
        Case(type: .turns, host: "turn.example.com", transport: .tcp, url: "turns:turn.example.com:3478?transport=tcp"),
        Case(type: .stun, host: "stun.example.com", transport: .tcp, url: nil),
        Case(type: .turns, host: "turn.example.com", transport: .udp, url: nil)
    ])
    func `a service becomes the address WebRTC takes, unless it cannot use it`(item: Case) {
        let service = Service(type: item.type, host: item.host, port: 3478, transport: item.transport, credentials: nil)

        #expect(CallICEServer(service)?.url == item.url)
    }

    @Test func `a relay keeps its credentials`() throws {
        let credentials = ExternalServicesModule.Credentials(username: "user", password: "secret", expires: nil)

        let server = try #require(CallICEServer(Service(type: .turn, host: "turn.example.com", port: 3478, transport: .udp, credentials: credentials)))

        #expect(server.username == "user")
        #expect(server.password == "secret")
    }
}
