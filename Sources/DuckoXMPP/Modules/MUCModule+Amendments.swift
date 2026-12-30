import Logging

private let log = Logger(label: "im.ducko.xmpp.muc")

/// What a room message changes about an earlier one: a correction, retraction, moderation or reaction.
extension MUCModule {
    /// Handles a room's correction, retraction, moderation or reaction. Returns whether `message` was one.
    func handleAmendment(_ message: XMPPMessage, from: JID, roomJID: BareJID) -> Bool {
        // XEP-0424/0425: Message retraction or moderation
        if let retract = message.element.child(named: "retract", namespace: XMPPNamespaces.messageRetract) {
            handleRetraction(retract: retract, in: message, from: from, roomJID: roomJID)
            return true
        }

        // XEP-0308: Message correction in groupchat
        if let replace = message.element.child(named: "replace", namespace: XMPPNamespaces.messageCorrect),
           let originalID = replace.attribute("id"),
           let newBody = message.body {
            recordActivity(in: roomJID)?.emitEvent(.messageCorrected(
                originalID: originalID, newBody: newBody, replyFallbackRange: message.replyFallbackRange(in: newBody), from: from, messageType: .groupchat,
                message: message, roomAuthor: roomAuthor(of: message, in: roomJID)
            ))
            return true
        }

        // XEP-0444: Message reactions in groupchat
        if let reactions = message.reactions {
            let context = recordActivity(in: roomJID)
            if let targetID = reactions.targetID {
                context?.emitEvent(.messageReacted(
                    targetID: targetID, emojis: reactions.emojis, message: message, roomAuthor: roomAuthor(of: message, in: roomJID)
                ))
            }
            return true
        }

        return false
    }

    private func handleRetraction(retract: XMLElement, in message: XMPPMessage, from: JID, roomJID: BareJID) {
        let context = state.withLock { $0.context }
        if let moderated = retract.child(named: "moderated", namespace: XMPPNamespaces.messageModerate),
           let originalID = retract.attribute("id") {
            // XEP-0425: moderation messages come from bare room JID only
            guard case .bare = from else {
                log.warning("Rejected moderation from a non-bare JID")
                log.debug("The rejected moderation came from \(from)")
                return
            }
            let moderator = moderated.attribute("by") ?? from.description
            let reason = retract.child(named: "reason")?.textContent
            context?.emitEvent(.messageModerated(originalID: originalID, moderator: moderator, room: roomJID, reason: reason, message: message))
        } else if let originalID = retract.attribute("id") {
            context?.emitEvent(.messageRetracted(
                originalID: originalID, from: from, messageType: .groupchat, message: message, roomAuthor: roomAuthor(of: message, in: roomJID)
            ))
        }
    }
}
