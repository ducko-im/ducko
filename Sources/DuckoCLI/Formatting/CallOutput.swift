import DuckoCore
import DuckoXMPP
import Foundation

/// A message about a call as it arrived, for the formatters. The CLI takes no part in calls, so each one tells what
/// happened on another device.
struct CallNotice {
    let message: CallMessage
    /// The other side of the call, whoever sent the message.
    let peer: BareJID
    /// Whether another of the user's devices sent it.
    let isOutgoing: Bool
    let isCarbon: Bool
    let sentAt: Date

    /// Nil when `message`, which came in live, is not about a call.
    init?(_ message: XMPPMessage) {
        self.init(message, peer: message.from, isOutgoing: false, isCarbon: false, sentAt: sentTime(of: message))
    }

    /// Nil when `forwarded` is not about a call.
    init?(carbon forwarded: ForwardedMessage, isOutgoing: Bool) {
        let message = forwarded.message
        self.init(message, peer: isOutgoing ? message.to : message.from, isOutgoing: isOutgoing, isCarbon: true, sentAt: forwarded.sentTime)
    }

    private init?(_ message: XMPPMessage, peer: JID?, isOutgoing: Bool, isCarbon: Bool, sentAt: Date) {
        guard let peer, let callMessage = CallMessage(message) else { return nil }
        self.message = callMessage
        self.peer = peer.bareJID
        self.isOutgoing = isOutgoing
        self.isCarbon = isCarbon
        self.sentAt = sentAt
    }

    /// What happened, as the human-readable formatters print it after the time and the peer's address.
    var text: String {
        let hint = if case .propose = message.action, !isOutgoing { " — /decline-call to decline" } else { "" }
        return event + reasonSuffix(reason?.text) + idSuffix(message.id) + hint + (isCarbon ? " [carbon]" : "")
    }

    private var event: String {
        switch message.action {
        case let .propose(media):
            let kind = media.contains(.video) ? "video" : "audio"
            return isOutgoing ? "Calling from another device (\(kind))" : "Incoming \(kind) call"
        case .ringing: return isOutgoing ? "Ringing on another device" : "Ringing"
        case .proceed: return isOutgoing ? "Answered on another device" : "Answered"
        case let .reject(reason, isTieBreak):
            if let superseded = superseded(reason, isTieBreak: isTieBreak) { return superseded }
            let isBusy = reason?.condition == .busy
            return (isBusy ? "Busy" : "Declined") + (isOutgoing ? " on another device" : "")
        case let .retract(reason, isTieBreak):
            return superseded(reason, isTieBreak: isTieBreak) ?? (isOutgoing ? "Cancelled on another device" : "Stopped calling")
        case .finish: return isOutgoing ? "Call ended on another device" : "Call ended"
        }
    }

    /// Why a proposal gave way to another one, which nobody declined or cancelled.
    private func superseded(_ reason: CallEndReason?, isTieBreak: Bool) -> String? {
        if isTieBreak { return "Merged with the call the other way" }
        return reason?.condition == .expired ? "Replaced by a newer call" : nil
    }

    var reason: CallEndReason? {
        switch message.action {
        case .propose, .ringing, .proceed: nil
        case let .reject(reason, _), let .retract(reason, _), let .finish(reason): reason
        }
    }
}

/// The media of a call, as JSON lists it.
func callMediaNames(_ media: [some RawRepresentable<String>]) -> String {
    media.map(\.rawValue).joined(separator: ",")
}

/// An open call as `/calls` lists it in the human-readable formats, after its time and the peer's address.
func openCallText(_ call: Call) -> String {
    let state = switch CallProgress(call) {
    case .waiting: "waiting for an answer"
    case .unanswered: "not answered in time"
    case .answered: "answered"
    }
    return "\(call.title), \(state)\(idSuffix(call.callID))"
}

/// How far an open call got, which JSON reports as `state`.
enum CallProgress: String {
    case waiting, unanswered, answered

    init(_ call: Call) {
        switch call.phase {
        case .proposing, .peerRinging, .ringingHere, .quiet, .placedElsewhere: self = .waiting
        case .undecided: self = .unanswered
        case .connecting, .live: self = .answered
        }
    }
}
