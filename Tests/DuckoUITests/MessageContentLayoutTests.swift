import AppKit
import DuckoCore
import Foundation
import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct MessageContentLayoutTests {
    @Test func `a reply takes the height its quote and text ask for, whatever height it is offered`() {
        let message = ChatMessage(
            id: UUID(), conversationID: UUID(), fromJID: "bob@example.com",
            body: String(repeating: "A reply long enough to wrap onto several lines. ", count: 4),
            timestamp: Date(timeIntervalSince1970: 1_700_000_000), isOutgoing: true, isDelivered: true, isEdited: false, type: "chat"
        )
        let content = MessageContentView(
            message: message, isGroupchatIncoming: false, actionSenderName: "",
            loadsIncomingImagesOnSight: false, transferStatus: nil,
            header: { ReplyQuoteView(senderName: "alice@example.com", bodyPreview: "Two lines\nof quoted text") }
        )
        let controller = NSHostingController(rootView: content)

        let offeredLittle = controller.sizeThatFits(in: CGSize(width: 400, height: 60)).height
        let offeredMuch = controller.sizeThatFits(in: CGSize(width: 400, height: 2000)).height

        #expect(offeredLittle == offeredMuch)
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
                loadsIncomingImagesOnSight: false, transferStatus: nil, highlight: highlight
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
                loadsIncomingImagesOnSight: false, transferStatus: nil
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
                loadsIncomingImagesOnSight: false, transferStatus: nil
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
    /// fit beside.
    @Test(arguments: [
        message(), message(isEncrypted: true, isDelivered: true), message(isEncrypted: true, isDelivered: true, isDisplayed: true),
        message(isFromUntrustedDevice: true, isEdited: true), message(isOutgoing: false, isUndecryptable: true),
        message(isEncrypted: true, isDelivered: true, isDisplayed: true, isEdited: true), message(isOutgoing: false, isEncrypted: true, isEdited: true)
    ])
    func `the metadata's reserve is never narrower than the metadata`(message: ChatMessage) {
        let style = MessageMetadataView.Style.bubble(isOutgoing: message.isOutgoing)
        let metadata = Self.size(of: MessageMetadataView(message: message, style: style).fixedSize()).width
        let text = Text(verbatim: "Absolutely!")
        let probe = Self.size(of: Text("\(text)\(MessageMetadataView.reserveText(for: message))").fixedSize()).width
        let alone = Self.size(of: text.fixedSize()).width

        #expect(probe - alone >= metadata)
    }

    /// The read mark's second check overlaps the first, so it adds no more to the reserve than a check's own width.
    @Test func `a read mark reserves no more room than its second check takes`() {
        let delivered = Self.message(isDelivered: true), read = Self.message(isDelivered: true, isDisplayed: true)
        func reserve(_ message: ChatMessage) -> CGFloat {
            Self.size(of: MessageMetadataView.reserveText(for: message).fixedSize()).width
        }
        func metadata(_ message: ChatMessage) -> CGFloat {
            Self.size(of: MessageMetadataView(message: message, style: .bubble(isOutgoing: true)).fixedSize()).width
        }

        // The checks overlap by 4 points where they are drawn and not in the reserve.
        #expect(reserve(read) - reserve(delivered) <= metadata(read) - metadata(delivered) + 4.5)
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
