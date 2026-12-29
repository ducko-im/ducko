import DuckoCore
import SwiftUI

/// Read-only message bubble for the history window.
/// Simplified variant of MessageBubbleView without reply/edit/retract actions.
struct TranscriptBubbleView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(TranscriptAttachments.self) private var transcriptAttachments
    let row: TranscriptRow.Message
    @State private var listsAllReactions = false

    private var message: ChatMessage {
        row.message
    }

    var body: some View {
        AllReactionsPopover(
            reactions: row.reactions, actions: nil, isClosed: message.isRetracted, isPresented: $listsAllReactions
        ) { listAllReactions in
            HStack(alignment: .bottom) {
                if message.isOutgoing { Spacer(minLength: 60) }

                if let call = message.call {
                    CallMessageBubble(message: message, record: call, status: nil)
                        .accessibilityElement(children: .combine)
                } else {
                    MessageContentView(
                        message: message,
                        isGroupchatIncoming: row.isGroupchat && !message.isOutgoing,
                        actionSenderName: row.actionSenderName,
                        loadsIncomingImagesOnSight: row.loadsIncomingImagesOnSight,
                        transferStatus: row.transferStatus,
                        sendState: row.sendState,
                        sentFiles: row.sentFiles,
                        highlight: row.searchMatch?.query,
                        reactions: row.reactions,
                        listAllReactions: listAllReactions
                    )
                    .contextMenu {
                        if !message.isRetracted, !message.isUndecryptable {
                            Button(message.bodyIsAttachmentLink ? "Copy Link" : "Copy Text") {
                                copyToPasteboard(message.body)
                            }
                            if message.hasLocalFile(among: row.sentFiles) {
                                Button("Reveal in Finder") {
                                    Task { await revealInFinder(transcriptAttachments.currentLocalFiles(of: message)) }
                                }
                            }
                            if !message.downloadableAttachments(besides: row.sentFiles).isEmpty {
                                Button("Save to Downloads") {
                                    Task {
                                        if let failure = await message.saveSharedFiles(besides: row.sentFiles, with: environment.fileTransferService) {
                                            transcriptAttachments.noteSaveFailure(failure)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                if !message.isOutgoing { Spacer(minLength: 60) }
            }
        }
        .messageRowFrame(row)
    }
}
