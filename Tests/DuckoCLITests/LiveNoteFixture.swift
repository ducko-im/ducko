import DuckoCore
import DuckoXMPP
import Foundation

/// The notes about encryption a REPL prints as they are stored, in each kind of chat they can stand in.
enum LiveNoteFixture: CaseIterable {
    case enabled, requested, resumed, requestedInRoom, requestedInPrivateChat

    static let accountID = UUID()

    var note: TimelineNote {
        let kind: TimelineNote.Kind = switch self {
        case .enabled: .encryptionEnabledByContact
        case .resumed: .encryptionResumedByContact
        case .requested, .requestedInRoom, .requestedInPrivateChat: .plaintextRequested
        }
        return TimelineNote(
            conversationID: UUID(), timestamp: Date(timeIntervalSince1970: 1_772_280_000), kind: kind,
            subject: conversation.isDirectChat ? nil : "carol", detail: kind == .plaintextRequested ? "No OMEMO here" : nil
        )
    }

    var conversation: Conversation {
        let isDirectChat = switch self {
        case .enabled, .requested, .resumed: true
        case .requestedInRoom, .requestedInPrivateChat: false
        }
        return Conversation(
            id: UUID(), accountID: Self.accountID,
            jid: isDirectChat ? BareJID(localPart: "bob", domainPart: "example.com")! : BareJID(localPart: "room", domainPart: "conference.example.com")!,
            type: self == .requestedInRoom ? .groupchat : .chat, isMuted: false, unreadCount: 0,
            occupantNickname: self == .requestedInPrivateChat ? "carol" : nil, createdAt: Date()
        )
    }

    /// The line the human-readable formats print, without its color.
    var line: String {
        let text = switch self {
        case .enabled: "Encryption enabled because bob@example.com sent an encrypted message"
        case .requested: "bob@example.com asked for unencrypted messages (No OMEMO here)"
        case .resumed: "bob@example.com sent an encrypted message again. Encryption stays off until you switch it on"
        case .requestedInRoom: "room@conference.example.com/carol asked for unencrypted messages (No OMEMO here)"
        case .requestedInPrivateChat: "[PM] room@conference.example.com/carol asked for unencrypted messages (No OMEMO here)"
        }
        return "[2026-02-28T12:00:00.000Z] -- \(text)"
    }

    var json: [String: String] {
        let named = switch self {
        case .enabled:
            ["kind": "encryption_enabled_by_contact", "text": "Encryption enabled because bob@example.com sent an encrypted message", "from": "bob@example.com"]
        case .requested:
            [
                "kind": "plaintext_requested", "text": "bob@example.com asked for unencrypted messages (No OMEMO here)",
                "detail": "No OMEMO here", "from": "bob@example.com"
            ]
        case .resumed:
            [
                "kind": "encryption_resumed_by_contact",
                "text": "bob@example.com sent an encrypted message again. Encryption stays off until you switch it on", "from": "bob@example.com"
            ]
        case .requestedInRoom, .requestedInPrivateChat:
            [
                "kind": "plaintext_requested", "text": "carol asked for unencrypted messages (No OMEMO here)", "subject": "carol",
                "detail": "No OMEMO here", "room": "room@conference.example.com", "nickname": "carol"
            ]
        }
        return named.merging(["type": "note", "timestamp": "2026-02-28T12:00:00Z", "account": Self.accountID.uuidString]) { $1 }
    }
}
