import DuckoCore
import SwiftUI

/// Shared message bubble content used by both MessageBubbleView and TranscriptBubbleView.
/// Renders groupchat sender label, retracted/content bubble, and the time and marks inside the bubble.
struct MessageContentView<Header: View>: View {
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
    var linkPreview: LinkPreview?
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
    @ViewBuilder let header: Header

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
                    noticeBubble("This message was retracted", tooltip: retractedTooltip, accessibilityLabel: retractedAccessibilityLabel)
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
                    header

                    withReactions(contentBubble.messageHoverAnchor(keepsImage: isBareImage), at: .bubbleEdge)
                }
            }
            // The mark is centered on the message without the reactions below it.
            .alignmentGuide(VerticalAlignment.center) { ($0.height - overhang) / 2 }
        }
        // The row around this stack hands it the row's height, which the stack would share out among its parts by how
        // much each can give: a reply quote's bar takes what a long text is then cut short by.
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

    private var bareImage: some View {
        attachmentView(message.attachments[0])
            .overlay(alignment: .bottomTrailing) {
                ImageTimeStrip(message: message, sendState: sendState)
            }
    }

    private var fileBubble: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(message.attachments) { attachment in
                withReactions(attachmentView(attachment), at: .image)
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
                let isPreviewAlone = shownBody == nil && message.attachments.isEmpty && transferStatus == nil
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

    /// The attachments, then the text with the time and marks in its corner. A message without text, such as a reply
    /// that was all quote, still has its time and marks.
    private func textBubbleContent(_ shownBody: ShownMessageBody?, minWidth: CGFloat) -> some View {
        VStack(alignment: shownBody == nil ? .trailing : .leading, spacing: 4) {
            ForEach(message.attachments) { attachment in
                attachmentView(attachment)
            }

            if let shownBody {
                if let text = singleText(of: shownBody), let probedText = singleText(of: shownBody.joiningLastWords) {
                    BubbleCornerLayout(besideLastLine: true, minWidth: minWidth) {
                        probe(probedText)
                        selectable(text)
                        metadata
                    }
                } else {
                    BubbleCornerLayout(besideLastLine: false, minWidth: minWidth) {
                        bodyView(shownBody)
                        metadata
                    }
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
            isInEncryptedMessage: message.isEncrypted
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
        message.retractedAt.map { "This message was retracted \($0.formatted(.relative(presentation: .named)))" }
    }
}

extension MessageContentView where Header == EmptyView {
    init(
        message: ChatMessage,
        isGroupchatIncoming: Bool,
        actionSenderName: String,
        loadsIncomingImagesOnSight: Bool,
        transferStatus: TransferStatus?,
        sendState: ChatMessage.SendState?,
        fileGroup: MessagePosition? = nil,
        stopTransfer: (() -> Void)? = nil,
        retryTransfer: (() -> Void)? = nil,
        removeTransfer: (() -> Void)? = nil,
        highlight: String? = nil,
        reactions: [TranscriptRow.Reaction] = [],
        listAllReactions: @escaping (CGRect) -> Void = { _ in }
    ) {
        self.init(
            message: message,
            isGroupchatIncoming: isGroupchatIncoming,
            actionSenderName: actionSenderName,
            loadsIncomingImagesOnSight: loadsIncomingImagesOnSight,
            transferStatus: transferStatus,
            sendState: sendState,
            fileGroup: fileGroup,
            stopTransfer: stopTransfer,
            retryTransfer: retryTransfer,
            removeTransfer: removeTransfer,
            highlight: highlight,
            reactions: reactions,
            listAllReactions: listAllReactions,
            header: { EmptyView() }
        )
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
