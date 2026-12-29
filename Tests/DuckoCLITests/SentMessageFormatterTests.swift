import DuckoCore
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCLI

/// How each format says how far a sent message came, and warns about one that may not have been sent.
struct SentMessageFormatterTests {
    /// What is known of a message, and how a history row marks it.
    struct Row: CustomTestStringConvertible {
        let testDescription: String
        var isOutgoing = true
        var isAcknowledged = false
        var isDelivered = false
        var isDisplayed = false
        var live: ChatService.LiveSendState?
        var plain = ""
        var ansi = ""
        var json: [String: String] = [:]
    }

    private static let rows = [
        Row(testDescription: "on its way", live: .sending),
        Row(testDescription: "lost", plain: " [unconfirmed]", ansi: " \u{001B}[33m[unconfirmed]\u{001B}[0m", json: ["unconfirmed": "true"]),
        Row(testDescription: "acknowledged ahead of its stored proof", live: .sent, plain: " [sent]", ansi: " \u{001B}[2m[sent]\u{001B}[0m", json: ["sent": "true"]),
        Row(testDescription: "sent", isAcknowledged: true, plain: " [sent]", ansi: " \u{001B}[2m[sent]\u{001B}[0m", json: ["sent": "true"]),
        Row(
            testDescription: "delivered before its acknowledgement", isDelivered: true, live: .sending,
            plain: " [delivered]", ansi: " \u{001B}[32m✓\u{001B}[0m", json: ["sent": "true", "delivered": "true"]
        ),
        Row(
            testDescription: "read", isAcknowledged: true, isDelivered: true, isDisplayed: true, live: .sent,
            plain: " [read]", ansi: " \u{001B}[32m✓✓\u{001B}[0m", json: ["sent": "true", "delivered": "true", "read": "true"]
        ),
        Row(testDescription: "received", isOutgoing: false)
    ]

    @Test(arguments: rows)
    func `a history row says how far a sent message came`(row: Row) throws {
        let message = ChatMessage(
            id: UUID(), conversationID: UUID(), fromJID: "bob@example.com", body: "hi", timestamp: Date(), isOutgoing: row.isOutgoing,
            awaitsAcknowledgement: row.isOutgoing, isAcknowledged: row.isAcknowledged, isDelivered: row.isDelivered, isDisplayed: row.isDisplayed,
            isEdited: false, type: "chat"
        )

        #expect(PlainFormatter().formatMessage(message, liveSendState: row.live).hasSuffix(" bob@example.com: hi\(row.plain)"))
        #expect(ANSIFormatter().formatMessage(message, liveSendState: row.live).hasSuffix(" bob@example.com: hi\u{001B}[0m\(row.ansi)"))
        let record = try #require(try jsonRecords(JSONFormatter().formatMessage(message, liveSendState: row.live)).first)
        #expect(record.filter { ["sent", "unconfirmed", "delivered", "read"].contains($0.key) } == row.json)
    }

    /// The terminal keeps a shared file's link, which is the only way to reach the file from there.
    @Test func `a shared file's link is printed once, on the sender line and in the warning`() throws {
        let link = "https://upload.example.com/x7/photo.png"
        let accountID = UUID()
        let conversation = try Conversation(
            id: UUID(), accountID: accountID, jid: #require(BareJID.parse("bob@example.com")), type: .chat, isMuted: false, unreadCount: 0,
            createdAt: Date()
        )
        let message = ChatMessage(
            id: UUID(), conversationID: conversation.id, stanzaID: "m1", fromJID: "bob@example.com", body: link, timestamp: Date(),
            isOutgoing: true, isDelivered: false, isEdited: false, type: "chat", attachments: [Attachment(id: UUID(), url: link)]
        )
        for formatter in [PlainFormatter(), ANSIFormatter()] as [any CLIFormatter] {
            for output in [
                formatter.formatMessage(message, accountJID: nil, liveSendState: nil),
                formatter.formatUnconfirmedSend(message, in: conversation, accountID: accountID)
            ] {
                #expect(output.components(separatedBy: link).count == 2)
                #expect(!output.contains("\n"))
            }
        }
    }

    enum Chat: CaseIterable {
        case contact, room, privateChat
    }

    /// The text goes out on one line in the human-readable formats, so it cannot start what reads as another line.
    @Test(arguments: Chat.allCases)
    func `the warning about an unconfirmed message names its chat and text in every format`(chat: Chat) throws {
        let accountID = UUID()
        let jid = try #require(BareJID.parse(chat == .contact ? "bob@example.com" : "room@conference.example.com"))
        let conversation = Conversation(
            id: UUID(), accountID: accountID, jid: jid, type: chat == .room ? .groupchat : .chat, isMuted: false, unreadCount: 0,
            occupantNickname: chat == .privateChat ? "carol" : nil, createdAt: Date()
        )
        let message = ChatMessage(
            id: UUID(), conversationID: conversation.id, stanzaID: "m1", fromJID: "alice@example.com", body: "see you\nat eight", timestamp: Date(),
            isOutgoing: true, awaitsAcknowledgement: true, isDelivered: false, isEdited: false, type: conversation.type.rawValue
        )
        let address = chat == .privateChat ? "\(jid)/carol" : "\(jid)"
        let line = "This message may not have been sent to \(address): see you at eight"
        let named: [String: String] = switch chat {
        case .contact: ["to": address]
        case .room: ["room": address]
        case .privateChat: ["room": jid.description, "nickname": "carol"]
        }

        #expect(PlainFormatter().formatUnconfirmedSend(message, in: conversation, accountID: accountID) == line)
        #expect(ANSIFormatter().formatUnconfirmedSend(message, in: conversation, accountID: accountID) == "\u{001B}[33m⚠ \(line)\u{001B}[0m")
        let json = JSONFormatter().formatUnconfirmedSend(message, in: conversation, accountID: accountID)
        expectSnakeCaseKeys(json)
        #expect(try jsonRecords(json) == [[
            "type": "send_unconfirmed", "message_id": "m1", "body": "see you\nat eight", "notice": "This message may not have been sent",
            "account": accountID.uuidString
        ].merging(named) { $1 }])
    }
}
