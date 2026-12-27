import DuckoXMPP

/// How the media of a call may reach the peer.
public struct CallNetworkAccess: Sendable, Hashable {
    public let servers: [CallICEServer]
    /// Without it everything goes through a relay among `servers`, so that the peer never learns the user's address.
    public let allowsDirectConnection: Bool

    public init(servers: [CallICEServer], allowsDirectConnection: Bool) {
        self.servers = servers
        self.allowsDirectConnection = allowsDirectConnection
    }

    /// Which of the own addresses the peer may learn from what is sent to it.
    var candidatePolicy: JingleCandidatePolicy {
        allowsDirectConnection ? .all : .relayOnly
    }
}

/// A STUN or TURN server.
public struct CallICEServer: Sendable, Hashable {
    /// The address as a URI of RFC 7064 or RFC 7065.
    public let url: String
    public let username: String?
    public let password: String?
    /// Whether media can flow through it, unlike a STUN server, which only tells the own address.
    let isRelay: Bool

    /// `nil` for the two kinds WebRTC cannot talk to: STUN over TCP, and TURN over DTLS.
    public init?(_ service: ExternalServicesModule.Service) {
        let host = service.host.contains(":") ? "[\(service.host)]" : service.host
        let address = "\(service.type.rawValue):\(host):\(service.port)"
        switch (service.type, service.transport) {
        case (.stun, .udp): self.url = address
        case (.turn, .udp), (.turn, .tcp), (.turns, .tcp): self.url = "\(address)?transport=\(service.transport.rawValue)"
        case (.stun, .tcp), (.turns, .udp): return nil
        }
        self.isRelay = service.type != .stun
        self.username = service.credentials?.username
        self.password = service.credentials?.password
    }
}
