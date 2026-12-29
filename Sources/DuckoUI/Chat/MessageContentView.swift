import DuckoCore
import SwiftUI

/// Shared message bubble content used by both MessageBubbleView and TranscriptBubbleView.
/// Renders groupchat sender label, retracted/content bubble, and the time and marks inside the bubble.
struct MessageContentView: View {
    let message: ChatMessage
    let isGroupchatIncoming: Bool
    let actionSenderName: String
    /// Whether a received remote image is fetched without the viewer asking for it.
    let loadsIncomingImagesOnSight: Bool
    let transferStatus: TransferStatus?
    let sendState: ChatMessage.SendState?
    /// Where the message stands in a run of files drawn as one bubble, or nil outside one.
    var fileGroup: MessagePosition?
    /// Whether the message shows the time of its run of files.
    var showsRunTime = false
    var replyQuote: TranscriptRow.ReplyQuote?
    var linkPreview: LinkPreview?
    /// The files the user uploaded with the message that stand for their links, by attachment id.
    let sentFiles: [UUID: SentFile]
    /// Stop, Retry and Remove for the transfer `transferStatus` reports on. The History window has none to give.
    var stopTransfer: (() -> Void)?
    var retryTransfer: (() -> Void)?
    var removeTransfer: (() -> Void)?
    /// A search's text, whose occurrences in the message's text are highlighted.
    var highlight: String?
    var reactions: [TranscriptRow.Reaction] = []
    /// What the user can do with the reactions. The History window has nothing to give.
    var reactionActions: ReactionActions?
    /// Whether the reactions keep their room when the last one goes, for as long as the open list of all reactions stands
    /// where they were.
    var keepsReactionRoom = false
    var listAllReactions: (CGRect) -> Void = { _ in }

    /// The width of every file's bubble: an image at its largest, inside the bubble's padding. One width lets a run of
    /// files read as one bubble.
    static var fileBubbleWidth: CGFloat {
        AttachmentView.maxImageSize + 2 * BubbleChrome.horizontalPadding
    }

    /// An image on its own, drawn without a bubble, its time on a strip over it. An image with a transfer to report on,
    /// or one of a run of files, is drawn in a bubble with its slot below.
    private var isBareImage: Bool {
        message.shownBody == nil && message.isSingleImage && transferStatus == nil && fileGroup == nil
    }

    private var isFileBubble: Bool {
        !message.isRetracted && !message.isUndecryptable && message.shownBody == nil && !message.attachments.isEmpty && !isBareImage
    }

    /// The body without the link a titled preview stands for. The link stays in a message a search found, since it may
    /// be what was found, and in a reply that draws its quote as text.
    private var bodyBesidePreview: ShownMessageBody? {
        guard let linkPreview, linkPreview.shownTitle != nil, highlight == nil, message.replyFallbackRange == nil else {
            return message.shownBody
        }
        return message.shownBody?.hidingLink(to: linkPreview.url)
    }

    /// A run of files shows its time once. The other files keep their slot only while it reports a transfer under way
    /// or failed.
    private var showsFileSlot: Bool {
        fileGroup == nil || showsRunTime || !TransferStatus.isSettled(transferStatus)
    }

    /// Where reactions show. A file with reactions that shares its bubble with others is an image, which shows them on
    /// itself.
    private var reactionPlace: ReactionChips.Place {
        fileGroup == nil ? .bubbleEdge : .image
    }

    private var hasReactionRoom: Bool {
        !reactions.isEmpty || keepsReactionRoom
    }

    /// Inside the reply's bubble, or above an image drawn without one.
    private var quoteView: ReplyQuoteView? {
        replyQuote.map { ReplyQuoteView(quote: $0, isOnSentBubble: message.isOutgoing && !isBareImage) }
    }

    private var metadata: MessageMetadataView {
        MessageMetadataView(message: message, sendState: sendState, style: .bubble(isOutgoing: message.isOutgoing))
    }

    var body: some View {
        let overhang = hasReactionRoom ? reactionPlace.overhang : 0
        HStack(spacing: 6) {
            problemMark
                .transformAnchorPreference(key: MessageHoverAnchors.Key.self, value: .bounds) { $0.mark = $1 }

            VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 4) {
                if isGroupchatIncoming, fileGroup?.isFirstInGroup ?? true {
                    SenderNameLabel(nickname: message.fromJID)
                }

                if message.isRetracted {
                    noticeBubble(ChatMessage.retractedNotice, tooltip: retractedTooltip, accessibilityLabel: retractedAccessibilityLabel)
                        .messageHoverAnchor()
                        .accessibilityIdentifier("retracted-message")
                } else if message.isUndecryptable {
                    withReactions(
                        noticeBubble(message.undecryptableNotice)
                            .messageHoverAnchor()
                            .accessibilityIdentifier("undecryptable-message"),
                        at: .bubbleEdge
                    )
                } else {
                    if isBareImage {
                        quoteView
                    }

                    withReactions(contentBubble.messageHoverAnchor(), at: .bubbleEdge)
                }
            }
            // The mark is centered on the message without the reactions below it.
            .alignmentGuide(VerticalAlignment.center) { ($0.height - overhang) / 2 }
        }
        // The row around this stack hands it the row's height, which the stack would share out among its parts by how
        // much each can give.
        .fixedSize(horizontal: false, vertical: true)
        // A file's bubble takes its full width before the row's spacer takes the rest.
        .layoutPriority(isFileBubble ? 1 : 0)
        // What stands beside the message at its bottom, such as the avatar, lines up with the bubble and not with the
        // reactions below it.
        .alignmentGuide(.bottom) { $0[.bottom] - overhang }
    }

    @ContentBuilder
    private var problemMark: some View {
        if TransferStatus.marksFailureBeside(message, status: transferStatus), let errorText = message.errorText {
            MessageProblemMark.failed(errorText)
        } else if sendState == .unconfirmed {
            MessageProblemMark.unconfirmed
        }
    }

    @ContentBuilder
    private var contentBubble: some View {
        if isBareImage {
            bareImage
        } else if isFileBubble {
            fileBubble
        } else {
            textBubble
        }
    }

    /// `content` with the reactions, if `place` is where they show. It keeps its identity when the first one arrives, so an
    /// image is not loaded again.
    private func withReactions(_ content: some View, at place: ReactionChips.Place) -> some View {
        ReactionEdgeLayout(place: place, isOutgoing: message.isOutgoing, startsAtImage: isBareImage || place == .image) {
            content
            if place == reactionPlace, !reactions.isEmpty {
                ReactionChips(reactions: reactions, actions: reactionActions, place: place, listAll: listAllReactions)
            } else if place == reactionPlace, hasReactionRoom {
                Color.clear.frame(width: 0, height: ReactionChip.height)
            }
        }
    }

    /// The least room an image on its own gets, so its time stays readable. A smaller image stands in the top corner at the
    /// message's own side, clear of the time, which would take the clicks meant for the image.
    private static let minBareImageSize = CGSize(width: 80, height: 56)

    private var bareImage: some View {
        attachmentView(message.attachments[0])
            .frame(
                minWidth: Self.minBareImageSize.width, minHeight: Self.minBareImageSize.height,
                alignment: message.isOutgoing ? .topTrailing : .topLeading
            )
            .overlay(alignment: .bottomTrailing) {
                ImageTimeStrip(message: message, sendState: sendState)
            }
    }

    private var fileBubble: some View {
        VStack(alignment: .leading, spacing: 4) {
            quoteView

            ForEach(message.attachments) { attachment in
                withReactions(attachmentView(attachment), at: .image)
                    // At the message's own side, so a narrow image stays in place when the bubble goes after its upload.
                    .frame(maxWidth: attachment.isImage ? AttachmentView.maxImageSize : nil, alignment: message.isOutgoing ? .trailing : .leading)
            }
            if showsFileSlot {
                TransferSlotView(
                    status: transferStatus, metadata: metadata, isOutgoing: message.isOutgoing,
                    stopTransfer: stopTransfer, retryTransfer: retryTransfer, removeTransfer: removeTransfer
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(BubbleChrome(isOutgoing: message.isOutgoing, groupPosition: fileGroup))
        .foregroundStyle(Palette.bubbleText(isOutgoing: message.isOutgoing))
        .frame(maxWidth: Self.fileBubbleWidth)
    }

    private var textBubble: some View {
        Group {
            let shownBody = bodyBesidePreview
            if let linkPreview {
                let isPreviewAlone = shownBody == nil && message.attachments.isEmpty && transferStatus == nil && replyQuote == nil
                LinkPreviewLayout {
                    LinkPreviewCard(
                        preview: linkPreview, isOutgoing: message.isOutgoing, metadata: isPreviewAlone ? metadata : nil
                    )
                    if !isPreviewAlone {
                        textBubbleContent(shownBody, minWidth: LinkPreviewLayout.minWidth - 2 * BubbleChrome.horizontalPadding)
                            .padding(.horizontal, BubbleChrome.horizontalPadding)
                            .padding(.top, LinkPreviewCard.topPadding)
                            .padding(.bottom, BubbleChrome.verticalPadding)
                    }
                }
                .background(Palette.bubble(isOutgoing: message.isOutgoing))
                .clipShape(.rect(cornerRadius: BubbleChrome.cornerRadius))
            } else {
                textBubbleContent(shownBody, minWidth: 0)
                    .modifier(BubbleChrome(isOutgoing: message.isOutgoing))
            }
        }
        .foregroundStyle(Palette.bubbleText(isOutgoing: message.isOutgoing))
    }

    /// The quote and the attachments, then the text with the time and marks in its corner. A message without text, such as
    /// a reply that was all quote, still has its time and marks.
    private func textBubbleContent(_ shownBody: ShownMessageBody?, minWidth: CGFloat) -> some View {
        // Without attachments between them, the quote shares the corner layout with the text or the time, so the time
        // reaches the corner of a bubble that the quote makes wider than its text.
        let cornerQuote = message.attachments.isEmpty ? quoteView : nil
        return VStack(alignment: shownBody == nil ? .trailing : .leading, spacing: 4) {
            if !message.attachments.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    quoteView

                    ForEach(message.attachments) { attachment in
                        attachmentView(attachment)
                    }
                }
            }

            if let shownBody {
                if let text = singleText(of: shownBody), let probedText = singleText(of: shownBody.joiningLastWords) {
                    BubbleCornerLayout(besideLastLine: true, hasQuote: cornerQuote != nil, minWidth: minWidth) {
                        cornerQuote
                        probe(probedText)
                        selectable(text)
                        metadata
                    }
                } else {
                    BubbleCornerLayout(besideLastLine: false, hasQuote: cornerQuote != nil, minWidth: minWidth) {
                        cornerQuote
                        bodyView(shownBody)
                        metadata
                    }
                }
            } else if let cornerQuote {
                BubbleCornerLayout(besideLastLine: false, minWidth: minWidth) {
                    cornerQuote
                    metadata
                }
            } else {
                metadata
            }

            if transferStatus != nil {
                TransferSlotView(
                    status: transferStatus, metadata: nil, isOutgoing: message.isOutgoing,
                    stopTransfer: stopTransfer, retryTransfer: retryTransfer, removeTransfer: removeTransfer
                )
            }
        }
    }

    private func attachmentView(_ attachment: Attachment) -> AttachmentView {
        AttachmentView(
            attachment: attachment, isOutgoing: message.isOutgoing, loadsIncomingImageOnSight: loadsIncomingImagesOnSight,
            isInEncryptedMessage: message.isEncrypted, sentFile: sentFiles[attachment.id]
        )
    }

    /// The body as one text, which the time may sit beside, or nil for a body drawn in several pieces.
    private func singleText(of shownBody: ShownMessageBody) -> Text? {
        switch shownBody {
        case let .action(actionText):
            actionLine(actionText).italic()
        case let .plain(text):
            Text(text, highlighting: highlight)
        case let .styled(segments):
            if segments.count == 1, case let .text(text) = segments[0] {
                MessageBodySegmentsView.text(text, isOutgoing: message.isOutgoing, highlight: highlight)
            } else {
                nil
            }
        }
    }

    /// One view however many pieces the body has, so a layout around it gets the body as a single subview.
    private func bodyView(_ shownBody: ShownMessageBody) -> some View {
        VStack(alignment: .leading, spacing: 4) {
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
        .modifier(MessageTextBehavior(isOutgoing: message.isOutgoing))
    }

    private func selectable(_ text: Text) -> some View {
        text.modifier(MessageTextBehavior(isOutgoing: message.isOutgoing))
    }

    /// The text, given with its last words joined, followed by the metadata's reserve. It is laid out but never shown,
    /// read or clicked, and decides whether the metadata fits after the text's last line.
    private func probe(_ text: Text) -> some View {
        Text("\(text)\(MessageMetadataView.reserveText(for: message))")
            .opacity(0)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    /// Only the action's own text is searched for links: a sender name that looks like an email address is no link.
    private func actionLine(_ actionText: String) -> Text {
        Text(AttributedString("* \(actionSenderName) ") + MessageLinks.linked(actionText), highlighting: highlight)
    }

    /// A bubble that stands in for a message with no text of its own to show. Details such as when it was retracted go
    /// in its tooltip and its accessibility label rather than the notice, so the bubble's width never changes with them.
    private func noticeBubble(_ notice: String, tooltip: String = "", accessibilityLabel: String? = nil) -> some View {
        let text = Text(notice).italic()
        let probedText = Text(AttributedString(notice).joiningLastWords).italic()
        return BubbleCornerLayout(besideLastLine: true) {
            probe(probedText)
            text
                .foregroundStyle(Palette.bubbleSecondaryText(isOutgoing: message.isOutgoing))
                .accessibilityLabel(accessibilityLabel ?? notice)
                // On the text alone: set on the bubble, every part of it would carry the tooltip and read it again.
                .help(tooltip)
            metadata
        }
        .modifier(BubbleChrome(isOutgoing: message.isOutgoing))
    }

    /// The exact retraction time, in the same format as the "Edited" tooltip. The accessibility label gives it relative
    /// instead.
    private var retractedTooltip: String {
        message.retractedAt?.formatted(date: .abbreviated, time: .standard) ?? ""
    }

    private var retractedAccessibilityLabel: String? {
        message.retractedAt.map { "\(ChatMessage.retractedNotice) \($0.formatted(.relative(presentation: .named)))" }
    }
}

/// A message's text is selectable, and its links take the bubble's text color, underlined, since a link color would
/// vanish on a sent message's bubble. `MessageLinks.openAction` decides which links open.
private struct MessageTextBehavior: ViewModifier {
    let isOutgoing: Bool

    func body(content: Content) -> some View {
        content
            .textSelection(.enabled)
            .tint(Palette.bubbleText(isOutgoing: isOutgoing))
            .environment(\.openURL, MessageLinks.openAction)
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
    /// Where the bubble stands in a run drawn as one bubble. Its corners and padding facing a neighbor in the run are
    /// squared off and halved, so the run reads as one.
    var groupPosition: MessagePosition?

    private var continuesAbove: Bool {
        groupPosition?.isFirstInGroup == false
    }

    private var continuesBelow: Bool {
        groupPosition?.isLastInGroup == false
    }

    /// How far a run's bubble reaches past its row toward a neighbor. A row's measured height is rounded up to a whole
    /// point, which leaves its content up to a point short of the row, and the fill bridges that gap.
    private static let runOverlap: CGFloat = 1

    func body(content: Content) -> some View {
        let top = continuesAbove ? 0 : Self.cornerRadius
        let bottom = continuesBelow ? 0 : Self.cornerRadius
        content
            .padding(.leading, Self.horizontalPadding)
            .padding(.trailing, Self.horizontalPadding - trailingInset)
            .padding(.top, continuesAbove ? Self.verticalPadding / 2 : Self.verticalPadding)
            .padding(.bottom, continuesBelow ? Self.verticalPadding / 2 : Self.verticalPadding)
            .background {
                UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top)
                    .fill(fill)
                    .padding(.top, continuesAbove ? -Self.runOverlap : 0)
                    .padding(.bottom, continuesBelow ? -Self.runOverlap : 0)
            }
    }
}

extension BubbleChrome {
    init(isOutgoing: Bool, groupPosition: MessagePosition? = nil) {
        self.init(fill: Palette.bubble(isOutgoing: isOutgoing), groupPosition: groupPosition)
    }
}
