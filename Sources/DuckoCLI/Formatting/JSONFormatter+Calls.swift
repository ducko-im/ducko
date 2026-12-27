import DuckoCore
import Foundation

extension JSONFormatter {
    func formatCall(_ call: Call) -> String {
        encode([
            "type": "call",
            "call_id": call.callID,
            "direction": call.direction == .outgoing ? "outgoing" : "incoming",
            call.direction == .outgoing ? "to" : "from": call.peerJIDString,
            "media": callMediaNames(call.media),
            "state": CallProgress(call).rawValue,
            "account": call.accountID.uuidString,
            "timestamp": formatTimestamp(call.startedAt)
        ])
    }

    func formatCallNotice(_ notice: CallNotice, account: String) -> String {
        var dict: [String: String] = [
            "call_id": notice.message.id,
            "direction": notice.isOutgoing ? "outgoing" : "incoming",
            notice.isOutgoing ? "to" : "from": notice.peer.description,
            "account": account,
            "timestamp": formatTimestamp(notice.sentAt)
        ]
        switch notice.message.action {
        case let .propose(media):
            dict["type"] = "call_proposed"
            dict["media"] = callMediaNames(media)
        case .ringing: dict["type"] = "call_ringing"
        case .proceed: dict["type"] = "call_answered"
        case .reject: dict["type"] = "call_declined"
        case .retract: dict["type"] = "call_cancelled"
        case .finish: dict["type"] = "call_ended"
        }
        if notice.isCarbon { dict["carbon"] = "true" }
        if notice.message.action.isTieBreak { dict["tie_break"] = "true" }
        dict["reason"] = notice.reason?.condition.rawValue
        dict["reason_text"] = notice.reason?.text
        return encode(dict)
    }
}

/// A stored message that stands for a call: its fields, and what is known of the call in a `call` object.
struct CallMessageOutput: Encodable {
    let fields: [String: String]
    let call: CallRecord

    private enum CodingKeys: String, CodingKey {
        case call
    }

    func encode(to encoder: any Encoder) throws {
        try fields.encode(to: encoder)
        var details = ["call_id": call.callID, "media": callMediaNames(call.media)]
        details["outcome"] = call.outcome?.rawValue.replacing("-", with: "_")
        details["length"] = call.length.map(String.init)
        details["problem"] = call.problem?.text
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(details, forKey: .call)
    }
}
