public enum JingleMedia: String, CaseIterable, Sendable {
    case audio
    case video
}

/// What a content shows, for an app to give it its place (XEP-0507, after RFC 4796).
public enum JingleContentCategory: String, Sendable {
    /// A screen or a presentation.
    case slides
    case speaker
    case signLanguage = "sl"
    case main
    case alternative = "alt"
}

/// How often a stranger's description may repeat an element. More refuses the whole.
enum JingleLimits {
    static let contents = 16
    static let payloadTypes = 128
    static let headerExtensions = 64
    static let categories = 16
    static let feedback = 32
    static let parameters = 64
    static let sources = 64
    static let candidates = 128
    static let fingerprints = 8
}

/// A `<parameter/>`, or the `a=b` form of it in an SDP line. A form without a value has it only as its name.
struct JingleRTPParameter: Hashable {
    /// The SDP line a parameter is in, which decides what may stand in it.
    enum Line {
        case format
        case feedback
        case headerExtension
        case source

        var separator: String {
            switch self {
            case .format, .feedback, .headerExtension: "="
            case .source: ":"
            }
        }

        fileprivate func allows(name: String) -> Bool {
            switch self {
            case .format: SDPText.isText(name, without: "=;")
            case .feedback, .headerExtension: SDPText.isToken(name, without: "=")
            case .source: SDPText.isToken(name, without: ":")
            }
        }

        fileprivate func allows(value: String) -> Bool {
            switch self {
            case .format: SDPText.isText(value, without: ";", atMost: 4096)
            case .feedback, .headerExtension: SDPText.isToken(value)
            case .source: SDPText.isText(value)
            }
        }
    }

    let name: String
    let value: String?

    init?(name: String, value: String?, in line: Line) {
        let value = value.flatMap { $0.isEmpty ? nil : $0 }
        // Some apps put a form without a name, such as redundant audio's, into the value.
        let isNameless = name.isEmpty
        guard let actualName = isNameless ? value : name, line.allows(name: actualName) else { return nil }
        self.name = actualName
        self.value = isNameless ? nil : value
        if let value = self.value, !line.allows(value: value) { return nil }
    }

    /// Reads one parameter of an SDP line.
    init?(sdp: some StringProtocol, in line: Line) {
        let parts = sdp.split(separator: line.separator, maxSplits: 1, omittingEmptySubsequences: false)
        guard let name = parts.first else { return nil }
        self.init(name: String(name), value: parts.count > 1 ? String(parts[1]) : nil, in: line)
    }

    func sdp(in line: Line) -> String {
        value.map { name + line.separator + $0 } ?? name
    }

    static func parameters(in element: XMLElement, line: Line) throws -> [JingleRTPParameter] {
        try element.children(named: "parameter", atMost: JingleLimits.parameters).compactMap {
            JingleRTPParameter(name: $0.attribute("name") ?? "", value: $0.attribute("value"), in: line)
        }
    }

    /// XEP-0167 requires a value, also an empty one, where the other formats leave it out.
    func element(requiresValue: Bool = false) -> XMLElement {
        var element = XMLElement(name: "parameter", attributes: ["name": name])
        if let value = value ?? (requiresValue ? "" : nil) { element.setAttribute("value", value: value) }
        return element
    }
}

/// The RTCP feedback of a content or of one payload type (XEP-0293).
struct JingleRTCPFeedback: Hashable {
    struct Message: Hashable {
        let type: String
        let subtype: String?
        let parameters: [JingleRTPParameter]

        init?(type: String, subtype: String?, parameters: [JingleRTPParameter]) {
            guard SDPText.isToken(type), subtype.map({ SDPText.isToken($0) }) ?? true else { return nil }
            self.type = type
            self.subtype = subtype
            self.parameters = parameters
        }

        var sdp: String {
            ([type, subtype].compactMap(\.self) + parameters.map { $0.sdp(in: .feedback) }).joined(separator: " ")
        }
    }

    var messages: [Message] = []
    /// The least number of milliseconds between two regular reports (`trr-int`).
    var minimumInterval: UInt32?

    var isEmpty: Bool {
        messages.isEmpty && minimumInterval == nil
    }

    init() {}

    init(in element: XMLElement) throws {
        self.messages = try element.children(named: "rtcp-fb", in: XMPPNamespaces.jingleRTCPFeedback, atMost: JingleLimits.feedback).compactMap {
            try Message(type: $0.attribute("type") ?? "", subtype: $0.attribute("subtype"), parameters: JingleRTPParameter.parameters(in: $0, line: .feedback))
        }
        self.minimumInterval = element.child(named: "rtcp-fb-trr-int", namespace: XMPPNamespaces.jingleRTCPFeedback)?
            .attribute("value").flatMap(UInt32.init)
    }

    /// Reads the values of the `rtcp-fb` lines that name one payload type, or `*`.
    init(sdp lines: [Substring]) throws {
        guard lines.count <= JingleLimits.feedback else { throw JingleCallError.malformed }
        for line in lines {
            let words = line.split(separator: " ")
            guard let type = words.first else { continue }
            if type == "trr-int" {
                self.minimumInterval = words.dropFirst().first.flatMap { UInt32($0) }
            } else if let message = Message(
                type: String(type), subtype: words.dropFirst().first.map(String.init),
                parameters: words.dropFirst(2).compactMap { JingleRTPParameter(sdp: $0, in: .feedback) }
            ) {
                messages.append(message)
            }
        }
    }

    var elements: [XMLElement] {
        var elements = messages.map { message in
            var element = XMLElement(name: "rtcp-fb", namespace: XMPPNamespaces.jingleRTCPFeedback, attributes: ["type": message.type])
            if let subtype = message.subtype { element.setAttribute("subtype", value: subtype) }
            message.parameters.forEach { element.addChild($0.element()) }
            return element
        }
        if let minimumInterval {
            elements.append(Self.element(minimumInterval: minimumInterval))
        }
        return elements
    }

    private static func element(minimumInterval: UInt32) -> XMLElement {
        XMLElement(name: "rtcp-fb-trr-int", namespace: XMPPNamespaces.jingleRTCPFeedback, attributes: ["value": String(minimumInterval)])
    }

    func sdpLines(for payloadType: String) -> [String] {
        (messages.map(\.sdp) + [minimumInterval.map { "trr-int \($0)" }].compactMap(\.self)).map { "a=rtcp-fb:\(payloadType) \($0)" }
    }

    /// What of `self`, as offered, an answer that carries any of `answers` keeps. Nothing is altered or added.
    fileprivate func kept(by answers: [JingleRTCPFeedback]) -> JingleRTCPFeedback {
        let accepted = Set(answers.flatMap(\.messages).map(\.sdp))
        var kept = JingleRTCPFeedback()
        kept.messages = messages.filter { accepted.contains($0.sdp) }
        kept.minimumInterval = answers.contains { $0.minimumInterval == minimumInterval } ? minimumInterval : nil
        return kept
    }
}

/// A codec with its number in the RTP packets.
struct JingleRTPPayloadType: Hashable {
    let id: UInt8
    let name: String?
    let clockRate: UInt32?
    let channels: UInt8
    let parameters: [JingleRTPParameter]
    var feedback: JingleRTCPFeedback

    /// Numbers below 96 can stand for a codec by themselves. Any other needs its name and clock rate.
    init?(id: UInt8, name: String?, clockRate: UInt32?, channels: UInt8, parameters: [JingleRTPParameter], feedback: JingleRTCPFeedback) {
        guard id < 128, id < 96 || (name != nil && clockRate != nil), name.map({ SDPText.isToken($0, without: "/") }) ?? true else { return nil }
        self.id = id
        self.name = name
        self.clockRate = clockRate
        self.channels = channels
        self.parameters = parameters
        self.feedback = feedback
    }

    init?(from element: XMLElement) throws {
        guard let id = element.attribute("id").flatMap(UInt8.init) else { return nil }
        try self.init(
            id: id, name: element.attribute("name"), clockRate: element.attribute("clockrate").flatMap(UInt32.init),
            channels: element.attribute("channels").flatMap(UInt8.init) ?? 1,
            parameters: JingleRTPParameter.parameters(in: element, line: .format), feedback: JingleRTCPFeedback(in: element)
        )
    }

    var element: XMLElement {
        var element = XMLElement(name: "payload-type", attributes: ["id": String(id)])
        if let name { element.setAttribute("name", value: name) }
        if let clockRate { element.setAttribute("clockrate", value: String(clockRate)) }
        if channels > 1 { element.setAttribute("channels", value: String(channels)) }
        parameters.forEach { element.addChild($0.element(requiresValue: true)) }
        feedback.elements.forEach { element.addChild($0) }
        return element
    }
}

/// Extra data in the RTP packets' headers (XEP-0294).
struct JingleRTPHeaderExtension: Hashable {
    let id: UInt16
    let uri: String
    /// Which side may send it.
    var senders: JingleContentSenders
    let parameters: [JingleRTPParameter]

    init?(id: UInt16, uri: String, senders: JingleContentSenders, parameters: [JingleRTPParameter]) {
        guard (1 ... 256).contains(id) || Self.isPlaceholder(id), SDPText.isToken(uri, atMost: 1024) else { return nil }
        self.id = id
        self.uri = uri
        self.senders = senders
        self.parameters = parameters
    }

    init?(from element: XMLElement) throws {
        guard let id = element.attribute("id").flatMap(UInt16.init), let uri = element.attribute("uri"),
              let senders = JingleContentSenders(rawValue: element.attribute("senders") ?? "both") else { return nil }
        try self.init(id: id, uri: uri, senders: senders, parameters: JingleRTPParameter.parameters(in: element, line: .headerExtension))
    }

    var element: XMLElement {
        var element = XMLElement(name: "rtp-hdrext", namespace: XMPPNamespaces.jingleRTPHeaderExtensions, attributes: ["id": String(id), "uri": uri])
        if senders != .both { element.setAttribute("senders", value: senders.rawValue) }
        parameters.forEach { element.addChild($0.element()) }
        return element
    }

    /// An offer may give several extensions a number no packet can carry, for the answer to replace (RFC 8285 §7).
    private static func isPlaceholder(_ id: UInt16) -> Bool {
        (4096 ... 4351).contains(id)
    }

    /// The extension as an answer may carry it, or `nil` when it was not offered like that. Only `both` can be narrowed.
    fileprivate func answering(_ offered: [JingleRTPHeaderExtension]) -> JingleRTPHeaderExtension? {
        guard let offer = offered.first(where: { $0.uri == uri && ($0.id == id || Self.isPlaceholder($0.id)) }), offer.senders == .both || senders == .both || senders == offer.senders else { return nil }
        return JingleRTPHeaderExtension(
            id: id, uri: uri, senders: offer.senders == .both ? senders : offer.senders, parameters: offer.parameters
        )
    }
}

/// A stream's identifier in the RTP packets, with what is said about it (XEP-0339).
struct JingleRTPSource: Hashable {
    let ssrc: UInt32
    var parameters: [JingleRTPParameter]

    var element: XMLElement {
        var element = XMLElement(name: "source", namespace: XMPPNamespaces.jingleRTPSources, attributes: ["ssrc": String(ssrc)])
        parameters.forEach { element.addChild($0.element()) }
        return element
    }
}

/// Streams that belong together, such as a video and its retransmissions.
struct JingleRTPSourceGroup: Hashable {
    let semantics: String
    let sources: [UInt32]

    init?(semantics: String, sources: [UInt32]) {
        guard SDPText.isToken(semantics), !sources.isEmpty, sources.count <= JingleLimits.sources else { return nil }
        self.semantics = semantics
        self.sources = sources
    }

    var element: XMLElement {
        var element = XMLElement(name: "ssrc-group", namespace: XMPPNamespaces.jingleRTPSources, attributes: ["semantics": semantics])
        sources.forEach { element.addChild(XMLElement(name: "source", attributes: ["ssrc": String($0)])) }
        return element
    }
}

/// How much of the network a description's author wants the other side to use at most (XEP-0167).
struct JingleRTPBandwidth: Hashable {
    /// What the number counts, such as `AS` for kilobits per second.
    let type: String
    let value: Int32

    init?(from element: XMLElement) {
        let words = (element.textContent ?? "").split(whereSeparator: \.isWhitespace)
        guard let type = element.attribute("type"), SDPText.isToken(type, without: ":"),
              words.count == 1, let value = Int32(words[0]), value >= 0 else { return nil }
        self.type = type
        self.value = value
    }
}

/// The media of a content: its codecs and how their packets look (XEP-0167).
public struct JingleRTPDescription: Sendable, Hashable {
    public let media: JingleMedia
    private(set) var payloadTypes: [JingleRTPPayloadType]
    /// Only a peer names one. The own engine never does.
    let bandwidth: JingleRTPBandwidth?
    /// The feedback for every payload type.
    private(set) var feedback: JingleRTCPFeedback
    private(set) var headerExtensions: [JingleRTPHeaderExtension]
    private(set) var allowsMixedExtensionHeaders: Bool
    let isRTCPMultiplexed: Bool
    private(set) var sources: [JingleRTPSource]
    private(set) var sourceGroups: [JingleRTPSourceGroup]
    /// The engine knows nothing of it.
    var categories: [JingleContentCategory]

    init(
        media: JingleMedia, payloadTypes: [JingleRTPPayloadType], bandwidth: JingleRTPBandwidth? = nil, feedback: JingleRTCPFeedback,
        headerExtensions: [JingleRTPHeaderExtension], allowsMixedExtensionHeaders: Bool, isRTCPMultiplexed: Bool,
        sources: [JingleRTPSource], sourceGroups: [JingleRTPSourceGroup], categories: [JingleContentCategory] = []
    ) throws {
        guard !payloadTypes.isEmpty, Set(payloadTypes.map(\.id)).count == payloadTypes.count,
              Set(sources.map(\.ssrc)).count == sources.count else { throw JingleCallError.malformed }
        self.media = media
        self.payloadTypes = payloadTypes
        self.bandwidth = bandwidth
        self.feedback = feedback
        self.headerExtensions = headerExtensions
        self.allowsMixedExtensionHeaders = allowsMixedExtensionHeaders
        self.isRTCPMultiplexed = isRTCPMultiplexed
        self.sources = sources
        self.sourceGroups = sourceGroups
        self.categories = categories
    }

    // MARK: - XML

    /// Reads the description of `content`. Details this side cannot use are left out.
    init(in content: XMLElement) throws {
        let descriptions = content.children(named: "description")
        guard let element = descriptions.first, descriptions.count == 1 else { throw JingleCallError.malformed }
        guard element.namespace == XMPPNamespaces.jingleRTP,
              let media = element.attribute("media").flatMap(JingleMedia.init) else { throw JingleCallError.unsupportedApplication }

        let sources = XMPPNamespaces.jingleRTPSources
        try self.init(
            media: media,
            payloadTypes: element.children(named: "payload-type", atMost: JingleLimits.payloadTypes)
                .compactMap(JingleRTPPayloadType.init(from:)),
            bandwidth: element.child(named: "bandwidth").flatMap(JingleRTPBandwidth.init(from:)),
            feedback: JingleRTCPFeedback(in: element),
            headerExtensions: element
                .children(named: "rtp-hdrext", in: XMPPNamespaces.jingleRTPHeaderExtensions, atMost: JingleLimits.headerExtensions)
                .compactMap(JingleRTPHeaderExtension.init(from:)),
            allowsMixedExtensionHeaders: element.child(named: "extmap-allow-mixed", namespace: XMPPNamespaces.jingleRTPHeaderExtensions) != nil,
            isRTCPMultiplexed: !element.children(named: "rtcp-mux", atMost: 1).isEmpty,
            sources: element.children(named: "source", in: sources, atMost: JingleLimits.sources).compactMap { source in
                guard let ssrc = source.attribute("ssrc").flatMap(UInt32.init) else { return nil }
                return try JingleRTPSource(ssrc: ssrc, parameters: JingleRTPParameter.parameters(in: source, line: .source))
            },
            sourceGroups: element.children(named: "ssrc-group", in: sources, atMost: JingleLimits.sources).compactMap { group in
                try JingleRTPSourceGroup(
                    semantics: group.attribute("semantics") ?? "",
                    sources: group.children(named: "source", atMost: JingleLimits.sources).compactMap { $0.attribute("ssrc").flatMap(UInt32.init) }
                )
            },
            categories: element.children(named: "category", in: XMPPNamespaces.jingleContentCategory, atMost: JingleLimits.categories)
                .compactMap { $0.attribute("name").flatMap(JingleContentCategory.init) }
        )
    }

    var element: XMLElement {
        var element = XMLElement(name: "description", namespace: XMPPNamespaces.jingleRTP, attributes: ["media": media.rawValue])
        for category in categories {
            element.addChild(XMLElement(name: "category", namespace: XMPPNamespaces.jingleContentCategory, attributes: ["name": category.rawValue]))
        }
        payloadTypes.forEach { element.addChild($0.element) }
        feedback.elements.forEach { element.addChild($0) }
        headerExtensions.forEach { element.addChild($0.element) }
        if allowsMixedExtensionHeaders {
            element.addChild(XMLElement(name: "extmap-allow-mixed", namespace: XMPPNamespaces.jingleRTPHeaderExtensions))
        }
        if isRTCPMultiplexed { element.addChild(XMLElement(name: "rtcp-mux")) }
        sourceGroups.forEach { element.addChild($0.element) }
        sources.forEach { element.addChild($0.element) }
        return element
    }

    // MARK: - Answers

    /// The description without the streams its author would send.
    var withoutSources: JingleRTPDescription {
        var description = self
        description.sources = []
        description.sourceGroups = []
        return description
    }

    /// The description as an answer to `offer` may carry it. The engine writes its answer from its own point of view, so
    /// it can spell out for each payload type what was offered for all of them.
    func answering(_ offer: JingleRTPDescription) -> JingleRTPDescription {
        var answer = self
        let offeredByID = Dictionary(uniqueKeysWithValues: offer.payloadTypes.map { ($0.id, $0.feedback) })
        for index in payloadTypes.indices {
            let offered = offeredByID[payloadTypes[index].id] ?? JingleRTCPFeedback()
            answer.payloadTypes[index].feedback = offered.kept(by: [payloadTypes[index].feedback, feedback])
        }
        answer.feedback = offer.feedback.kept(by: [feedback] + payloadTypes.map(\.feedback))
        if answer.hasNoFeedback, !offer.hasNoFeedback {
            // XEP-0293: this alone tells that the answer stays with the feedback profile.
            answer.feedback.minimumInterval = offer.feedback.minimumInterval
                ?? offer.payloadTypes.lazy.compactMap(\.feedback.minimumInterval).first ?? 0
        }
        answer.headerExtensions = headerExtensions.compactMap { $0.answering(offer.headerExtensions) }
        answer.allowsMixedExtensionHeaders = allowsMixedExtensionHeaders && offer.allowsMixedExtensionHeaders
        return answer
    }

    private var hasNoFeedback: Bool {
        feedback.isEmpty && payloadTypes.allSatisfy(\.feedback.isEmpty)
    }
}
