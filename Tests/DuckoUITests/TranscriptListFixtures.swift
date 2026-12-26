import DuckoCore
import Foundation
@testable import DuckoUI

private let transcriptRowConversationID = UUID()

/// A transcript row for the list tests: a History message row, which needs no chat behind it. Two rows made with one
/// id and one body are equal.
@MainActor
func makeTranscriptRow(
    id: UUID = UUID(), body: String = "A line of text", attachments: [Attachment] = [], startsNewMessages: Bool = false
) -> TranscriptRow {
    let message = ChatMessage(
        id: id, conversationID: transcriptRowConversationID, fromJID: "bob@example.com", body: body, timestamp: Date(timeIntervalSince1970: 1_700_000_000),
        isOutgoing: false, isDelivered: true, isEdited: false, type: "chat", attachments: attachments
    )
    var row = makeMessageRow(message)
    row.startsNewMessages = startsNewMessages
    return TranscriptRow(id: id, kind: .message(row))
}

/// What a row holds for `message` in a one-to-one chat, with nothing beside it but what is given.
func makeMessageRow(
    _ message: ChatMessage, isFirstInGroup: Bool = true, startsDay: Bool = false, transferStatus: TransferStatus? = nil,
    sendState: ChatMessage.SendState? = nil, showsRunTime: Bool = false, editText: String? = nil
) -> TranscriptRow.Message {
    TranscriptRow.Message(
        message: message, position: MessagePosition(isFirstInGroup: isFirstInGroup, isLastInGroup: true), isGroupchat: false,
        startsDay: startsDay, replyQuote: nil, linkPreview: nil, transferStatus: transferStatus, sendState: sendState, actionSenderName: "",
        loadsIncomingImagesOnSight: false, searchMatch: nil, editText: editText, showsRunTime: showsRunTime
    )
}

/// Stands in for the list: it is at rest when told so, and reports a position only when the test has it do so, as a
/// real list reports only where the view has arrived.
@MainActor
final class StandInTranscriptList: TranscriptScrollerList {
    private let scroller: TranscriptScroller
    var isAtRest = true
    /// The rows the list holds. Without them it holds every row, so a reveal that waits for its row is taken at once.
    var rowIDs: Set<UUID>?
    private(set) var takenRequests: [TranscriptScroller.Request] = []
    private(set) var settledPositions: [TranscriptPosition] = []

    init(attachedTo scroller: TranscriptScroller) {
        self.scroller = scroller
        scroller.attach(self)
    }

    func takePendingRequest() {
        if let request = scroller.takeRequest(holdsRow: { rowIDs?.contains($0) ?? true }) {
            takenRequests.append(request)
        }
    }

    func settle(at position: TranscriptPosition) {
        settledPositions.append(position)
    }

    func arrive(at position: TranscriptPosition) {
        scroller.report(position, isAtNewest: position == .newest)
    }

    func comeToRest() {
        isAtRest = true
        scroller.listCameToRest()
    }
}
