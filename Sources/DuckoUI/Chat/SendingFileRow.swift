import DuckoCore
import SwiftUI

/// Stands at the end of the timeline for a file being uploaded, looking like the message that takes its place once the
/// file is uploaded and its message stored.
struct SendingFileRow: View {
    /// The transfer's id.
    let id: UUID
    let file: TranscriptRow.SendingFile
    let windowState: ChatWindowState

    private var placeholder: ChatMessage {
        ChatMessage(
            id: id,
            conversationID: windowState.conversation?.id ?? id,
            fromJID: windowState.jidString,
            body: "",
            timestamp: file.startedAt,
            isOutgoing: true,
            isDelivered: false,
            isEdited: false,
            type: windowState.isGroupchat ? "groupchat" : "chat",
            attachments: [file.attachment(id: id)]
        )
    }

    var body: some View {
        HStack(alignment: .bottom) {
            MessageRowSpacer()

            MessageContentView(
                message: placeholder,
                isGroupchatIncoming: false,
                actionSenderName: "",
                loadsIncomingImagesOnSight: false,
                transferStatus: file.status,
                sendState: nil,
                fileGroup: file.fileGroup,
                sentFiles: [:],
                stopTransfer: file.canStop ? { Task { await windowState.cancelTransfer(id: id) } } : nil,
                retryTransfer: file.canRetry ? { Task { await windowState.retryTransfer(id: id) } } : nil,
                removeTransfer: file.canRemove ? { windowState.removeTransfer(id: id) } : nil
            )
            .contextMenu {
                if let fileURL = file.fileURL {
                    Button("Reveal in Finder") { revealInFinder([fileURL]) }
                }
            }
        }
        .containerAccessibilityIdentifier("sending-file-row")
    }
}
