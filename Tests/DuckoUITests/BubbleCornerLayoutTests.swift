import AppKit
import DuckoCore
import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct BubbleCornerLayoutTests {
    /// Reads where a drawn text's last line ends.
    private struct LastLineReader: TextRenderer {
        let report: (CGFloat) -> Void

        func draw(layout: Text.Layout, in context: inout GraphicsContext) {
            if let line = layout.last { report(line.typographicBounds.rect.maxX) }
        }
    }

    /// What a bubble draws as one text with the time after it.
    enum Drawn {
        case plain(String)
        case styled(html: String)
        case retractedNotice
    }

    private static func message(_ drawn: Drawn) -> ChatMessage {
        var message = ChatMessage(
            id: UUID(), conversationID: UUID(), fromJID: "bob@example.com", body: "Hello",
            timestamp: Date(timeIntervalSince1970: 1_700_000_000), isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
        )
        switch drawn {
        case let .plain(body): message.body = body
        case let .styled(html): message.htmlBody = html
        case .retractedNotice: message.isRetracted = true
        }
        return message
    }

    /// The text as the bubble draws it, without the time.
    private static func text(_ drawn: Drawn) throws -> Text {
        switch drawn {
        case let .plain(body):
            return Text(body)
        case let .styled(html):
            let segments = try #require(MessageBodySegment.segments(ofHTML: html))
            guard case let .text(text) = try #require(segments.first), segments.count == 1 else {
                Issue.record("Expected one text")
                return Text(verbatim: "")
            }
            return MessageBodySegmentsView.text(text, isOutgoing: false, highlight: nil)
        case .retractedNotice:
            return Text("This message was retracted").italic()
        }
    }

    /// The text and the bubble are both drawn, since a hosting controller measures a text that just fits its width as one
    /// line more than an image renderer draws.
    private static func drawnSize(of view: some View, width: CGFloat) throws -> CGSize {
        let renderer = ImageRenderer(content: view)
        renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        let image = try #require(renderer.nsImage)
        // The image is drawn when it is read.
        try #require(image.tiffRepresentation != nil)
        return image.size
    }

    /// Where a text would end in a single short word, the system moves the word before it down too, so the last line is
    /// longer than the same text's would be with the time after it.
    @Test(arguments: [
        .plain("Show me the photos"), .plain("Shall we meet by the lake at noon?"), .plain("I can bring the bread and also some of the jam"),
        .plain("One\nand two of them"), .styled(html: "<p>Show me the <strong>photos</strong></p>"),
        .styled(html: "<p>One<br>and <em>two</em> of them</p>"), .retractedNotice
    ] as [Drawn])
    func `the time never lies over the text's last line, at any width`(drawn: Drawn) throws {
        let message = Self.message(drawn), shownText = try Self.text(drawn)
        let metadataWidth = NSHostingController(
            rootView: MessageMetadataView(message: message, sendState: nil, style: .bubble(isOutgoing: false)).fixedSize()
        ).sizeThatFits(in: CGSize(width: 1000, height: 1000)).width

        var besideCount = 0
        for textWidth in stride(from: CGFloat(60), through: 320, by: 3) {
            var lastLineEnd: CGFloat = 0
            let textHeight = try Self.drawnSize(of: shownText.textRenderer(LastLineReader { lastLineEnd = $0 }), width: textWidth).height
            let bubble = try Self.drawnSize(of: MessageContentView(
                message: message, isGroupchatIncoming: false, actionSenderName: "", loadsIncomingImagesOnSight: false, transferStatus: nil,
                sendState: nil, sentFiles: [:]
            ), width: textWidth + 2 * BubbleChrome.horizontalPadding)
            let isBeside = bubble.height <= textHeight + 2 * BubbleChrome.verticalPadding + 1

            if isBeside {
                besideCount += 1
                #expect(lastLineEnd <= bubble.width - 2 * BubbleChrome.horizontalPadding - metadataWidth + 0.5, "at \(textWidth)")
            }
        }
        #expect(besideCount > 0)
    }
}
