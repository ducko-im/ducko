import DuckoCore
import SwiftUI

/// Read-only message bubble for the history window.
/// Simplified variant of MessageBubbleView without reply/edit/retract actions.
struct TranscriptBubbleView: View {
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
                        highlight: row.searchMatch?.query,
                        reactions: row.reactions,
                        listAllReactions: listAllReactions
                    )
                    .contextMenu {
                        if !message.isRetracted, !message.isUndecryptable {
                            Button(message.bodyIsAttachmentLink ? "Copy Link" : "Copy Text") {
                                copyToPasteboard(message.body)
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
