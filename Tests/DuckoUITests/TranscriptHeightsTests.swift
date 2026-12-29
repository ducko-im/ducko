import AppKit
import DuckoCore
import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoUI

/// Measures real hosted rows, without a window, and counts how often it is asked to.
@MainActor
private final class HeightsFixture {
    private let environment = AppEnvironment(store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
    private let consent = TranscriptAttachments()
    private let preferences = PreferencesFixture()
    private let measurer = TranscriptRowMeasurer()
    private(set) var measureCount = 0

    /// Rows are drawn as the History window draws them, or as the chat does when set.
    var context = TranscriptRowContext.history

    /// A chat with nothing loaded, which is enough to draw a chat row.
    func drawAsChat() {
        context = .chat(ChatWindowState(jidString: "bob@example.com", accountID: nil, environment: environment, reactionSuggestions: ReactionSuggestions(defaults: preferences.defaults)))
    }

    /// What the list does for a row within reach at each settle.
    func settle(_ heights: inout TranscriptHeights, _ row: TranscriptRow, width: CGFloat) -> CGFloat {
        heights.prepare(width: width)
        if !heights.isMeasured(row) {
            measureCount += 1
            let content = TranscriptRowView(row: row, context: context, environment: environment, transcriptAttachments: consent, callVideo: nil)
            _ = heights.record(measurer.height(of: content, width: width), for: row)
        }
        return heights.height(of: row.id)
    }

    /// The height of `row` at `width`, measured afresh.
    func height(of row: TranscriptRow, width: CGFloat = 400) -> CGFloat {
        var heights = TranscriptHeights()
        return settle(&heights, row, width: width)
    }
}

@MainActor
struct TranscriptHeightsTests {
    private let long = String(repeating: "A message long enough to wrap onto several lines. ", count: 8)

    private func row(
        isOutgoing: Bool, isDelivered: Bool = false, attachments: [DuckoCore.Attachment] = [], transferStatus: TransferStatus? = nil,
        isFirstInGroup: Bool = true, startsDay: Bool = false
    ) -> TranscriptRow {
        let message = ChatMessage(
            id: UUID(), conversationID: UUID(), fromJID: "bob@example.com", body: attachments.isEmpty ? "A line of text" : "",
            timestamp: Date(timeIntervalSince1970: 1_700_000_000), isOutgoing: isOutgoing, isDelivered: isDelivered, isEdited: false,
            type: "chat", attachments: attachments
        )
        return TranscriptRow(id: message.id, kind: .message(makeMessageRow(
            message, isFirstInGroup: isFirstInGroup, startsDay: startsDay, transferStatus: transferStatus
        )))
    }

    @Test func `a height is reused for an equal row at the same width`() {
        let fixture = HeightsFixture()
        var heights = TranscriptHeights()
        let row = makeTranscriptRow(body: long)

        let first = fixture.settle(&heights, row, width: 400)
        let second = fixture.settle(&heights, makeTranscriptRow(id: row.id, body: long), width: 400)

        #expect(first > TranscriptHeights.estimate)
        #expect(second == first)
        #expect(fixture.measureCount == 1)
    }

    @Test func `a changed value and a changed width each measure again`() {
        let fixture = HeightsFixture()
        var heights = TranscriptHeights()
        let row = makeTranscriptRow(body: long)
        let wide = fixture.settle(&heights, row, width: 400)

        let short = fixture.settle(&heights, makeTranscriptRow(id: row.id, body: "Short"), width: 400)
        #expect(fixture.measureCount == 2)
        #expect(short < wide)

        let narrow = fixture.settle(&heights, row, width: 250)
        #expect(fixture.measureCount == 3)
        #expect(narrow > wide)
    }

    @Test func `the last known height stays on as the estimate after a width change`() {
        let fixture = HeightsFixture()
        var heights = TranscriptHeights()
        let row = makeTranscriptRow(body: long)
        let measured = fixture.settle(&heights, row, width: 400)

        heights.prepare(width: 300)

        #expect(!heights.isMeasured(row))
        #expect(heights.height(of: row.id) == measured)
    }

    @Test func `rows the list no longer has are dropped`() {
        let fixture = HeightsFixture()
        var heights = TranscriptHeights()
        let kept = makeTranscriptRow(body: long)
        let gone = makeTranscriptRow(body: long)
        _ = fixture.settle(&heights, kept, width: 400)
        _ = fixture.settle(&heights, gone, width: 400)

        heights.keep([kept.id])

        #expect(heights.isMeasured(kept))
        #expect(heights.height(of: gone.id) == TranscriptHeights.estimate)
    }

    @Test func `an outgoing row is as tall before its delivery mark as after`() {
        let fixture = HeightsFixture()

        #expect(fixture.height(of: row(isOutgoing: true)) == fixture.height(of: row(isOutgoing: true, isDelivered: true)))
    }

    @Test func `a file keeps its row's height in every transfer state, in a chat with its buttons as in History`() {
        let fixture = HeightsFixture()
        let file = DuckoCore.Attachment.locallySaved(id: UUID(), fileURL: URL(fileURLWithPath: "/tmp/notes.txt"))
        // A name and a reason too long for one line of a narrow list, which no state may wrap over.
        let longName = String(repeating: "a-long-name-", count: 10)
        let reason = String(repeating: "The contact's device did not take the file. ", count: 6)
        let rate = TransferRate(bytesPerSecond: 38000, bytesTransferred: 0, totalBytes: 315_000_000)
        let statuses: [TransferStatus] = [
            .waitingToUpload, .uploading(progress: 0.4, rate: rate), .waiting(recipient: longName), .sending(progress: 0, rate: nil),
            .sending(progress: 0.4, rate: rate), .failed(reason), .sent
        ]
        let heights = {
            statuses.map { fixture.height(of: row(isOutgoing: true, attachments: [file], transferStatus: $0), width: 300) }
        }

        #expect(Set(heights()).count == 1)
        fixture.drawAsChat()
        #expect(Set(heights()).count == 1)
    }

    @Test func `an uploading file's bubble is as tall as the message that takes its place`() {
        let fixture = HeightsFixture()
        fixture.drawAsChat()
        let fileURL = URL(fileURLWithPath: "/tmp/notes.txt")
        let id = UUID()
        let sending = TranscriptRow(id: id, kind: .sendingFile(TranscriptRow.SendingFile(
            fileName: "notes.txt", fileSize: 3, fileURL: fileURL, mimeType: "text/plain", startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            status: .uploading(progress: 0.4, rate: nil), canStop: true, canRetry: false, canRemove: false
        )))
        let stored = row(isOutgoing: true, attachments: [
            DuckoCore.Attachment(id: UUID(), url: "https://upload.example.com/notes.txt", mimeType: "text/plain", fileName: "notes.txt", fileSize: 3)
        ])

        #expect(fixture.height(of: sending) == fixture.height(of: stored))
    }

    @Test func `a file in the middle of a run is taller by the line that shows the run's time`() {
        let fixture = HeightsFixture()
        fixture.drawAsChat()
        let file = DuckoCore.Attachment(id: UUID(), url: "https://upload.example.com/notes.txt", mimeType: "text/plain", fileName: "notes.txt", fileSize: 3)
        let height = { (showsRunTime: Bool) -> CGFloat? in
            guard case var .message(message) = row(isOutgoing: true, attachments: [file]).kind else { return nil }
            message.fileGroup = MessagePosition(isFirstInGroup: false, isLastInGroup: false)
            message.showsRunTime = showsRunTime
            return fixture.height(of: TranscriptRow(id: message.message.id, kind: .message(message)))
        }

        #expect(height(true) == height(false).map { $0 + 4 + TransferSlotView.lineHeight })
    }

    @Test func `a reaction measures the row again, taller by what the chips reach below the bubble, in a chat as in History`() {
        let fixture = HeightsFixture()
        let id = UUID()
        let row = { (emojis: [String]) in
            let message = ChatMessage(
                id: id, conversationID: id, fromJID: "bob@example.com", body: "Ok", timestamp: Date(timeIntervalSince1970: 1_700_000_000),
                isOutgoing: false, isDelivered: false, isEdited: false, type: "chat",
                reactions: [MessageReaction(reactor: Reactor(isOwn: false, address: "bob@example.com"), emojis: emojis, timestamp: Date(timeIntervalSince1970: 1_700_000_060))]
            )
            return TranscriptRows.history(
                items: [.message(message)], positions: [:], details: TranscriptRows.Details(), transfers: [], liveSendState: { _ in nil }
            )[0]
        }
        let measured = {
            var heights = TranscriptHeights()
            return [[], ["👍"], ["👍", "❤️", "😂", "😮", "😢", "🎉", "🦆"], []].map { fixture.settle(&heights, row($0), width: 400) }
        }

        let history = measured()
        #expect(history.map { $0 - history[0] } == [0, 16, 16, 0])
        fixture.drawAsChat()
        let chat = measured()
        #expect(chat.map { $0 - chat[0] } == [0, 16, 16, 0])
    }

    @Test func `a row that continues a group sits closer to the one before it than a row that starts one`() {
        let fixture = HeightsFixture()

        #expect(fixture.height(of: row(isOutgoing: false)) - fixture.height(of: row(isOutgoing: false, isFirstInGroup: false)) == 6)
    }

    @Test func `the first row of a day is taller by its date, in a chat for a message and anywhere for a note`() {
        let fixture = HeightsFixture()
        let note = { (startsDay: Bool) in
            let note = TimelineNote(conversationID: UUID(), timestamp: Date(timeIntervalSince1970: 1_700_000_000), kind: .encryptionEnabledByContact)
            return TranscriptRow(id: note.id, kind: .note(note, contactName: "Bob", startsDay: startsDay))
        }
        let date = fixture.height(of: note(true)) - fixture.height(of: note(false))
        #expect(date > 0)

        fixture.drawAsChat()
        #expect(fixture.height(of: row(isOutgoing: false, startsDay: true)) - fixture.height(of: row(isOutgoing: false)) == date)
    }
}
