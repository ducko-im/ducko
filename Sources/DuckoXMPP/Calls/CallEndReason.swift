/// Why a call or a proposal ended: a Jingle `<reason/>` (XEP-0166 §7.4), as session-terminate and the call messages of
/// XEP-0353 carry it.
public struct CallEndReason: Sendable, Hashable {
    public enum Condition: String, CaseIterable, Sendable {
        case alternativeSession = "alternative-session"
        case busy
        case cancel
        case connectivityError = "connectivity-error"
        case decline
        case expired
        case failedApplication = "failed-application"
        case failedTransport = "failed-transport"
        case generalError = "general-error"
        case gone
        case incompatibleParameters = "incompatible-parameters"
        case mediaError = "media-error"
        case securityError = "security-error"
        case success
        case timeout
        case unsupportedApplications = "unsupported-applications"
        case unsupportedTransports = "unsupported-transports"
    }

    public let condition: Condition
    /// The sender's own words, which only it vouches for.
    public let text: String?

    public init(_ condition: Condition, text: String? = nil) {
        self.condition = condition
        self.text = text
    }

    /// Reads the `<reason/>` inside `parent`, a `<jingle/>` or a call message's element.
    public init?(in parent: XMLElement) {
        guard let reason = parent.child(named: "reason", namespace: XMPPNamespaces.jingle) else { return nil }
        let conditions = reason.children.lazy.compactMap { node -> Condition? in
            guard case let .element(child) = node, child.namespace == nil || child.namespace == XMPPNamespaces.jingle else { return nil }
            return Condition(rawValue: child.name)
        }
        guard let condition = conditions.first else { return nil }
        let text = reason.childText(named: "text")
        self.init(condition, text: text.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 })
    }

    public var element: XMLElement {
        var reason = XMLElement(name: "reason", namespace: XMPPNamespaces.jingle)
        reason.addChild(XMLElement(name: condition.rawValue))
        if let text { reason.setChildText(named: "text", to: text) }
        return reason
    }
}
