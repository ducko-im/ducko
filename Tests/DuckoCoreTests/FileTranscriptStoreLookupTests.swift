import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore

/// Looking up messages by an ID that few or none of the date files hold.
struct FileTranscriptStoreLookupTests {
    private let conversationID = UUID()
    private static let firstDay = Date(timeIntervalSince1970: 1_772_359_200)

    private func message(_ stanzaID: String, serverID: String? = nil, day: Int = 0) -> ChatMessage {
        ChatMessage(
            id: UUID(), conversationID: conversationID, stanzaID: stanzaID, serverID: serverID, fromJID: "alice@example.com", body: "hello",
            timestamp: Self.firstDay.addingTimeInterval(Double(day) * 86400), isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
        )
    }

    /// An archive sync looks up every new message, which the whole history holds nowhere.
    @Test func `looking for an ID that is stored nowhere reads each day's file once`() async throws {
        try await withTemporaryDirectory { dir in
            let store = FileTranscriptStore(baseDirectory: dir)
            for day in 0 ..< 3 {
                try await store.appendMessage(message("m\(day)", serverID: "S\(day)", day: day))
            }
            #expect(try await store.findMessage(serverID: "nowhere", conversationID: conversationID) == nil)
            // A file that cannot be read makes a look-up that reads it throw.
            let folder = dir.appendingPathComponent(conversationID.uuidString)
            for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
            }

            #expect(try await store.findMessage(serverID: "elsewhere", conversationID: conversationID) == nil)
            #expect(try await store.findMessages(stanzaID: "elsewhere", conversationID: conversationID).isEmpty)
            #expect(try await !store.messageExists(stanzaID: "elsewhere", fromJID: "alice@example.com", as: nil, conversationID: conversationID))
            await #expect(throws: (any Error).self) { try await store.findMessages(stanzaID: "m1", conversationID: conversationID) }
        }
    }

    /// The second look-up skips the files known not to hold the ID.
    @Test func `a message with an origin-id is found by it after a relaunch, though not as its message id`() async throws {
        try await withTemporaryDirectory { dir in
            var own = message("m1")
            own.originID = "o1"
            try await FileTranscriptStore(baseDirectory: dir).appendMessage(own)
            let store = FileTranscriptStore(baseDirectory: dir)

            for _ in 0 ..< 2 {
                for id in ["o1", "m1"] {
                    #expect(try await store.findMessages(stanzaOrOriginID: id, conversationID: conversationID).map(\.id) == [own.id])
                }
            }
            #expect(try await store.findMessages(stanzaID: "o1", conversationID: conversationID).isEmpty)
        }
    }

    /// The app and a `ducko` command write the same files.
    @Test func `an ID another process stored since the last look-up is found`() async throws {
        try await withTemporaryDirectory { dir in
            let store = FileTranscriptStore(baseDirectory: dir)
            let other = FileTranscriptStore(baseDirectory: dir)
            let own = message("m1")
            try await store.appendMessage(own)
            #expect(try await store.findMessage(serverID: "S1", conversationID: conversationID) == nil)
            #expect(try await store.findMessages(stanzaID: "m2", conversationID: conversationID).isEmpty)

            try await other.appendAmendment(
                TranscriptAmendment(action: .serverIDAssigned, targetMessageID: own.id, serverID: "S1"), conversationID: conversationID
            )
            try await other.appendMessage(message("m2", day: 1))

            #expect(try await store.findMessage(serverID: "S1", conversationID: conversationID)?.id == own.id)
            #expect(try await store.findMessages(stanzaID: "m2", conversationID: conversationID).count == 1)
        }
    }
}
