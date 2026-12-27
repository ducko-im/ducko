/// A message that proposes, answers or ends a call before or beside its Jingle session (XEP-0353).
public struct CallMessage: Sendable, Hashable {
    public enum Action: Sendable, Hashable {
        case propose([JingleMedia])
        case ringing
        case proceed
        /// `isTieBreak` tells that the proposal lost against the other side's, sent at the same moment.
        case reject(CallEndReason?, isTieBreak: Bool = false)
        case retract(CallEndReason?, isTieBreak: Bool = false)
        case finish(CallEndReason?)

        public var isTieBreak: Bool {
            switch self {
            case let .reject(_, isTieBreak), let .retract(_, isTieBreak): isTieBreak
            case .propose, .ringing, .proceed, .finish: false
            }
        }
    }

    /// Longer ids are refused, since an id is kept and sent back.
    private static let maximumIDLength = 256

    /// The call's id, which is also the `sid` of its Jingle session.
    public let id: String
    public let action: Action

    public init(id: String, action: Action) {
        self.id = id
        self.action = action
    }

    /// Reads a message as it arrived, live, in a carbon or in the archive. Only `type='chat'` counts, which leaves out a
    /// bounce that echoes a proposal, and a room message. A call message next to an encrypted payload does not count
    /// either, and `OMEMOModule` drops one from decrypted content.
    public init?(_ message: XMPPMessage) {
        guard message.messageType == .chat, !message.isEncrypted else { return nil }
        let candidates = message.element.children.lazy.compactMap { node -> CallMessage? in
            guard case let .element(child) = node, child.namespace == XMPPNamespaces.jingleMessage,
                  let id = child.attribute("id"), !id.isEmpty, id.utf8.count <= Self.maximumIDLength,
                  let action = Action(from: child) else { return nil }
            return CallMessage(id: id, action: action)
        }
        guard let first = candidates.first else { return nil }
        self = first
    }

    /// The message to send, kept in the archive so that the user's other devices learn of it.
    public func message(to recipient: JID, stanzaID: String) -> XMPPMessage {
        var message = XMPPMessage(type: .chat, to: recipient, id: stanzaID)
        var element = XMLElement(name: action.name, namespace: XMPPNamespaces.jingleMessage, attributes: ["id": id])
        for child in action.children {
            element.addChild(child)
        }
        message.element.addChild(element)
        message.element.addChild(XMLElement(name: "store", namespace: XMPPNamespaces.processingHints))
        return message
    }
}

private extension CallMessage.Action {
    init?(from element: XMLElement) {
        let reason = CallEndReason(in: element)
        let isTieBreak = element.child(named: "tie-break", namespace: XMPPNamespaces.jingleMessage) != nil
        switch element.name {
        case "propose":
            let media = JingleMedia.allCases.filter { media in
                element.children(named: "description").contains {
                    $0.namespace == XMPPNamespaces.jingleRTP && $0.attribute("media") == media.rawValue
                }
            }
            guard !media.isEmpty else { return nil }
            self = .propose(media)
        case "ringing": self = .ringing
        case "proceed": self = .proceed
        case "reject": self = .reject(reason, isTieBreak: isTieBreak)
        case "retract": self = .retract(reason, isTieBreak: isTieBreak)
        case "finish": self = .finish(reason)
        default: return nil
        }
    }

    var name: String {
        switch self {
        case .propose: "propose"
        case .ringing: "ringing"
        case .proceed: "proceed"
        case .reject: "reject"
        case .retract: "retract"
        case .finish: "finish"
        }
    }

    var children: [XMLElement] {
        switch self {
        case let .propose(media):
            media.map { XMLElement(name: "description", namespace: XMPPNamespaces.jingleRTP, attributes: ["media": $0.rawValue]) }
        case .ringing, .proceed:
            []
        case let .reject(reason, isTieBreak), let .retract(reason, isTieBreak):
            [reason?.element, isTieBreak ? XMLElement(name: "tie-break", namespace: XMPPNamespaces.jingleMessage) : nil].compactMap(\.self)
        case let .finish(reason):
            [reason?.element].compactMap(\.self)
        }
    }
}
