public struct XMPPPresence: XMPPStanza {
    public var element: XMLElement

    public init(element: XMLElement) {
        self.element = element
    }

    public init(type: PresenceType? = nil, to: JID? = nil, id: String? = nil) {
        var attributes: [String: String] = [:]
        if let type { attributes["type"] = type.rawValue }
        if let to { attributes["to"] = to.description }
        if let id { attributes["id"] = id }
        self.element = XMLElement(name: "presence", attributes: attributes)
    }

    // MARK: - Presence Type

    /// Presence type attribute. `nil` means available per RFC 6121.
    public enum PresenceType: String, Sendable {
        case unavailable
        case subscribe
        case subscribed
        case unsubscribe
        case unsubscribed
        case probe
        case error
    }

    public var presenceType: PresenceType? {
        get { type.flatMap(PresenceType.init(rawValue:)) }
        set { type = newValue?.rawValue }
    }

    // MARK: - Show

    public enum Show: String, Comparable, Sendable {
        case chat
        case away
        case xa
        case dnd

        private var sortOrder: Int {
            switch self {
            case .chat: 0
            case .away: 1
            case .xa: 2
            case .dnd: 3
            }
        }

        public static func < (lhs: Show, rhs: Show) -> Bool {
            lhs.sortOrder < rhs.sortOrder
        }
    }

    public var show: Show? {
        get { element.childText(named: "show").flatMap(Show.init(rawValue:)) }
        set { element.setChildText(named: "show", to: newValue?.rawValue) }
    }

    // MARK: - Status

    public var status: String? {
        get { element.childText(named: "status") }
        set { element.setChildText(named: "status", to: newValue) }
    }

    // MARK: - Priority

    public var priority: Int {
        get { element.childText(named: "priority").flatMap(Int.init) ?? 0 }
        set { element.setChildText(named: "priority", to: String(newValue)) }
    }

    // MARK: - Idle

    /// The time of the sender's last interaction (XEP-0319), as an XEP-0082 timestamp. `nil` when they are active or do
    /// not share it.
    public var idleSince: String? {
        get { element.child(named: "idle", namespace: XMPPNamespaces.idle)?.attribute("since") }
        set {
            element.children.removeAll {
                guard case let .element(child) = $0 else { return false }
                return child.name == "idle" && child.namespace == XMPPNamespaces.idle
            }
            if let newValue {
                element.addChild(XMLElement(name: "idle", namespace: XMPPNamespaces.idle, attributes: ["since": newValue]))
            }
        }
    }

    // MARK: - Room Occupant

    /// Whether a room sent this for one of its occupants, which its `muc#user` element says (XEP-0045 §7.2.2). The
    /// `from` address alone looks like a contact's.
    public var isFromRoomOccupant: Bool {
        element.child(named: "x", namespace: XMPPNamespaces.mucUser) != nil
    }
}
