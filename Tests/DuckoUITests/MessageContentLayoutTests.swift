import AppKit
import DuckoCore
import Foundation
import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct MessageContentLayoutTests {
    @Test func `a reply takes the height its quote and text ask for, whatever height it is offered`() {
        let body = String(repeating: "A reply long enough to wrap onto several lines. ", count: 4)
        let controller = NSHostingController(rootView: Self.reply(body))

        let offeredLittle = controller.sizeThatFits(in: CGSize(width: 400, height: 60)).height
        let offeredMuch = controller.sizeThatFits(in: CGSize(width: 400, height: 2000)).height

        #expect(offeredLittle == offeredMuch)
    }

    private static let quote = TranscriptRow.ReplyQuote(senderName: "alice@example.com", previewText: "Two lines\nof quoted text")

    private static func reply(_ body: String, linkPreview: LinkPreview? = nil, quotes: Bool = true) -> MessageContentView {
        bubble(message(body), replyQuote: quotes ? quote : nil, linkPreview: linkPreview)
    }

    @Test(arguments: ["Hi", String(repeating: "A reply long enough to wrap onto several lines. ", count: 4)])
    func `a reply's bubble grows by its quote and is wide enough for it`(body: String) {
        let quote = Self.size(of: ReplyQuoteView(quote: Self.quote, isOnSentBubble: true), width: 376)
        let plain = Self.size(of: Self.reply(body, quotes: false), width: 400)

        let reply = Self.size(of: Self.reply(body), width: 400)

        #expect(abs(reply.height - (plain.height + quote.height + BubbleCornerLayout.quoteSpacing)) < 0.5)
        #expect(abs(reply.width - max(plain.width, quote.width + 2 * BubbleChrome.horizontalPadding)) < 0.5)
    }

    /// A titled preview stands for the link, which leaves nothing else to show the quote above.
    @Test func `a reply that is only its previewed link still shows its quote`() {
        let height = { (quotes: Bool) in
            Self.size(of: Self.reply(Self.pageURL, linkPreview: Self.linkPreview(), quotes: quotes), width: 400).height
        }
        let quote = Self.size(of: ReplyQuoteView(quote: Self.quote, isOnSentBubble: true), width: 376)

        #expect(height(true) > height(false) + quote.height)
    }

    /// Without text of its own, such a reply has only its time below the file, which goes to the trailing side.
    @Test func `a quote above a file starts at the leading side, with no text below the file either`() async throws {
        let fixture = try await ChatWindowFixture.make()
        var message = Self.message(Self.pageURL)
        message.attachments = [Attachment(id: UUID(), url: "https://example.com/notes-from-the-lake.pdf", mimeType: "application/pdf", fileSize: 1000)]
        let drawn = { (senderName: String) in
            let quote = TranscriptRow.ReplyQuote(senderName: senderName, previewText: "Hi")
            let bubble = Self.bubble(message, replyQuote: quote, linkPreview: Self.linkPreview())
            return try NSBitmapImageRep(cgImage: image(of: bubble.frame(width: 400).environment(fixture.environment).environment(TranscriptAttachments())))
        }
        let (first, second) = try (drawn("Ann"), drawn("Eve"))

        let nameStart = try #require((0 ..< first.pixelsWide).first { x in
            (0 ..< first.pixelsHigh).contains { first.colorAt(x: x, y: $0) != second.colorAt(x: x, y: $0) }
        })

        #expect(nameStart < first.pixelsWide / 2)
    }

    /// A highlight only recolors text. A row that changed height with it would shift the rows below each time a search
    /// comes or goes.
    @Test func `a message is as tall with a search's text highlighted as without`() {
        let message = ChatMessage(
            id: UUID(), conversationID: UUID(), fromJID: "bob@example.com",
            body: String(repeating: "A message long enough to wrap onto several lines. ", count: 4),
            timestamp: Date(timeIntervalSince1970: 1_700_000_000), isOutgoing: false, isDelivered: true, isEdited: false, type: "chat"
        )
        let height = { (highlight: String?) in
            let content = MessageContentView(
                message: message, isGroupchatIncoming: false, actionSenderName: "",
                loadsIncomingImagesOnSight: false, transferStatus: nil, sendState: nil, sentFiles: [:], highlight: highlight
            )
            return NSHostingController(rootView: content).sizeThatFits(in: CGSize(width: 400, height: 2000)).height
        }

        #expect(height("wrap") == height(nil))
    }

    /// A quote's bar takes whatever height its stack is offered, which would cut a long quote's text short.
    @Test func `a quoted text is never shorter than the same text unquoted`() {
        let text = String(repeating: "A quote long enough to wrap onto several lines. ", count: 4)
        let height = { (htmlBody: String) in
            let message = ChatMessage(
                id: UUID(), conversationID: UUID(), fromJID: "bob@example.com", body: text, htmlBody: htmlBody,
                timestamp: Date(timeIntervalSince1970: 1_700_000_000), isOutgoing: false, isDelivered: true, isEdited: false, type: "chat"
            )
            let content = MessageContentView(
                message: message, isGroupchatIncoming: false, actionSenderName: "",
                loadsIncomingImagesOnSight: false, transferStatus: nil, sendState: nil, sentFiles: [:]
            )
            return NSHostingController(rootView: content).sizeThatFits(in: CGSize(width: 400, height: 2000)).height
        }

        #expect(height("<blockquote>\(text)</blockquote>") >= height("<b>\(text)</b>"))
    }

    /// A body in several pieces reaches the corner layout as one view, so a piece after the second is still laid out.
    @Test func `every piece of a body in several pieces adds to the bubble's height`() {
        let height = { (htmlBody: String) in
            let message = ChatMessage(
                id: UUID(), conversationID: UUID(), fromJID: "bob@example.com", body: "First\nQuoted\nLast", htmlBody: htmlBody,
                timestamp: Date(timeIntervalSince1970: 1_700_000_000), isOutgoing: false, isDelivered: true, isEdited: false, type: "chat"
            )
            let content = MessageContentView(
                message: message, isGroupchatIncoming: false, actionSenderName: "",
                loadsIncomingImagesOnSight: false, transferStatus: nil, sendState: nil, sentFiles: [:]
            )
            return NSHostingController(rootView: content).sizeThatFits(in: CGSize(width: 400, height: 2000)).height
        }

        #expect(height("<p>First</p><blockquote>Quoted</blockquote><p>Last</p>") > height("<p>First</p><blockquote>Quoted</blockquote>"))
    }

    @Test func `a short code block keeps its own width`() {
        let width = NSHostingController(rootView: CodeBlockView(code: "x = 1", tint: .gray))
            .sizeThatFits(in: CGSize(width: 400, height: 2000)).width

        #expect(width < 400)
    }

    @Test func `a code line too long for the bubble stays on one line`() {
        let height = { (code: String) in
            NSHostingController(rootView: CodeBlockView(code: code, tint: .gray))
                .sizeThatFits(in: CGSize(width: 300, height: 2000)).height
        }

        #expect(height(String(repeating: "let value = compute(input) ", count: 12)) == height("x = 1"))
    }

    private nonisolated static func message(
        _ body: String = "Absolutely!", isOutgoing: Bool = true, isEncrypted: Bool = false, isFromUntrustedDevice: Bool = false,
        isUndecryptable: Bool = false, isDelivered: Bool = false, isDisplayed: Bool = false, isEdited: Bool = false
    ) -> ChatMessage {
        ChatMessage(
            id: UUID(), conversationID: UUID(), fromJID: "bob@example.com", body: body,
            timestamp: Date(timeIntervalSince1970: 1_700_000_000), isOutgoing: isOutgoing, isDelivered: isDelivered,
            isDisplayed: isDisplayed, isEdited: isEdited, editedAt: isEdited ? Date(timeIntervalSince1970: 1_700_000_060) : nil, type: "chat",
            isEncrypted: isEncrypted, isUndecryptable: isUndecryptable, isFromUntrustedDevice: isFromUntrustedDevice
        )
    }

    private static func size(of view: some View, width: CGFloat? = nil) -> CGSize {
        NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width ?? 2000, height: 2000))
    }

    /// The reserve stands in for the metadata in the probe, so the metadata never overlaps a last line it was found to
    /// fit beside. Each of its en spaces is a little wider than the gap it stands for, and every glyph's width is
    /// rounded, so it is not much wider either.
    @Test(arguments: [
        message(), message(isEncrypted: true, isDelivered: true), message(isEncrypted: true, isDelivered: true, isDisplayed: true),
        message(isFromUntrustedDevice: true, isEdited: true), message(isOutgoing: false, isUndecryptable: true),
        message(isEncrypted: true, isDelivered: true, isDisplayed: true, isEdited: true), message(isOutgoing: false),
        message(isOutgoing: false, isEncrypted: true, isEdited: true)
    ])
    func `the metadata's reserve is never narrower than the metadata, nor much wider`(message: ChatMessage) {
        let metadata = Self.size(of: MessageMetadataView(
            message: message, sendState: message.sendState(live: nil), style: .bubble(isOutgoing: message.isOutgoing)
        ).fixedSize()).width
        let text = Text(verbatim: "Absolutely!")
        let probe = Self.size(of: Text("\(text)\(MessageMetadataView.reserveText(for: message))").fixedSize()).width
        // The space that sets the reserve apart from the text.
        let apart = Self.size(of: Text(verbatim: "Absolutely!\u{2002}|").fixedSize()).width
            - Self.size(of: Text(verbatim: "|").fixedSize()).width
        let gaps = [message.isEdited, message.isEncrypted || message.isUndecryptable || message.isFromUntrustedDevice, message.isOutgoing]
            .count(where: \.self)

        #expect(probe - apart >= metadata)
        #expect(probe - apart <= metadata + CGFloat(gaps) + 1)
    }

    /// The offered widths are the least at which the time still fits after the last line, and one point less. No line of
    /// the texts wraps at either, so only the time changes the bubble's height.
    @Test(arguments: ["Absolutely!", "Two lines\nAbsolutely!"], [false, true])
    func `a sent bubble keeps its size from sending to read`(body: String, isEncrypted: Bool) throws {
        for linkPreview in [nil, Self.linkPreview()] {
            let sizes = { Self.sizesFromSendingToRead(body, isEncrypted: isEncrypted, linkPreview: linkPreview, width: $0) }
            let fitting = try #require((120 ... 200).first { sizes(CGFloat($0))[0].height > sizes(CGFloat($0 + 1))[0].height }) + 1

            for width in [CGFloat(fitting), CGFloat(fitting - 1)] {
                #expect(Set(sizes(width)).count == 1, "\(sizes(width)) at \(width)")
            }
        }
    }

    @Test(arguments: [180, 264], [false, true])
    func `a preview on its own keeps its size from sending to read`(width: CGFloat, isEncrypted: Bool) {
        let sizes = Self.sizesFromSendingToRead(Self.pageURL, isEncrypted: isEncrypted, linkPreview: Self.linkPreview(), width: width)

        #expect(Set(sizes).count == 1, "\(sizes)")
    }

    private static func sizesFromSendingToRead(
        _ body: String, isEncrypted: Bool, linkPreview: LinkPreview?, width: CGFloat
    ) -> [CGSize] {
        let states: [ChatMessage.SendState?] = [nil, .sending, .sent, .delivered, .read]
        return states.map { state in
            size(of: bubble(message(body, isEncrypted: isEncrypted), sendState: state, linkPreview: linkPreview), width: width)
        }
    }

    // MARK: - Link previews

    private static let pageURL = "https://example.com/lakes"

    private static func linkPreview(title: String? = "Ten quiet lakes", imageData: Data? = Data([0])) -> LinkPreview {
        LinkPreview(url: pageURL, title: title, imageData: imageData, fetchedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    private static func bubble(
        _ message: ChatMessage, sendState: ChatMessage.SendState? = nil, replyQuote: TranscriptRow.ReplyQuote? = nil,
        linkPreview: LinkPreview?, highlight: String? = nil
    ) -> MessageContentView {
        MessageContentView(
            message: message, isGroupchatIncoming: false, actionSenderName: "", loadsIncomingImagesOnSight: false,
            transferStatus: nil, sendState: sendState, replyQuote: replyQuote, linkPreview: linkPreview, sentFiles: [:], highlight: highlight
        )
    }

    @Test func `a bubble with a preview is 264 points wide for a short text, and never wider than what is offered`() {
        let message = Self.message("Hi")

        #expect(Self.size(of: Self.bubble(message, linkPreview: Self.linkPreview()), width: 400).width == 264)
        #expect(Self.size(of: Self.bubble(message, linkPreview: Self.linkPreview()), width: 220).width == 220)
    }

    /// The widths are those a long text fills on one line and on several.
    @Test(arguments: [2000, 400, 220])
    func `a long text's bubble is as wide with a preview as without, and grows by the card alone`(width: CGFloat) {
        let message = Self.message(String(repeating: "A message long enough to wrap onto several lines. ", count: 4))
        let preview = Self.linkPreview()

        let plain = Self.size(of: Self.bubble(message, linkPreview: nil), width: width)
        let previewed = Self.size(of: Self.bubble(message, linkPreview: preview), width: width)
        let card = Self.size(of: LinkPreviewCard(preview: preview, isOutgoing: true, metadata: nil).fixedSize(horizontal: false, vertical: true), width: plain.width)

        #expect(previewed.width == plain.width)
        // The text below the card has a little less room above it than in a bubble of its own.
        #expect(abs(previewed.height - (plain.height + card.height - BubbleChrome.verticalPadding + LinkPreviewCard.topPadding)) < 0.5)
    }

    @Test func `a message that is only its previewed link shows the card alone`() {
        let message = Self.message(Self.pageURL)
        let preview = Self.linkPreview()
        let metadata = MessageMetadataView(message: message, sendState: nil, style: .bubble(isOutgoing: true))
        let card = LinkPreviewCard(preview: preview, isOutgoing: true, metadata: metadata).fixedSize(horizontal: false, vertical: true)

        #expect(Self.size(of: Self.bubble(message, linkPreview: preview), width: 400) == Self.size(of: card, width: 264))
    }

    /// The time is no taller than the host beside it, so only the drawn card tells whether it is there.
    @Test func `a preview on its own shows the message's time`() throws {
        var message = Self.message(Self.pageURL)
        let drawn = { (message: ChatMessage) in
            try picture(of: Self.bubble(message, linkPreview: Self.linkPreview()))
        }
        let earlier = try drawn(message)
        #expect(try drawn(message) == earlier)

        message.timestamp += 3600

        #expect(try drawn(message) != earlier)
    }

    /// An untitled preview says too little about the page to stand for its link.
    @Test(arguments: [nil, " \n"])
    func `a link stays below a preview without a title`(title: String?) {
        let message = Self.message(Self.pageURL)
        let preview = Self.linkPreview(title: title)
        let card = LinkPreviewCard(preview: preview, isOutgoing: true, metadata: nil).fixedSize(horizontal: false, vertical: true)

        #expect(Self.size(of: Self.bubble(message, linkPreview: preview), width: 400).height > Self.size(of: card, width: 264).height)
    }

    @Test func `a link stays in a message a search found, and in a reply that draws its quote as text`() {
        let message = Self.message("> Where?\n\(Self.pageURL)")
        var reply = message
        reply.replyFallbackRange = 0 ..< 9
        let height = { (message: ChatMessage, highlight: String?) in
            Self.size(of: Self.bubble(message, linkPreview: Self.linkPreview(), highlight: highlight), width: 400).height
        }

        #expect(height(message, "Where") > height(message, nil))
        #expect(height(reply, nil) > height(message, nil))
    }

    @Test func `a message without text or files is a bubble around its time`() {
        let message = Self.message("")
        let metadata = Self.size(of: MessageMetadataView(message: message, sendState: nil, style: .bubble(isOutgoing: true)))

        let bubble = Self.size(of: Self.bubble(message, linkPreview: nil), width: 400)

        #expect(abs(bubble.width - (metadata.width + 2 * BubbleChrome.horizontalPadding)) < 1)
    }

    @Test func `the time sits beside a last line it fits after, and below one it does not`() {
        let metadata = Color.clear.frame(width: 50, height: 10)
        let short = Text(verbatim: "Absolutely!")
        let shortSize = Self.size(of: short.fixedSize())
        let beside = Self.size(of: BubbleCornerLayout(besideLastLine: true) {
            Text("\(short)\(Text(verbatim: "\u{2002}MMMMMM"))")
            short
            metadata
        }, width: 300)
        // A probe whose reserve wraps onto a new line is taller than the text, so the time gets a line of its own.
        let below = Self.size(of: BubbleCornerLayout(besideLastLine: true) {
            Text("\(short)\(Text(verbatim: "\u{2002}MMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMM"))")
            short
            metadata
        }, width: 300)

        #expect(beside.height == shortSize.height)
        #expect(below.height == shortSize.height + 2 + 10)
    }

    /// The metadata sits in the layout's corner, so the layout has to reach the corner of a bubble wider than its text.
    @Test(arguments: [true, false])
    func `content narrower than its least width takes that width, as far as it is offered`(besideLastLine: Bool) {
        let layout = BubbleCornerLayout(besideLastLine: besideLastLine, minWidth: 240) {
            if besideLastLine {
                Text(verbatim: "Hi")
            }
            Text(verbatim: "Hi")
            Color.clear.frame(width: 50, height: 10)
        }

        #expect(Self.size(of: layout, width: 300).width == 240)
        #expect(Self.size(of: layout, width: 200).width == 200)
    }

    /// What stands beside the message at its bottom is a view taller than the bubble here, so the chips add to the height
    /// only when it lines up with the bubble instead of them.
    @Test func `the avatar beside a message lines up with the bubble, not with the reactions below it`() {
        let height = { (reactions: [TranscriptRow.Reaction]) in
            Self.size(of: HStack(alignment: .bottom) {
                Color.clear.frame(width: 32, height: 100)
                MessageContentView(
                    message: Self.message(isOutgoing: false), isGroupchatIncoming: false, actionSenderName: "", loadsIncomingImagesOnSight: false,
                    transferStatus: nil, sendState: nil, sentFiles: [:], reactions: reactions
                )
            }.fixedSize(horizontal: false, vertical: true), width: 400).height
        }

        #expect(height([]) == 100)
        #expect(height([TranscriptRow.Reaction(id: "👍", emoji: "👍", people: ["Lena"], isOwn: false)]) == 116)
    }

    @Test func `a body in several pieces has its time on a line of its own`() {
        let metadata = Color.clear.frame(width: 50, height: 10)
        let content = Text(verbatim: "Absolutely!")
        let contentHeight = Self.size(of: content.fixedSize()).height

        let size = Self.size(of: BubbleCornerLayout(besideLastLine: false) {
            content
            metadata
        }, width: 300)

        #expect(size.height == contentHeight + 2 + 10)
    }
}
