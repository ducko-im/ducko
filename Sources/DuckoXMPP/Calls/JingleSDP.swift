/// What may stand in an SDP line. A peer's text ends up in the engine's SDP, so a line break or a space in the wrong
/// place could add lines the peer has no right to.
enum SDPText {
    /// Printable ASCII without spaces.
    static func isToken(_ text: String, without excluded: String = "", atMost limit: Int = 256) -> Bool {
        isText(text, without: excluded + " ", atMost: limit)
    }

    /// Printable ASCII.
    static func isText(_ text: String, without excluded: String = "", atMost limit: Int = 256) -> Bool {
        !text.isEmpty && text.utf8.count <= limit && text.utf8.allSatisfy { (0x20 ... 0x7E).contains($0) && !excluded.utf8.contains($0) }
    }
}

private extension JingleContentSenders {
    /// The senders an SDP direction stands for in a description or an extension `author` wrote.
    init?(sdp direction: some StringProtocol, author: JingleParty) {
        switch direction {
        case "sendrecv": self = .both
        case "inactive": self = .none
        case "sendonly": self = author == .initiator ? .initiator : .responder
        case "recvonly": self = author == .initiator ? .responder : .initiator
        default: return nil
        }
    }

    func sdp(author: JingleParty) -> String {
        switch self {
        case .both: "sendrecv"
        case .none: "inactive"
        case .initiator: author == .initiator ? "sendonly" : "recvonly"
        case .responder: author == .responder ? "sendonly" : "recvonly"
        }
    }
}

/// The lines before the first `m=` line, or from one to the next.
private struct SDPSection {
    /// The words of the `m=` line, none for the session's section.
    var media: [String] = []
    /// The values of the `a=` lines by their name. A line without a value has an empty one.
    private var attributes: [String: [String]] = [:]

    subscript(name: String) -> [String] {
        attributes[name] ?? []
    }

    mutating func add(attribute line: Substring) {
        let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        attributes[String(parts[0]), default: []].append(parts.count > 1 ? String(parts[1]) : "")
    }

    /// The values of the lines called `name`, each a key and a text, such as `rtpmap`, by their key.
    func valuesByKey(_ name: String) -> [Substring: [Substring]] {
        let pairs = self[name].map { value in
            let parts = value.split(separator: " ", maxSplits: 1)
            return (parts.first ?? "", parts.count > 1 ? parts[1] : "")
        }
        return Dictionary(grouping: pairs, by: \.0).mapValues { $0.map(\.1) }
    }

    /// The session's section and one for each `m=` line.
    static func sections(of sdp: String) throws -> (session: SDPSection, media: [SDPSection]) {
        guard sdp.utf8.count <= 256 * 1024 else { throw JingleCallError.malformed }
        var sections = [SDPSection()]
        // Split by scalar, since the two that end a line make one Character.
        for line in sdp.unicodeScalars.split(whereSeparator: { $0 == "\r" || $0 == "\n" }).map({ Substring($0) }) {
            if line.hasPrefix("m=") {
                guard sections.count <= JingleLimits.contents else { throw JingleCallError.malformed }
                sections.append(SDPSection(media: line.dropFirst(2).split(separator: " ").map(String.init)))
            } else if line.hasPrefix("a=") {
                sections[sections.count - 1].add(attribute: line.dropFirst(2))
            }
        }
        return (sections[0], Array(sections.dropFirst()))
    }
}

// MARK: - Reading the Engine's SDP

public extension JingleCallDescription {
    /// Reads an offer the own engine made as `author`. `creators` names who added the contents both sides already know,
    /// and one it leaves out is the author's own.
    init(offer sdp: String, author: JingleParty, creators: [String: JingleParty] = [:]) throws {
        let (session, media) = try SDPSection.sections(of: sdp)
        let direction = session.direction(author: author) ?? .both
        let bundles = session["group"].map { $0.split(separator: " ") }.filter { $0.first == Substring(JingleBundle.semantics) && $0.count > 1 }
        guard bundles.count <= 1 else { throw JingleCallError.malformed }
        try self.init(
            author: author,
            contents: media.map { section in
                guard let name = section["mid"].first, SDPText.isToken(name) else { throw JingleCallError.malformed }
                guard section.media.count > 1, section.media[1] != "0" || !section["bundle-only"].isEmpty else {
                    throw JingleCallError.rejectedContent(name: name)
                }
                return try JingleRTPContent(
                    name: name, creator: creators[name] ?? author, senders: section.direction(author: author) ?? direction,
                    description: JingleRTPDescription(section, session: session, author: author),
                    transport: JingleICETransport(section, session: session)
                )
            },
            bundle: bundles.first.map { try JingleBundle(names: $0.dropFirst().map(String.init)) }
        )
    }

    /// Reads the own engine's answer to `offer`. What the answer may not add or change is taken from the offer
    /// (XEP-0293, XEP-0294).
    init(answer sdp: String, to offer: JingleCallDescription) throws {
        let offered = Dictionary(uniqueKeysWithValues: offer.contents.map { ($0.name, $0) })
        let answer = try Self(offer: sdp, author: offer.author.other, creators: offered.mapValues(\.creator))
        guard answer.bundle == nil || JingleAcceptedBundle(offered: offer.bundle, answered: answer.bundle) != nil else {
            throw JingleCallError.mismatchedAnswer
        }
        try self.init(
            author: answer.author,
            contents: answer.contents.map { content in
                guard let offer = offered[content.name] else { throw JingleCallError.mismatchedAnswer }
                return try content.answering(offer)
            },
            bundle: answer.bundle
        )
    }
}

public extension JingleICECandidate {
    /// Reads a candidate the engine found, with or without the `a=` of an SDP line.
    init?(sdp line: String) {
        self.init(sdp: line, ufrag: nil)
    }

    /// `ufrag` names the credentials of a candidate whose line does not.
    fileprivate init?(sdp line: String, ufrag: String?) {
        let words = line.split(separator: " ")
        guard words.count >= 8, words[6] == "typ", let prefix = ["a=candidate:", "candidate:"].first(where: line.hasPrefix) else { return nil }
        var values = [
            "foundation": words[0].dropFirst(prefix.count), "component": words[1], "protocol": words[2], "priority": words[3],
            "ip": words[4], "port": words[5], "type": words[7]
        ]
        let names = ["raddr": "rel-addr", "rport": "rel-port", "generation": "generation", "network-id": "network", "ufrag": "ufrag"]
        for index in stride(from: 8, to: words.count - 1, by: 2) {
            if let name = names[String(words[index])] { values[name] = words[index + 1] }
        }
        self.init({ values[$0].map(String.init) }, ufrag: values["ufrag"].map(String.init) ?? ufrag)
    }
}

private extension SDPSection {
    func direction(author: JingleParty) -> JingleContentSenders? {
        for direction in ["sendrecv", "sendonly", "recvonly", "inactive"] where !self[direction].isEmpty {
            return JingleContentSenders(sdp: direction, author: author)
        }
        return nil
    }
}

private extension JingleICETransport {
    init(_ section: SDPSection, session: SDPSection) throws {
        func values(_ name: String) -> [String] {
            section[name].isEmpty ? session[name] : section[name]
        }
        guard let ufrag = values("ice-ufrag").first, let pwd = values("ice-pwd").first,
              let credentials = Credentials(ufrag: ufrag, pwd: pwd) else { throw JingleCallError.malformed }
        let fingerprints = values("fingerprint").compactMap { line -> JingleDTLSFingerprint? in
            let words = line.split(separator: " ")
            return words.count == 2 ? JingleDTLSFingerprint(hash: String(words[0]), value: String(words[1])) : nil
        }
        guard !fingerprints.isEmpty else { throw JingleCallError.missingFingerprint }
        guard let setup = values("setup").first.flatMap(JingleDTLSSetup.init) else { throw JingleCallError.malformed }
        self.init(
            credentials: credentials, candidates: section["candidate"].compactMap { JingleICECandidate(sdp: "candidate:" + $0, ufrag: ufrag) },
            fingerprints: fingerprints, setup: setup
        )
    }
}

private extension JingleRTPDescription {
    init(_ section: SDPSection, session: SDPSection, author: JingleParty) throws {
        guard let media = section.media.first.flatMap(JingleMedia.init) else { throw JingleCallError.unsupportedApplication }
        let feedback = section.valuesByKey("rtcp-fb")
        try self.init(
            media: media,
            payloadTypes: Self.payloadTypes(of: section, feedback: feedback),
            feedback: JingleRTCPFeedback(sdp: feedback["*"] ?? []),
            headerExtensions: section["extmap"].compactMap { JingleRTPHeaderExtension(sdp: $0, author: author) },
            allowsMixedExtensionHeaders: !section["extmap-allow-mixed"].isEmpty || !session["extmap-allow-mixed"].isEmpty,
            isRTCPMultiplexed: !section["rtcp-mux"].isEmpty,
            sources: Self.sources(of: section),
            sourceGroups: section["ssrc-group"].compactMap { line in
                let words = line.split(separator: " ")
                return JingleRTPSourceGroup(semantics: words.first.map(String.init) ?? "", sources: words.dropFirst().compactMap { UInt32($0) })
            }
        )
    }

    private static func payloadTypes(of section: SDPSection, feedback: [Substring: [Substring]]) throws -> [JingleRTPPayloadType] {
        let codecs = section.valuesByKey("rtpmap")
        let formats = section.valuesByKey("fmtp")
        return try section.media.dropFirst(3).compactMap { number in
            guard let id = UInt8(number) else { return nil }
            let codec = codecs[Substring(number)]?.first?.split(separator: "/") ?? []
            return try JingleRTPPayloadType(
                id: id, name: codec.first.map(String.init), clockRate: codec.dropFirst().first.flatMap { UInt32($0) },
                channels: codec.dropFirst(2).first.flatMap { UInt8($0) } ?? 1,
                parameters: (formats[Substring(number)] ?? []).flatMap { $0.split(separator: ";") }.compactMap {
                    JingleRTPParameter(sdp: $0.drop { $0 == " " }, in: .format)
                },
                feedback: JingleRTCPFeedback(sdp: feedback[Substring(number)] ?? [])
            )
        }
    }

    /// The sources in the order they first appear, each with the parameters of all its lines.
    private static func sources(of section: SDPSection) -> [JingleRTPSource] {
        var sources: [JingleRTPSource] = []
        var indices: [UInt32: Int] = [:]
        for line in section["ssrc"] {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard let ssrc = parts.first.flatMap({ UInt32($0) }) else { continue }
            let index = indices[ssrc] ?? sources.count
            if index == sources.count {
                indices[ssrc] = index
                sources.append(JingleRTPSource(ssrc: ssrc, parameters: []))
            }
            if parts.count > 1, let parameter = JingleRTPParameter(sdp: parts[1], in: .source) {
                sources[index].parameters.append(parameter)
            }
        }
        return sources
    }
}

private extension JingleRTPHeaderExtension {
    /// Reads `<id>[/<direction>] <uri> [<parameters>]`. XEP-0294's `senders` says who may send the extension, which is
    /// what the direction means from its author's side. The mapping example there has it the other way round.
    init?(sdp line: String, author: JingleParty) {
        let words = line.split(separator: " ")
        guard words.count >= 2 else { return nil }
        let number = words[0].split(separator: "/", maxSplits: 1)
        guard let id = number.first.flatMap({ UInt16($0) }),
              let senders = JingleContentSenders(sdp: number.count > 1 ? number[1] : "sendrecv", author: author) else { return nil }
        self.init(
            id: id, uri: String(words[1]), senders: senders,
            parameters: words.dropFirst(2).compactMap { JingleRTPParameter(sdp: $0, in: .headerExtension) }
        )
    }
}

// MARK: - Writing SDP for the Engine

public extension JingleCallDescription {
    /// The description as the SDP the engine takes. Throws when a content would run without encryption, see
    /// `requireFingerprints(accepted:)`.
    func sdp(accepted: JingleAcceptedBundle?) throws -> String {
        var lines = ["v=0", "o=- 0 0 IN IP4 0.0.0.0", "s=-", "t=0 0"]
        if let bundle {
            guard Set(bundle.names).isSubset(of: contents.map(\.name)) else { throw JingleCallError.malformed }
            lines.append("a=group:\(JingleBundle.semantics) \(bundle.names.joined(separator: " "))")
        }
        for content in contents {
            let transport = try encryptedTransport(of: content, accepted: accepted)
            guard let credentials = transport.credentials, let setup = transport.setup else { throw JingleCallError.malformed }
            let numbers = content.description.payloadTypes.map { String($0.id) }.joined(separator: " ")
            lines += [
                "m=\(content.description.media.rawValue) 9 UDP/TLS/RTP/SAVPF \(numbers)",
                "c=IN IP4 0.0.0.0"
            ]
            lines += content.description.bandwidth.map { ["b=\($0.type):\($0.value)"] } ?? []
            lines += [
                "a=mid:\(content.name)",
                "a=\(content.senders.sdp(author: author))",
                "a=ice-ufrag:\(credentials.ufrag)",
                "a=ice-pwd:\(credentials.pwd)",
                "a=ice-options:trickle"
            ]
            lines += transport.fingerprints.map { "a=fingerprint:\($0.hash) \($0.value)" }
            lines.append("a=setup:\(setup.rawValue)")
            lines += content.description.sdpLines(author: author)
            lines += transport.candidates.map { "a=\($0.sdp)" }
        }
        return lines.map { $0 + "\r\n" }.joined()
    }
}

public extension JingleTransportUpdate {
    /// The candidates as the engine takes them one by one, each naming the credentials it belongs to.
    var candidateLines: [String] {
        transport.candidates.map { candidate in candidate.ufrag.map { "\(candidate.sdp) ufrag \($0)" } ?? candidate.sdp }
    }
}

private extension JingleICECandidate {
    var sdp: String {
        var words = ["candidate:\(foundation)", String(component), "udp", String(priority), address, String(port), "typ", type.rawValue]
        if let related { words += ["raddr", related.address, "rport", String(related.port)] }
        words += ["generation", String(generation)]
        if network != 0 { words += ["network-id", String(network)] }
        return words.joined(separator: " ")
    }
}

private extension JingleRTPDescription {
    func sdpLines(author: JingleParty) -> [String] {
        var lines = isRTCPMultiplexed ? ["a=rtcp-mux"] : []
        if allowsMixedExtensionHeaders { lines.append("a=extmap-allow-mixed") }
        lines += headerExtensions.map { item in
            let direction = item.senders == .both ? "" : "/" + item.senders.sdp(author: author)
            return (["a=extmap:\(item.id)\(direction)", item.uri] + item.parameters.map { $0.sdp(in: .headerExtension) }).joined(separator: " ")
        }
        lines += feedback.sdpLines(for: "*")
        lines += payloadTypes.flatMap(\.sdpLines)
        lines += sourceGroups.map { "a=ssrc-group:\($0.semantics) \($0.sources.map(String.init).joined(separator: " "))" }
        lines += sources.flatMap { source in
            source.parameters.map { "a=ssrc:\(source.ssrc) \($0.sdp(in: .source))" }
        }
        return lines
    }
}

private extension JingleRTPPayloadType {
    var sdpLines: [String] {
        var lines: [String] = []
        if let name, let clockRate {
            lines.append("a=rtpmap:\(id) \(name)/\(clockRate)" + (channels > 1 ? "/\(channels)" : ""))
        }
        lines += feedback.sdpLines(for: String(id))
        if !parameters.isEmpty {
            lines.append("a=fmtp:\(id) " + parameters.map { $0.sdp(in: .format) }.joined(separator: ";"))
        }
        return lines
    }
}
