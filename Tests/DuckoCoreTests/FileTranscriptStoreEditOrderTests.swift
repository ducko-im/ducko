import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore

struct FileTranscriptStoreEditOrderTests {
    @Test(arguments: [false, true])
    func `A correction older than the one applied already does not overwrite it`(coldRead: Bool) async throws {
        try await withTemporaryDirectory { dir in
            let store = FileTranscriptStore(baseDirectory: dir)
            let conversationID = UUID()
            let sentAt = Date(timeIntervalSince1970: 1_772_272_800)
            let message = ChatMessage(
                id: UUID(), conversationID: conversationID, stanzaID: "s1", fromJID: "alice@example.com", body: "original",
                timestamp: sentAt, isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
            )
            try await store.appendMessage(message)

            for (minutes, body) in [(10.0, "newer"), (5.0, "older")] {
                try await store.appendAmendment(
                    TranscriptAmendment(action: .edit, targetMessageID: message.id, timestamp: sentAt.addingTimeInterval(minutes * 60), body: body),
                    conversationID: conversationID
                )
            }

            let reader = coldRead ? FileTranscriptStore(baseDirectory: dir) : store
            let stored = try #require(try await reader.fetchMessages(for: conversationID, before: nil, limit: 50).first)
            #expect(stored.body == "newer")
            #expect(stored.editedAt == sentAt.addingTimeInterval(600))
        }
    }

    /// The test store stands in for the file store, so the two apply an edit alike.
    @Test(arguments: [false, true])
    func `An edit replaces the HTML along with the body, and one without a body changes nothing`(isMock: Bool) async throws {
        try await withTemporaryDirectory { dir in
            let store: any TranscriptStore = isMock ? MockTranscriptStore() : FileTranscriptStore(baseDirectory: dir)
            let conversationID = UUID()
            let message = ChatMessage(
                id: UUID(), conversationID: conversationID, stanzaID: "s1", fromJID: "alice@example.com", body: "*old*",
                htmlBody: "<strong>old</strong>", timestamp: Date(timeIntervalSince1970: 1_772_272_800), isOutgoing: false, isDelivered: false,
                isEdited: false, type: "chat"
            )
            try await store.appendMessage(message)

            try await store.appendAmendment(TranscriptAmendment(action: .edit, targetMessageID: message.id, timestamp: message.timestamp), conversationID: conversationID)
            let unchanged = try #require(try await store.fetchMessages(for: conversationID, before: nil, limit: 50).first)
            try await store.appendAmendment(
                TranscriptAmendment(action: .edit, targetMessageID: message.id, timestamp: message.timestamp, body: "plain"), conversationID: conversationID
            )
            let edited = try #require(try await store.fetchMessages(for: conversationID, before: nil, limit: 50).first)

            #expect(!unchanged.isEdited)
            #expect(unchanged.htmlBody == "<strong>old</strong>")
            #expect(edited.body == "plain")
            #expect(edited.htmlBody == nil)
        }
    }

    /// The retraction and the edit are appended as an earlier version could have, without looking at the message.
    @Test func `a reopened store keeps a retracted message without text and an encrypted edit's mark`() async throws {
        try await withTemporaryDirectory { dir in
            let store = FileTranscriptStore(baseDirectory: dir)
            let conversationID = UUID()
            let messages = ["retracted", "encrypted", "plain"].map {
                ChatMessage(
                    id: UUID(), conversationID: conversationID, stanzaID: $0, fromJID: "alice@example.com", body: "original",
                    timestamp: Date(timeIntervalSince1970: 1_772_272_800), isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
                )
            }
            for message in messages {
                try await store.appendMessage(message)
            }
            func append(_ action: TranscriptAmendment.Action, to index: Int, isEncrypted: Bool? = nil) async throws {
                try await store.appendAmendment(
                    TranscriptAmendment(action: action, targetMessageID: messages[index].id, body: "new", htmlBody: "<b>new</b>", isEncrypted: isEncrypted),
                    conversationID: conversationID
                )
            }
            try await append(.retract, to: 0)
            try await append(.edit, to: 0)
            try await append(.edit, to: 1, isEncrypted: true)
            try await append(.edit, to: 2)

            let reader = FileTranscriptStore(baseDirectory: dir)
            var stored: [ChatMessage] = []
            for message in messages {
                try await stored.append(#require(reader.findMessage(id: message.id, conversationID: conversationID)))
            }
            #expect(stored.map(\.body) == ["", "new", "new"])
            #expect(stored[0].htmlBody == nil)
            #expect(stored.map(\.isEncrypted) == [false, true, false])
        }
    }
}
