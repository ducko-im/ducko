import DuckoCore
import SwiftUI

/// Shared message bubble content used by both MessageBubbleView and TranscriptBubbleView.
/// Renders groupchat sender label, retracted/content bubble, and metadata.
struct MessageContentView<Header: View, Footer: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let message: ChatMessage
    let isGroupchatIncoming: Bool
    let isMetadataVisible: Bool
    let actionSenderName: String
    /// Whether a received remote image is fetched without the viewer asking for it.
    let loadsIncomingImagesOnSight: Bool
    let transferStatus: DirectTransferStatus?
    /// Stops the direct transfer `transferStatus` reports on. The History window has none to give.
    var stopTransfer: (() -> Void)?
    /// A search's text, whose occurrences in the message's text are highlighted.
    var highlight: String?
    @ViewBuilder let header: Header
    @ViewBuilder let footer: Footer

    private var isImageOnlyMessage: Bool {
        message.shownBody == nil && message.attachments.count == 1 && message.attachments[0].isImage
    }

    var body: some View {
        VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 4) {
            if isGroupchatIncoming {
                Text(message.fromJID)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.forNickname(message.fromJID, colorScheme: colorScheme))
                    .padding(.leading, 4)
            }

            if message.isRetracted {
                noticeBubble("This message was retracted")
                    .accessibilityIdentifier("retracted-message")
            } else if message.isUndecryptable {
                noticeBubble(message.undecryptableNotice)
                    .accessibilityIdentifier("undecryptable-message")
            } else {
                header

                if isImageOnlyMessage {
                    AttachmentView(
                        attachment: message.attachments[0], isOutgoing: message.isOutgoing, loadsIncomingImageOnSight: loadsIncomingImagesOnSight,
                        isInEncryptedMessage: message.isEncrypted
                    )
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(message.attachments) { attachment in
                            AttachmentView(
                                attachment: attachment, isOutgoing: message.isOutgoing, loadsIncomingImageOnSight: loadsIncomingImagesOnSight,
                                isInEncryptedMessage: message.isEncrypted
                            )
                        }

                        if let shownBody = message.shownBody {
                            Group {
                                switch shownBody {
                                case let .action(actionText):
                                    actionLine(actionText)
                                        .italic()
                                case let .styled(segments):
                                    MessageBodySegmentsView(segments: segments, isOutgoing: message.isOutgoing, highlight: highlight)
                                case let .plain(text):
                                    Text(text, highlighting: highlight)
                                }
                            }
                            .textSelection(.enabled)
                            // Links take the bubble's text color, underlined, since a link color would vanish on a sent
                            // message's bubble.
                            .tint(Palette.bubbleText(isOutgoing: message.isOutgoing))
                            .environment(\.openURL, MessageLinks.openAction)
                        }

                        footer
                    }
                    .modifier(BubbleChrome(isOutgoing: message.isOutgoing))
                    .foregroundStyle(Palette.bubbleText(isOutgoing: message.isOutgoing))
                }
            }

            DirectTransferStatusView(status: transferStatus, stopTransfer: stopTransfer)

            MessageMetadataView(
                message: message,
                isVisible: isMetadataVisible
            )
        }
        // The row around this stack hands it the row's height, which the stack would share out among its parts by how
        // much each can give: a reply quote's bar takes what a long text is then cut short by.
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Only the action's own text is searched for links: a sender name that looks like an email address is no link.
    private func actionLine(_ actionText: String) -> Text {
        Text(AttributedString("* \(actionSenderName) ") + MessageLinks.linked(actionText), highlighting: highlight)
    }

    /// A bubble that stands in for a message with no text of its own to show.
    private func noticeBubble(_ text: String) -> some View {
        Text(text)
            .italic()
            .foregroundStyle(Palette.bubbleSecondaryText(isOutgoing: message.isOutgoing))
            .modifier(BubbleChrome(isOutgoing: message.isOutgoing))
    }
}

extension MessageContentView where Header == EmptyView, Footer == EmptyView {
    init(
        message: ChatMessage,
        isGroupchatIncoming: Bool,
        isMetadataVisible: Bool,
        actionSenderName: String,
        loadsIncomingImagesOnSight: Bool,
        transferStatus: DirectTransferStatus?,
        stopTransfer: (() -> Void)? = nil,
        highlight: String? = nil
    ) {
        self.init(
            message: message,
            isGroupchatIncoming: isGroupchatIncoming,
            isMetadataVisible: isMetadataVisible,
            actionSenderName: actionSenderName,
            loadsIncomingImagesOnSight: loadsIncomingImagesOnSight,
            transferStatus: transferStatus,
            stopTransfer: stopTransfer,
            highlight: highlight,
            header: { EmptyView() },
            footer: { EmptyView() }
        )
    }
}

/// The padding and fill that make a bubble.
struct BubbleChrome: ViewModifier {
    static let horizontalPadding: CGFloat = 12
    static let verticalPadding = horizontalPadding * 0.67
    static let cornerRadius: CGFloat = 12
    let fill: Color
    /// Taken out of the trailing padding, for content that keeps room of its own there.
    var trailingInset: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .padding(.leading, Self.horizontalPadding)
            .padding(.trailing, Self.horizontalPadding - trailingInset)
            .padding(.vertical, Self.verticalPadding)
            .background(fill, in: .rect(cornerRadius: Self.cornerRadius))
    }
}

extension BubbleChrome {
    init(isOutgoing: Bool) {
        self.init(fill: Palette.bubble(isOutgoing: isOutgoing))
    }
}
