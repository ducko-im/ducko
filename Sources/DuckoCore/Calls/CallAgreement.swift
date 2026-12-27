import DuckoXMPP

/// What both sides of a call agreed on, as the engine knows it. It takes every video both ways, whoever may send in it.
///
/// The engine cannot drop a content once it was described. So one that came to nothing, or that the peer removed, stays
/// here, unused, until a new one takes its place.
struct CallAgreement {
    private(set) var local: JingleCallDescription
    /// Its DTLS setup is the role the peer has, also when the peer made the offer and left that open.
    private(set) var remote: JingleCallDescription
    /// The contents of the Jingle session, by name.
    private(set) var names: Set<String>

    init(offer: JingleCallDescription, answer: JingleCallDescription, author: JingleParty) throws {
        let isBundled = JingleAcceptedBundle(offered: offer.bundle, answered: answer.bundle) != nil
        let bundle = isBundled ? answer.bundle : nil
        let (own, peer) = author == .initiator ? (offer, answer) : (answer, offer)
        self.local = try JingleCallDescription(author: own.author, contents: own.contents, bundle: bundle)
        self.remote = try JingleCallDescription(
            author: peer.author,
            contents: peer.contents.map { content in
                guard author == .responder else { return content }
                return content.settingSetup(answer.content(named: content.name)?.transport.setup?.peerRole)
            },
            bundle: bundle
        )
        self.names = Set(answer.contents.map(\.name))
    }

    /// Whether all contents share one transport. Only Dino leaves the bundle out, and it takes the new credentials of a
    /// restart without ever naming its own.
    var allowsRestart: Bool {
        guard let bundle = remote.bundle else { return false }
        return remote.contents.allSatisfy { bundle.names.contains($0.name) }
    }

    /// The name of a video that came to nothing and that the engine still has.
    var unusedVideoName: String? {
        remote.contents.first { $0.description.media == .video && !names.contains($0.name) }?.name
    }

    /// The bundle to tell the peer when the content `name` joins it, or `nil` when there is none.
    func bundle(adding name: String) throws -> JingleBundle? {
        try remote.bundle.map { try JingleBundle(names: $0.names.filter { names.contains($0) && $0 != name } + [name]) }
    }

    // MARK: - SDP

    var acceptedBundle: JingleAcceptedBundle? {
        JingleAcceptedBundle(offered: remote.bundle, answered: remote.bundle)
    }

    func remoteAnswer() throws -> String {
        try remote.sdp(accepted: acceptedBundle)
    }

    /// The peer has a DTLS role already, but an offer always leaves it open.
    func remoteOffer() throws -> JingleCallDescription {
        try JingleCallDescription(author: remote.author, contents: remote.contents.map { $0.settingSetup(.actpass) }, bundle: remote.bundle)
    }

    // MARK: - Contents

    /// `content` of the peer as the engine gets it: both ways, and when it joins the bundle, over the bundle's transport. What
    /// the peer wrote there can be older than the last restart of ICE.
    func fitting(_ content: JingleRTPContent, isBundled: Bool) -> JingleRTPContent {
        var content = content
        content.senders = .both
        if isBundled, let transport = bundleTransport { content.transport = transport }
        return content
    }

    private var bundleTransport: JingleICETransport? {
        guard var transport = remote.contents.first(where: { remote.bundle?.names.first == $0.name })?.transport else { return nil }
        transport.candidates = []
        return transport
    }

    /// Adds a content, in the place of an unused one with the same name. With `isInSession` false it stays unused.
    mutating func add(own: JingleRTPContent, peer: JingleRTPContent, isBundled: Bool, isInSession: Bool = true) throws {
        let bundle = isBundled ? remote.bundle : nil
        let names = bundle.map { $0.names.contains(own.name) ? $0.names : $0.names + [own.name] }
        let newBundle = try names.map(JingleBundle.init(names:)) ?? remote.bundle
        local = try JingleCallDescription(author: local.author, contents: local.contents.placing(own), bundle: newBundle)
        remote = try JingleCallDescription(author: remote.author, contents: remote.contents.placing(peer), bundle: newBundle)
        if isInSession { self.names.insert(own.name) }
    }

    /// Takes the content the engine offers, which the peer has not answered, as one that the peer leaves unused.
    mutating func setAside(_ own: JingleRTPContent) throws {
        guard let transport = bundleTransport else { throw JingleCallError.mismatchedAnswer }
        try add(own: own, peer: own.unused(over: transport), isBundled: true, isInSession: false)
    }

    /// Takes the content `name` out of the session.
    mutating func remove(_ name: String) throws {
        names.remove(name)
        remote = try remote.changingContents { if $0.name == name { $0.senders = .none } }
    }

    /// New credentials on either side restart ICE.
    mutating func restart(local ownCredentials: JingleICETransport.Credentials?, remote peerCredentials: JingleICETransport.Credentials?) throws {
        if let ownCredentials { local = try local.restarted(with: ownCredentials) }
        if let peerCredentials { remote = try remote.restarted(with: peerCredentials) }
    }
}

private extension [JingleRTPContent] {
    func placing(_ content: JingleRTPContent) -> [JingleRTPContent] {
        contains { $0.name == content.name } ? map { $0.name == content.name ? content : $0 } : self + [content]
    }
}

extension JingleRTPContent {
    /// The update that tells the peer about a candidate, or `nil` when that belongs to other credentials.
    func announcing(_ candidate: JingleICECandidate) -> JingleTransportUpdate? {
        guard candidate.ufrag == nil || candidate.ufrag == transport.credentials?.ufrag else { return nil }
        return JingleTransportUpdate(for: self, candidates: [candidate])
    }

    /// This offered content after the own `answer`, which decides the DTLS role of a peer that left it open.
    func answered(by answer: JingleRTPContent, isBundled: Bool) -> JingleRTPContent {
        isBundled ? self : settingSetup(answer.transport.setup?.peerRole)
    }

    fileprivate func settingSetup(_ setup: JingleDTLSSetup?) -> JingleRTPContent {
        var content = self
        content.transport.setup = setup
        return content
    }
}

extension JingleCallDescription {
    func content(named name: String) -> JingleRTPContent? {
        contents.first { $0.name == name }
    }

    var credentials: [JingleICETransport.Credentials] {
        contents.compactMap(\.transport.credentials)
    }

    /// The credentials of the engine's description of a bundle, which all its contents repeat.
    func ownCredentials() throws -> JingleICETransport.Credentials {
        guard let credentials = credentials.first else { throw JingleCallError.malformed }
        return credentials
    }

    func changingContents(_ change: (inout JingleRTPContent) -> Void) throws -> JingleCallDescription {
        let contents = contents.map { content in
            var content = content
            change(&content)
            return content
        }
        return try JingleCallDescription(author: author, contents: contents, bundle: bundle)
    }

    /// The description after a restart of ICE, without the candidates of the credentials it had.
    func restarted(with credentials: JingleICETransport.Credentials) throws -> JingleCallDescription {
        try changingContents { content in
            content.transport.credentials = credentials
            content.transport.candidates = []
        }
    }

    /// The answer with its contents in the order of `offer`, which SDP requires.
    func inOrder(of offer: JingleCallDescription) throws -> JingleCallDescription {
        let ordered = offer.contents.compactMap { content(named: $0.name) }
        guard ordered.count == contents.count, ordered.count == offer.contents.count else { throw JingleCallError.mismatchedAnswer }
        return try JingleCallDescription(author: author, contents: ordered, bundle: bundle)
    }
}

extension JingleContentSenders {
    func includes(_ party: JingleParty) -> Bool {
        switch self {
        case .both: true
        case .none: false
        case .initiator: party == .initiator
        case .responder: party == .responder
        }
    }
}

private extension JingleDTLSSetup {
    /// The role of the peer of a side with this one, or `nil` while that side leaves it open.
    var peerRole: JingleDTLSSetup? {
        switch self {
        case .active: .passive
        case .passive: .active
        case .actpass: nil
        }
    }
}
