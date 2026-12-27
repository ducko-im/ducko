/// A side of a Jingle session.
public enum JingleParty: String, Sendable {
    case initiator
    case responder

    public var other: JingleParty {
        switch self {
        case .initiator: .responder
        case .responder: .initiator
        }
    }
}

/// Why a description or a transport cannot be used.
public enum JingleCallError: Error, Equatable {
    /// Something required is missing, or it contradicts itself or is too large.
    case malformed
    /// A content that would run without encryption.
    case missingFingerprint
    /// A content that is neither audio nor video over RTP.
    case unsupportedApplication
    /// A content over something other than ICE-UDP.
    case unsupportedTransport
    /// The engine's answer has nothing in common with this content.
    case rejectedContent(name: String)
    /// An answer that does not fit its offer.
    case mismatchedAnswer
}

/// The contents that share one transport, in order (the BUNDLE group of XEP-0338).
public struct JingleBundle: Sendable, Hashable {
    static let semantics = "BUNDLE"

    public let names: [String]

    public init(names: [String]) throws {
        guard !names.isEmpty, names.count <= JingleLimits.contents, Set(names).count == names.count,
              names.allSatisfy({ SDPText.isToken($0) }) else { throw JingleCallError.malformed }
        self.names = names
    }

    /// Reads the bundle of a `<jingle/>`. Other groups are ignored.
    fileprivate static func bundle(in jingle: XMLElement) throws -> JingleBundle? {
        let groups = try jingle.children(named: "group", in: XMPPNamespaces.jingleGrouping, atMost: JingleLimits.contents)
            .filter { $0.attribute("semantics") == semantics }
        guard groups.count <= 1 else { throw JingleCallError.malformed }
        return try groups.first.map { group in
            try JingleBundle(names: group.children(named: "content", atMost: JingleLimits.contents).map { $0.attribute("name") ?? "" })
        }
    }

    fileprivate var element: XMLElement {
        var group = XMLElement(name: "group", namespace: XMPPNamespaces.jingleGrouping, attributes: ["semantics": Self.semantics])
        names.forEach { group.addChild(XMLElement(name: "content", attributes: ["name": $0])) }
        return group
    }
}

/// A bundle both sides agreed on. Only this lets a content do without a fingerprint of its own.
public struct JingleAcceptedBundle: Sendable, Hashable {
    let names: [String]

    /// `nil` when there is no bundle, or when the answer names a content the offer did not.
    public init?(offered: JingleBundle?, answered: JingleBundle?) {
        guard let offered, let answered, Set(answered.names).isSubset(of: offered.names) else { return nil }
        self.names = answered.names
    }
}

/// One audio or video content of a call. It only comes out of a peer's XML or the engine's SDP, both checked there.
public struct JingleRTPContent: Sendable, Hashable {
    public let name: String
    /// The side that added the content, whichever side describes it.
    public let creator: JingleParty
    public var senders: JingleContentSenders
    public private(set) var description: JingleRTPDescription
    public var transport: JingleICETransport

    init(name: String, creator: JingleParty, senders: JingleContentSenders, description: JingleRTPDescription, transport: JingleICETransport) {
        self.name = name
        self.creator = creator
        self.senders = senders
        self.description = description
        self.transport = transport
    }

    fileprivate init(from element: XMLElement) throws {
        let senders = try element.jingleContentSenders()
        let (name, creator) = try element.jingleContentIdentity()
        try self.init(
            name: name, creator: creator, senders: senders, description: JingleRTPDescription(in: element),
            transport: JingleICETransport(in: element)
        )
    }

    /// What its author shows in it.
    public var categories: [JingleContentCategory] {
        get { description.categories }
        set { description.categories = newValue }
    }

    /// The content as an answer that leaves it unused, over `transport`, which is that of whoever answers.
    public func unused(over transport: JingleICETransport) -> JingleRTPContent {
        var answer = self
        answer.senders = .none
        answer.description = description.withoutSources
        answer.transport = transport
        return answer
    }

    /// The `<content/>` that means this one.
    var reference: XMLElement {
        XMLElement(name: "content", attributes: ["creator": creator.rawValue, "name": name])
    }

    /// Names the content and its media. Conversations compares both, and refuses a rejection without a transport.
    var outline: XMLElement {
        var element = reference
        element.addChild(XMLElement(name: "description", namespace: XMPPNamespaces.jingleRTP, attributes: ["media": description.media.rawValue]))
        element.addChild(XMLElement(name: "transport", namespace: XMPPNamespaces.jingleICEUDP))
        return element
    }

    func answering(_ offer: JingleRTPContent) throws -> JingleRTPContent {
        guard description.media == offer.description.media else { throw JingleCallError.mismatchedAnswer }
        var answer = self
        answer.description = description.answering(offer.description)
        return answer
    }
}

/// What one side of a call says about its media: an offer, an answer, or the contents added to a running call.
public struct JingleCallDescription: Sendable, Hashable {
    /// The side that says it.
    public let author: JingleParty
    public let contents: [JingleRTPContent]
    public let bundle: JingleBundle?

    public init(author: JingleParty, contents: [JingleRTPContent], bundle: JingleBundle?) throws {
        guard !contents.isEmpty, contents.count <= JingleLimits.contents,
              Set(contents.map(\.name)).count == contents.count else { throw JingleCallError.malformed }
        self.author = author
        self.contents = contents
        self.bundle = bundle
    }

    /// Reads what a peer sent in a `<jingle/>`.
    public init(from jingle: XMLElement, author: JingleParty) throws {
        try self.init(
            author: author,
            contents: jingle.children(named: "content", atMost: JingleLimits.contents).map(JingleRTPContent.init(from:)),
            bundle: JingleBundle.bundle(in: jingle)
        )
    }

    /// The children of the `<jingle/>` to send, with the addresses `policy` lets the peer learn.
    public func elements(under policy: JingleCandidatePolicy) throws -> [XMLElement] {
        try [bundle?.element].compactMap(\.self) + contents.map { content in
            guard !content.transport.fingerprints.isEmpty, let transport = content.transport.element(under: policy) else {
                throw JingleCallError.missingFingerprint
            }
            var element = content.reference
            element.setAttribute("senders", value: content.senders.rawValue)
            element.addChild(content.description.element)
            element.addChild(transport)
            return element
        }
    }

    // MARK: - Encryption

    /// Throws unless every content is encrypted, by a fingerprint of its own or through the accepted bundle it is in.
    public func requireFingerprints(accepted: JingleAcceptedBundle?) throws {
        for content in contents {
            _ = try encryptedTransport(of: content, accepted: accepted)
        }
    }

    /// The transport of `content`, or for one without a fingerprint that of the bundle, which its first content carries.
    func encryptedTransport(of content: JingleRTPContent, accepted: JingleAcceptedBundle?) throws -> JingleICETransport {
        guard content.transport.fingerprints.isEmpty else { return content.transport }
        guard let bundle, let accepted, bundle.names.contains(content.name), accepted.names.contains(content.name),
              let carrier = contents.first(where: { $0.name == accepted.names.first }),
              !carrier.transport.fingerprints.isEmpty else { throw JingleCallError.missingFingerprint }
        var transport = carrier.transport
        transport.candidates = []
        return transport
    }
}

extension XMLElement {
    /// The children named `name` in `namespace`, or without one in this element's own. Throws when there are more than
    /// `limit`.
    func children(named name: String, in namespace: String? = nil, atMost limit: Int) throws -> [XMLElement] {
        let matches = children(named: name).filter { child in
            if let namespace { return child.namespace == namespace }
            return child.namespace == nil || child.namespace == self.namespace
        }
        guard matches.count <= limit else { throw JingleCallError.malformed }
        return matches
    }

    /// The name and creator of a `<content/>`. The name stands in SDP lines, so one that cannot is refused.
    func jingleContentIdentity() throws -> (name: String, creator: JingleParty) {
        guard let name = attribute("name"), SDPText.isToken(name),
              let creator = attribute("creator").flatMap(JingleParty.init) else { throw JingleCallError.malformed }
        return (name, creator)
    }

    /// Who sends in a `<content/>`. Without a word it is both, also in a content-modify, where Conversations leaves it out.
    func jingleContentSenders() throws -> JingleContentSenders {
        guard let senders = JingleContentSenders(rawValue: attribute("senders") ?? "both") else { throw JingleCallError.malformed }
        return senders
    }
}
