/// Which of the own addresses a peer may learn.
public enum JingleCandidatePolicy: Sendable, Hashable {
    case all
    /// Only the relay's addresses, for someone who is not to learn the user's.
    case relayOnly

    /// The candidate as the peer may see it, or `nil` when it stays hidden. A relay candidate names the address it was
    /// reached from as its related one.
    fileprivate func visible(_ candidate: JingleICECandidate) -> JingleICECandidate? {
        switch self {
        case .all:
            return candidate
        case .relayOnly:
            guard candidate.type == .relay else { return nil }
            var relay = candidate
            relay.related = nil
            return relay
        }
    }
}

/// The certificate digest a peer's DTLS handshake has to match (XEP-0320).
public struct JingleDTLSFingerprint: Sendable, Hashable {
    /// The bytes of each digest that can be checked. RFC 8122 has a fingerprint with any other function ignored.
    private static let digestLengths = ["sha-1": 20, "sha-224": 28, "sha-256": 32, "sha-384": 48, "sha-512": 64]

    /// The hash function, in lower case.
    public let hash: String
    /// The digest as colon-separated hexadecimal bytes.
    public let value: String

    init?(hash: String, value: String) {
        let hash = hash.lowercased()
        let digits = value.split(whereSeparator: \.isWhitespace)
        guard let length = Self.digestLengths[hash], digits.count == 1, let digest = digits.first else { return nil }
        let bytes = digest.utf8.split(separator: UInt8(ascii: ":"), omittingEmptySubsequences: false)
        guard bytes.count == length, bytes.allSatisfy({ $0.count == 2 && $0.allSatisfy(Self.isHexDigit) }) else { return nil }
        self.hash = hash
        self.value = String(digest)
    }

    private static func isHexDigit(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "0") ... UInt8(ascii: "9"), UInt8(ascii: "a") ... UInt8(ascii: "f"), UInt8(ascii: "A") ... UInt8(ascii: "F"): true
        default: false
        }
    }
}

/// Which side opens the DTLS handshake. XEP-0320 maps no `holdconn`.
public enum JingleDTLSSetup: String, Sendable {
    case active
    case passive
    /// Either, which only an offer says.
    case actpass
}

/// An address the media may flow through (XEP-0176).
public struct JingleICECandidate: Sendable, Hashable {
    public enum CandidateType: String, Sendable {
        case host
        case srflx
        case prflx
        case relay
    }

    struct RelatedAddress: Hashable {
        let address: String
        let port: UInt16
    }

    public let type: CandidateType
    /// The user name fragment of the credentials the candidate belongs to, where that is known.
    public let ufrag: String?
    let foundation: String
    let component: UInt16
    let priority: UInt32
    let address: String
    let port: UInt16
    fileprivate(set) var related: RelatedAddress?
    let generation: UInt32
    let network: UInt32

    /// Builds a candidate from the values an SDP line or an element names it with, both as text. XEP-0176 knows only
    /// UDP and numeric addresses. A host name is refused, since looking it up would tell a stranger's name server where
    /// this side is.
    init?(_ value: (String) -> String?, ufrag: String?) {
        guard let foundation = value("foundation"), SDPText.isToken(foundation, atMost: 32),
              let component = value("component").flatMap(UInt16.init), (1 ... 256).contains(component),
              value("protocol")?.lowercased() == "udp",
              let priority = value("priority").flatMap(UInt32.init),
              let endpoint = Self.endpoint(value("ip"), value("port")),
              let type = value("type").flatMap(CandidateType.init) else { return nil }
        self.type = type
        self.ufrag = ufrag
        self.foundation = foundation
        self.component = component
        self.priority = priority
        self.address = endpoint.address
        self.port = endpoint.port
        self.related = Self.endpoint(value("rel-addr"), value("rel-port"))
        self.generation = value("generation").flatMap(UInt32.init) ?? 0
        self.network = value("network").flatMap(UInt32.init) ?? 0
    }

    /// `inet_pton` takes an IPv6 address with a zone, which means something on one device only.
    private static func endpoint(_ address: String?, _ port: String?) -> RelatedAddress? {
        guard let address, SDPText.isToken(address, without: "%"), IDNA.isValidIPv4(address) || IDNA.isValidIPv6(address),
              let port = port.flatMap(UInt16.init) else { return nil }
        return RelatedAddress(address: address, port: port)
    }

    fileprivate var element: XMLElement {
        var element = XMLElement(name: "candidate", attributes: [
            "component": String(component),
            "foundation": foundation,
            "generation": String(generation),
            "id": makeOfferID(),
            "ip": address,
            "network": String(network),
            "port": String(port),
            "priority": String(priority),
            "protocol": "udp",
            "type": type.rawValue
        ])
        if let related {
            element.setAttribute("rel-addr", value: related.address)
            element.setAttribute("rel-port", value: String(related.port))
        }
        return element
    }
}

/// How the media of a content reaches a peer, and what secures it (XEP-0176, XEP-0320).
public struct JingleICETransport: Sendable, Hashable {
    /// What a peer's connectivity checks have to name. New ones restart ICE.
    public struct Credentials: Sendable, Hashable {
        public let ufrag: String
        let pwd: String

        /// The lengths are ICE's own (RFC 8445).
        init?(ufrag: String, pwd: String) {
            guard ufrag.utf8.count >= 4, SDPText.isToken(ufrag), pwd.utf8.count >= 22, SDPText.isToken(pwd) else { return nil }
            self.ufrag = ufrag
            self.pwd = pwd
        }
    }

    public var credentials: Credentials?
    public var candidates: [JingleICECandidate]
    /// Empty for a content that shares the transport of the bundle it is in, and in a transport-info.
    public let fingerprints: [JingleDTLSFingerprint]
    public var setup: JingleDTLSSetup?

    init(
        credentials: Credentials?, candidates: [JingleICECandidate], fingerprints: [JingleDTLSFingerprint] = [],
        setup: JingleDTLSSetup? = nil
    ) {
        self.credentials = credentials
        self.candidates = candidates
        self.fingerprints = fingerprints
        self.setup = setup
    }

    // MARK: - XML

    /// Reads the transport of `content`. A candidate or fingerprint this side cannot use is left out, but one that
    /// contradicts itself is refused.
    init(in content: XMLElement) throws {
        let transports = content.children(named: "transport")
        guard let element = transports.first, transports.count == 1 else { throw JingleCallError.malformed }
        guard element.namespace == XMPPNamespaces.jingleICEUDP else { throw JingleCallError.unsupportedTransport }

        switch (element.attribute("ufrag"), element.attribute("pwd")) {
        case (nil, nil):
            self.credentials = nil
        case let (ufrag?, pwd?):
            guard let credentials = Credentials(ufrag: ufrag, pwd: pwd) else { throw JingleCallError.malformed }
            self.credentials = credentials
        case (nil, _?), (_?, nil):
            throw JingleCallError.malformed
        }

        let ufrag = credentials?.ufrag
        self.candidates = try element.children(named: "candidate", atMost: JingleLimits.candidates).compactMap {
            JingleICECandidate($0.attribute, ufrag: ufrag)
        }

        let fingerprints = try element.children(named: "fingerprint", in: XMPPNamespaces.jingleDTLS, atMost: JingleLimits.fingerprints)
        let setups = Set(fingerprints.map { $0.attribute("setup").flatMap(JingleDTLSSetup.init) })
        guard setups.count <= 1, !setups.contains(nil) else { throw JingleCallError.malformed }
        self.setup = setups.first.flatMap(\.self)
        self.fingerprints = fingerprints.compactMap {
            JingleDTLSFingerprint(hash: $0.attribute("hash") ?? "", value: $0.textContent ?? "")
        }
    }

    /// The only place that writes an address of a call into a stanza. `nil` when the policy hides every candidate of a transport
    /// that only announces some: without candidates it would read as an ICE restart.
    func element(under policy: JingleCandidatePolicy) -> XMLElement? {
        let visible = candidates.compactMap(policy.visible)
        guard !visible.isEmpty || candidates.isEmpty || !fingerprints.isEmpty else { return nil }

        var element = XMLElement(name: "transport", namespace: XMPPNamespaces.jingleICEUDP)
        if let credentials {
            element.setAttribute("ufrag", value: credentials.ufrag)
            element.setAttribute("pwd", value: credentials.pwd)
        }
        for fingerprint in fingerprints {
            var child = XMLElement(name: "fingerprint", namespace: XMPPNamespaces.jingleDTLS, attributes: ["hash": fingerprint.hash])
            if let setup { child.setAttribute("setup", value: setup.rawValue) }
            child.addText(fingerprint.value)
            element.addChild(child)
        }
        for candidate in visible {
            element.addChild(candidate.element)
        }
        return element
    }
}

/// What a transport-info says about one content: more candidates, or new credentials, which restart ICE.
public struct JingleTransportUpdate: Sendable, Hashable {
    public let name: String
    public let creator: JingleParty
    public let transport: JingleICETransport

    /// Announces candidates of the own `content`, or without any, that its credentials are new.
    public init(for content: JingleRTPContent, candidates: [JingleICECandidate]) {
        self.name = content.name
        self.creator = content.creator
        self.transport = JingleICETransport(credentials: content.transport.credentials, candidates: candidates)
    }

    private init(content: XMLElement) throws {
        (self.name, self.creator) = try content.jingleContentIdentity()
        self.transport = try JingleICETransport(in: content)
    }

    /// Reads the contents of a peer's transport-info.
    public static func updates(in jingle: XMLElement) throws -> [JingleTransportUpdate] {
        let contents = try jingle.children(named: "content", atMost: JingleLimits.contents)
        guard !contents.isEmpty else { throw JingleCallError.malformed }
        return try contents.map(JingleTransportUpdate.init(content:))
    }

    /// The `<content/>` to send, or `nil` when the policy leaves nothing to say.
    public func element(under policy: JingleCandidatePolicy) -> XMLElement? {
        guard let transport = transport.element(under: policy) else { return nil }
        var content = XMLElement(name: "content", attributes: ["creator": creator.rawValue, "name": name])
        content.addChild(transport)
        return content
    }
}
