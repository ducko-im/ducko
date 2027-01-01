import DuckoCore
import SwiftUI

/// The single concrete SwiftUI view a hosted transcript cell renders, switching on the row's kind and on where the
/// transcript is shown, and re-injecting the environments the rows depend on.
struct TranscriptRowView: View {
    let row: TranscriptRow
    let context: TranscriptRowContext
    let environment: AppEnvironment
    let transcriptAttachments: TranscriptAttachments
    let callVideo: CallVideoModel?
    var openXMPPLink = OpenXMPPLinkAction { _, _ in }
    var isMeasured = false

    var body: some View {
        content
            // A row takes the height its content asks for, whatever height it is offered: measuring offers one without
            // limit, which content that fills its height would take.
            .fixedSize(horizontal: false, vertical: true)
            // A reused cell must not hand one row's view state, such as an open sheet, to the next row.
            .id(row.id)
            .environment(environment)
            .environment(transcriptAttachments)
            .environment(\.isMeasuredRow, isMeasured)
            .environment(callVideo)
            .environment(\.openXMPPLink, openXMPPLink)
    }

    @ViewBuilder
    private var content: some View {
        switch row.kind {
        case let .message(message):
            switch context {
            case let .chat(windowState):
                ChatMessageRow(row: message, windowState: windowState)
            case .history:
                TranscriptBubbleView(row: message)
            }
        case let .note(note, contactName, startsDay):
            VStack(spacing: 0) {
                if startsDay {
                    DaySeparator(date: note.timestamp)
                }
                TimelineNoteView(note: note, contactName: contactName)
            }
        case let .sendingFile(file):
            switch context {
            case let .chat(windowState):
                SendingFileRow(id: row.id, file: file, windowState: windowState)
                    .padding(.top, rowSpacing(fileGroup: file.fileGroup, startsGroup: file.startsGroup))
                    .padding(.horizontal)
            case .history:
                EmptyView()
            }
        case let .imageGrid(grid):
            switch context {
            case let .chat(windowState):
                VStack(spacing: 0) {
                    if let first = grid.firstMessage {
                        RowSeparator(row: first)
                    }
                    ImageGridRow(grid: grid, windowState: windowState)
                        .padding(.top, rowSpacing(fileGroup: grid.fileGroup, startsGroup: grid.startsGroup))
                        .padding(.horizontal)
                }
            case .history:
                EmptyView()
            }
        case let .receivingFile(file):
            switch context {
            case let .chat(windowState):
                ReceivingFileRow(id: row.id, file: file, windowState: windowState)
                    .padding(.top, 8)
                    .padding(.horizontal)
            case .history:
                EmptyView()
            }
        case let .topSlot(isLoading):
            TranscriptTopSlot(isLoading: isLoading)
        }
    }
}

/// A chat's message row: the day's date when the row starts one, then the bubble.
private struct ChatMessageRow: View {
    let row: TranscriptRow.Message
    let windowState: ChatWindowState

    var body: some View {
        VStack(spacing: 0) {
            RowSeparator(row: row)

            MessageBubbleView(row: row, windowState: windowState)
                .messageRowFrame(row)
                // Around the row's own spacing, so the bar does not blink on the way from one row to the next.
                .modifier(MessageHoverArea(row: row, windowState: windowState))
        }
    }
}

/// What is drawn above a message: the line that tells new messages from seen ones, or the date of the day it starts.
private struct RowSeparator: View {
    let row: TranscriptRow.Message

    var body: some View {
        if row.startsNewMessages {
            NewMessagesLine(date: row.startsDay ? row.message.timestamp : nil)
        } else if row.startsDay {
            DaySeparator(date: row.message.timestamp)
        }
    }
}

/// The line above the first message the user had not seen. `date` is set when that message also starts a day.
private struct NewMessagesLine: View {
    let date: Date?

    var body: some View {
        HStack(spacing: 8) {
            rule
            Text(label)
                .font(.caption)
                .fontWeight(.semibold)
                .fixedSize()
            rule
        }
        .foregroundStyle(.red)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("new-messages-line")
    }

    private var label: String {
        guard let date else { return "New messages" }
        return "\(date.formatted(date: .abbreviated, time: .omitted)) · New messages"
    }

    private var rule: some View {
        Rectangle()
            .frame(height: 1)
            .opacity(0.55)
    }
}

/// The date drawn above the first row of a day.
private struct DaySeparator: View {
    let date: Date

    var body: some View {
        Text(date.formatted(date: .abbreviated, time: .omitted))
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
    }
}

/// The space above a row: none within a run of files drawn as one bubble, a little within a sender's group of messages,
/// and more before a new group.
private func rowSpacing(fileGroup: MessagePosition?, startsGroup: Bool) -> CGFloat {
    if fileGroup?.isFirstInGroup == false { return 0 }
    return startsGroup ? 8 : 2
}

extension View {
    /// The space above and beside a message row, as `rowSpacing` gives it, and the tint of a search result, stronger on
    /// the current one.
    func messageRowFrame(_ row: TranscriptRow.Message) -> some View {
        padding(.top, rowSpacing(fileGroup: row.fileGroup, startsGroup: row.position.isFirstInGroup))
            .padding(.horizontal)
            .background(
                row.searchMatch.map { Color.yellow.opacity($0.isCurrent ? 0.4 : 0.15) } ?? Color.clear,
                in: .rect(cornerRadius: 8)
            )
    }
}
