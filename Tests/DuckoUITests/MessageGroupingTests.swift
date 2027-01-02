import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoUI

struct MessageGroupingTests {
    private func makeMessage(
        id: UUID = UUID(),
        fromJID: String = "alice@example.com",
        isOutgoing: Bool = false,
        timestamp: Date = Date()
    ) -> ChatMessage {
        ChatMessage(
            id: id,
            conversationID: UUID(),
            fromJID: fromJID,
            body: "test",
            timestamp: timestamp,
            isOutgoing: isOutgoing,
            isDelivered: false,
            isEdited: false,
            type: "chat"
        )
    }

    @Test func `empty array`() {
        let positions = computeMessagePositions([])
        #expect(positions.isEmpty)
    }

    @Test func `single message`() throws {
        let msg = makeMessage()
        let positions = computeMessagePositions([.message(msg)])

        let pos = try #require(positions[msg.id])
        #expect(pos.isFirstInGroup)
        #expect(pos.isLastInGroup)
    }

    @Test func `same sender within grouping interval`() throws {
        let now = Date()
        let msg1 = makeMessage(timestamp: now)
        let msg2 = makeMessage(timestamp: now.addingTimeInterval(30))
        let msg3 = makeMessage(timestamp: now.addingTimeInterval(60))

        let positions = computeMessagePositions([.message(msg1), .message(msg2), .message(msg3)])

        let pos1 = try #require(positions[msg1.id])
        #expect(pos1.isFirstInGroup)
        #expect(!pos1.isLastInGroup)

        let pos2 = try #require(positions[msg2.id])
        #expect(!pos2.isFirstInGroup)
        #expect(!pos2.isLastInGroup)

        let pos3 = try #require(positions[msg3.id])
        #expect(!pos3.isFirstInGroup)
        #expect(pos3.isLastInGroup)
    }

    @Test func `same sender over grouping interval`() throws {
        let now = Date()
        let msg1 = makeMessage(timestamp: now)
        let msg2 = makeMessage(timestamp: now.addingTimeInterval(150))

        let positions = computeMessagePositions([.message(msg1), .message(msg2)])

        let pos1 = try #require(positions[msg1.id])
        #expect(pos1.isFirstInGroup)
        #expect(pos1.isLastInGroup)

        let pos2 = try #require(positions[msg2.id])
        #expect(pos2.isFirstInGroup)
        #expect(pos2.isLastInGroup)
    }

    @Test func `alternating senders`() throws {
        let now = Date()
        let msg1 = makeMessage(fromJID: "alice@example.com", timestamp: now)
        let msg2 = makeMessage(fromJID: "bob@example.com", timestamp: now.addingTimeInterval(10))
        let msg3 = makeMessage(fromJID: "alice@example.com", timestamp: now.addingTimeInterval(20))

        let positions = computeMessagePositions([.message(msg1), .message(msg2), .message(msg3)])

        for msg in [msg1, msg2, msg3] {
            let pos = try #require(positions[msg.id])
            #expect(pos.isFirstInGroup)
            #expect(pos.isLastInGroup)
        }
    }

    @Test func `a note between two messages splits their group`() throws {
        let now = Date()
        let msg1 = makeMessage(timestamp: now)
        let msg2 = makeMessage(timestamp: now.addingTimeInterval(10))
        let note = TimelineNote(conversationID: UUID(), timestamp: now.addingTimeInterval(5), kind: .encryptionEnabledByContact)

        let positions = computeMessagePositions([.message(msg1), .note(note), .message(msg2)])

        #expect(try #require(positions[msg1.id]).isLastInGroup)
        #expect(try #require(positions[msg2.id]).isFirstInGroup)
        #expect(positions[note.id] == nil)
    }

    @Test func `outgoing incoming groups separately`() throws {
        let now = Date()
        let msg1 = makeMessage(fromJID: "me@example.com", isOutgoing: true, timestamp: now)
        let msg2 = makeMessage(fromJID: "me@example.com", isOutgoing: false, timestamp: now.addingTimeInterval(10))

        let positions = computeMessagePositions([.message(msg1), .message(msg2)])

        let pos1 = try #require(positions[msg1.id])
        #expect(pos1.isFirstInGroup)
        #expect(pos1.isLastInGroup)

        let pos2 = try #require(positions[msg2.id])
        #expect(pos2.isFirstInGroup)
        #expect(pos2.isLastInGroup)
    }

    // MARK: - Files drawn as one bubble

    private func file(
        fromJID: String = "alice@example.com", occupantID: String? = nil, isOutgoing: Bool = false, at timestamp: Date,
        mimeType: String = "image/png", reactions: [MessageReaction] = [], configure: (inout ChatMessage) -> Void = { _ in }
    ) -> ChatMessage {
        var message = ChatMessage(
            id: UUID(), conversationID: UUID(), fromJID: fromJID,
            roomSender: occupantID.map { RoomSenderIdentity(occupantID: $0) },
            body: "", timestamp: timestamp, isOutgoing: isOutgoing, isDelivered: false, isEdited: false, type: "groupchat",
            attachments: [Attachment(id: UUID(), url: "https://upload.example.com/a", mimeType: mimeType)], reactions: reactions
        )
        configure(&message)
        return message
    }

    private func positions(_ messages: [ChatMessage]) -> [MessagePosition?] {
        let positions = computeFileGroupPositions(messages.map { .message($0) })
        return messages.map { positions[$0.id] }
    }

    private let first = MessagePosition(isFirstInGroup: true, isLastInGroup: false)
    private let middle = MessagePosition(isFirstInGroup: false, isLastInGroup: false)
    private let last = MessagePosition(isFirstInGroup: false, isLastInGroup: true)
    /// Midday, so that a run never crosses midnight in any time zone.
    private let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_700_000_000))!

    @Test func `consecutive files from one sender within the window form one run`() {
        let files = (0 ..< 3).map { file(at: noon.addingTimeInterval(TimeInterval($0 * 60))) }

        #expect(positions(files) == [first, middle, last])
    }

    @Test(arguments: [(120.0, true), (120.001, false)])
    func `the window holds up to its last second`(gap: TimeInterval, groups: Bool) {
        let files = [file(at: noon), file(at: noon.addingTimeInterval(gap))]

        #expect(positions(files) == (groups ? [first, last] : [nil, nil]))
    }

    @Test(arguments: ["text", "reply", "edited", "retracted", "sender"])
    func `text, a reply, an edit, a retraction or another sender ends a run`(breaker: String) {
        let middleFile = file(fromJID: breaker == "sender" ? "bob@example.com" : "alice@example.com", at: noon.addingTimeInterval(10)) { message in
            switch breaker {
            case "text": message.body = "Look"
            case "reply": message.replyToID = "m1"
            case "edited": message.isEdited = true
            case "retracted": message.isRetracted = true
            default: break
            }
        }

        #expect(positions([file(at: noon), middleFile, file(at: noon.addingTimeInterval(20))]) == [nil, nil, nil])
    }

    struct ReactedFile {
        let mimeType: String
        let emojis: [String]
        let staysInRun: Bool
    }

    /// A document's reactions hang over its bubble's edge, which a run has only once, and an image shows them on itself. A
    /// reaction that was removed is kept without an emoji.
    @Test(arguments: [
        ReactedFile(mimeType: "application/pdf", emojis: ["👍"], staysInRun: false),
        ReactedFile(mimeType: "image/png", emojis: ["👍"], staysInRun: true),
        ReactedFile(mimeType: "application/pdf", emojis: [], staysInRun: true)
    ])
    func `a document with a reaction ends a run, and an image with one does not`(reactedFile: ReactedFile) {
        let reaction = MessageReaction(reactor: Reactor(isOwn: true, address: "me@example.com"), emojis: reactedFile.emojis, timestamp: noon)
        let reacted = file(at: noon.addingTimeInterval(10), mimeType: reactedFile.mimeType, reactions: [reaction])

        #expect(positions([file(at: noon), reacted, file(at: noon.addingTimeInterval(20))]) == (reactedFile.staysInRun ? [first, middle, last] : [nil, nil, nil]))
    }

    @Test func `a new day ends a run`() throws {
        let lateEvening = try #require(Calendar.current.date(bySettingHour: 23, minute: 59, second: 30, of: noon))

        #expect(positions([file(at: lateEvening), file(at: lateEvening.addingTimeInterval(60))]) == [nil, nil])
    }

    @Test func `two occupants sharing a nickname stay apart`() {
        #expect(positions([file(occupantID: "a", at: noon), file(occupantID: "b", at: noon.addingTimeInterval(10))]) == [nil, nil])
    }

    /// Occupants A and B never share a run, whatever stands between them.
    @Test(arguments: [
        ["a", nil, "b"], [nil, "a", "b"], ["a", "b", nil]
    ] as [[String?]])
    func `a run keeps the first occupant id it meets`(occupantIDs: [String?]) {
        let files = occupantIDs.enumerated().map { offset, id in file(occupantID: id, at: noon.addingTimeInterval(TimeInterval(offset * 10))) }
        let expected: [MessagePosition?] = occupantIDs[0] != nil && occupantIDs[1] == "b" ? [nil, first, last] : [first, last, nil]

        #expect(positions(files) == expected)
    }

    @Test func `a sender identity without an occupant id leaves the run to the first occupant id`() {
        let files = [
            file(at: noon) { $0.roomSender = RoomSenderIdentity(presenceSession: "s1") },
            file(occupantID: "a", at: noon.addingTimeInterval(10)),
            file(occupantID: "b", at: noon.addingTimeInterval(20))
        ]

        #expect(positions(files) == [first, last, nil])
    }

    /// A run shows one set of marks, so a file from a device the user has not trusted never hides among trusted ones.
    @Test func `files whose encryption marks differ stay apart`() {
        let untrusted = file(at: noon) { message in
            message.isEncrypted = true
            message.markUntrusted(by: nil)
        }
        let trusted = file(at: noon.addingTimeInterval(10)) { $0.isEncrypted = true }

        #expect(positions([untrusted, trusted]) == [nil, nil])
    }

    @Test func `a contact's file after the user's own ends the user's run`() {
        let files = [file(isOutgoing: true, at: noon), file(isOutgoing: true, at: noon.addingTimeInterval(10)), file(at: noon.addingTimeInterval(20))]

        #expect(positions(files) == [first, last, nil])
    }

    @Test func `a note ends a run`() {
        let positions = computeFileGroupPositions([.message(file(at: noon)), .note, .message(file(at: noon.addingTimeInterval(10)))])

        #expect(positions.isEmpty)
    }

    @Test func `an upload continues a run of the user's own files`() {
        let own = file(isOutgoing: true, at: noon)
        let uploadID = UUID()

        let positions = computeFileGroupPositions([.message(own), .sendingFile(id: uploadID, startedAt: noon.addingTimeInterval(30))])

        #expect(positions[own.id] == first)
        #expect(positions[uploadID] == last)
    }
}
