import Foundation
import Testing
@testable import DuckoCore

struct TimelineItemTests {
    private let start = Date(timeIntervalSince1970: 1_772_280_000)

    /// A message sent `offset` seconds after `start`.
    private func makeMessage(at offset: TimeInterval) -> ChatMessage {
        ChatMessage(
            id: UUID(), conversationID: UUID(), fromJID: "alice@example.com", body: "hi",
            timestamp: start.addingTimeInterval(offset), isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
        )
    }

    /// A note stamped `offset` seconds after `start`.
    private func makeNote(_ kind: TimelineNote.Kind, at offset: TimeInterval) -> TimelineNote {
        TimelineNote(conversationID: UUID(), timestamp: start.addingTimeInterval(offset), kind: kind)
    }

    @Test(arguments: [TimelineNote.Kind.plaintextRequested, .sessionsReset, .incomingFileFailed])
    func `notes are merged among the messages by time, a note following a message of the same moment`(kind: TimelineNote.Kind) {
        let first = makeMessage(at: 0)
        let second = makeMessage(at: 10)
        let sameMoment = makeNote(kind, at: 0)
        let last = makeNote(kind, at: 20)

        let items = TimelineItem.merged(messages: [first, second], notes: [last, sameMoment])

        #expect(items.map(\.id) == [first.id, sameMoment.id, second.id, last.id])
    }

    @Test(arguments: [TimelineNote.Kind.encryptionEnabledByContact, .encryptionResumedByContact])
    func `a note about what a contact's message did to encryption goes above the first message of its second`(kind: TimelineNote.Kind) {
        let before = makeMessage(at: -1)
        let first = makeMessage(at: 0.2)
        let second = makeMessage(at: 0.7)
        let note = makeNote(kind, at: 0.7)
        let following = makeNote(.sessionsReset, at: 0.7)

        let items = TimelineItem.merged(messages: [before, first, second], notes: [note, following])

        #expect(items.map(\.id) == [before.id, note.id, first.id, second.id, following.id])
    }

    @Test func `two notes that lead the same message both go above it, oldest first`() {
        let message = makeMessage(at: 0.9)
        let earlier = makeNote(.encryptionResumedByContact, at: 0.1)
        let later = makeNote(.encryptionEnabledByContact, at: 0.5)

        let items = TimelineItem.merged(messages: [message], notes: [later, earlier])

        #expect(items.map(\.id) == [earlier.id, later.id, message.id])
    }

    @Test func `a note whose message is not among the messages goes by its time`() {
        let first = makeMessage(at: 0)
        let second = makeMessage(at: 10)
        let note = makeNote(.encryptionEnabledByContact, at: 5)

        let items = TimelineItem.merged(messages: [first, second], notes: [note])

        #expect(items.map(\.id) == [first.id, note.id, second.id])
    }

    @Test(arguments: [TimelineNote.Kind.sessionsReset, .encryptionEnabledByContact])
    func `a note leaves the messages in the order they came in`(kind: TimelineNote.Kind) {
        // A message that arrived late follows a newer one, as it does in a day's transcript.
        let newer = makeMessage(at: 10)
        let late = makeMessage(at: 0)
        let note = makeNote(kind, at: 20)

        let items = TimelineItem.merged(messages: [newer, late], notes: [note])

        #expect(items.map(\.id) == [newer.id, late.id, note.id])
    }
}
