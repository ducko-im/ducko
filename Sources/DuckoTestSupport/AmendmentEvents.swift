import DuckoXMPP

/// The events that corrections, retractions and moderations come in, each with a stanza that says the same. `besides` are
/// further children of the stanza, such as a delay.
public extension XMPPEvent {
    static func correction(
        originalID: String, newBody: String, replyFallbackRange: Range<Int>? = nil, from: JID, messageType: XMPPMessage.MessageType,
        roomAuthor: RoomAuthorIdentity? = nil, id: String? = nil, besides: [XMLElement] = []
    ) -> XMPPEvent {
        let replace = XMLElement(name: "replace", namespace: XMPPNamespaces.messageCorrect, attributes: ["id": originalID])
        let quote = replyFallbackRange.map { FallbackIndication(for: XMPPNamespaces.messageReply, bodyRange: $0).element }
        let message = stanza(messageType, from: from, id: id, body: newBody, elements: [replace] + [quote].compactMap(\.self) + besides)
        return .messageCorrected(
            originalID: originalID, newBody: newBody, replyFallbackRange: replyFallbackRange, from: from, messageType: messageType,
            message: message, roomAuthor: roomAuthor
        )
    }

    static func retraction(
        originalID: String, from: JID, messageType: XMPPMessage.MessageType, roomAuthor: RoomAuthorIdentity? = nil, id: String? = nil,
        besides: [XMLElement] = []
    ) -> XMPPEvent {
        let retract = XMLElement(name: "retract", namespace: XMPPNamespaces.messageRetract, attributes: ["id": originalID])
        let message = stanza(messageType, from: from, id: id, elements: [retract] + besides)
        return .messageRetracted(originalID: originalID, from: from, messageType: messageType, message: message, roomAuthor: roomAuthor)
    }

    static func moderation(
        originalID: String, moderator: String, room: BareJID, reason: String? = nil, besides: [XMLElement] = []
    ) -> XMPPEvent {
        var retract = XMLElement(name: "retract", namespace: XMPPNamespaces.messageRetract, attributes: ["id": originalID])
        retract.addChild(XMLElement(name: "moderated", namespace: XMPPNamespaces.messageModerate, attributes: ["by": moderator]))
        if let reason { retract.setChildText(named: "reason", to: reason) }
        let message = stanza(.groupchat, from: .bare(room), id: nil, elements: [retract] + besides)
        return .messageModerated(originalID: originalID, moderator: moderator, room: room, reason: reason, message: message)
    }

    private static func stanza(
        _ type: XMPPMessage.MessageType, from: JID, id: String?, body: String? = nil, elements: [XMLElement]
    ) -> XMPPMessage {
        var message = XMPPMessage(type: type, id: id)
        message.from = from
        message.body = body
        for element in elements {
            message.element.addChild(element)
        }
        return message
    }
}
