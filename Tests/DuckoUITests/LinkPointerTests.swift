import AppKit
import DuckoCore
import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct LinkPointerTests {
    private nonisolated static let link = "https://example.com/pond"

    private static func pointerViews(in window: NSWindow) -> [LinkPointerView] {
        window.contentView.map { descendants(of: $0, as: LinkPointerView.self) } ?? []
    }

    private static func show(_ text: AttributedString, size: CGSize) -> NSWindow {
        showInWindow(Text(text, highlighting: nil).linkPointer(hasLinks: true), size: size)
    }

    private static func size(of text: AttributedString) -> CGSize {
        NSHostingController(rootView: Text(text)).sizeThatFits(in: CGSize(width: 1000, height: 1000))
    }

    private static func bubble(_ body: String, htmlBody: String? = nil, highlight: String? = nil) -> MessageContentView {
        let message = ChatMessage(
            id: UUID(), conversationID: UUID(), fromJID: "bob@example.com", body: body, htmlBody: htmlBody, timestamp: .now, isOutgoing: false,
            isDelivered: true, isEdited: false, type: "chat"
        )
        return MessageContentView(
            message: message, isGroupchatIncoming: false, actionSenderName: "Bob", loadsIncomingImagesOnSight: false, transferStatus: nil,
            sendState: nil, sentFiles: [:], highlight: highlight
        )
    }

    /// A message's HTML can leave a line separator at a paragraph's start.
    @Test(arguments: [
        (before: "(", line: 0), (before: "👨‍👩‍👧e\u{301}(", line: 0), (before: "One\nTwo\n(", line: 2), (before: "\n\nOne\n\n(", line: 4),
        (before: "One\r\n(", line: 1), (before: "One\u{2028}\u{2028}(", line: 2), (before: "One\n\u{2028}(", line: 2),
        (before: "One\n\u{2028}\n(", line: 3), (before: "%@ %d%% **(", line: 0)
    ])
    func `the pointing hand is where the link is drawn`(before: String, line: Int) throws {
        let text = MessageLinks.linked(before + Self.link + ")\nand after")
        let window = Self.show(text, size: Self.size(of: text))
        let rects = try #require(Self.pointerViews(in: window).first).linkRects

        let rect = try #require(rects.first)

        let lineBefore = before.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last.map(String.init) ?? ""
        #expect(rects.count == 1)
        #expect(Int(rect.midY / Self.size(of: "A").height) == line)
        #expect(abs(rect.minX - Self.size(of: AttributedString(lineBefore)).width) < 1)
        #expect(abs(rect.width - Self.size(of: AttributedString(Self.link)).width) < 1)
    }

    @Test func `a link that ends inside a character has the pointing hand`() {
        var link = AttributedString("x")
        link.link = URL(string: Self.link)
        let window = Self.show(AttributedString("See ") + link + AttributedString("\u{301} there"), size: CGSize(width: 200, height: 40))

        #expect(Self.pointerViews(in: window).flatMap(\.linkRects).count == 1)
    }

    @Test func `a link that wraps has the pointing hand on each of its lines`() throws {
        let text = MessageLinks.linked("See \(Self.link)/with/a/path/that/is/too/long/for/one/line and more")
        let window = Self.show(text, size: CGSize(width: 200, height: 200))

        let rects = try #require(Self.pointerViews(in: window).first).linkRects

        #expect(Set(rects.map(\.minY)).count > 1)
    }

    /// Joined in a single string, a text with this many links comes out empty.
    @Test func `a text full of links is drawn as it is, with the pointing hand over each`() {
        let text = MessageLinks.linked((0 ..< 500).map { "\(Self.link)/\($0)" }.joined(separator: "\n"))
        let width = CGSize(width: 1000, height: CGFloat.greatestFiniteMagnitude)

        let size = NSHostingController(rootView: Text(text, highlighting: nil)).sizeThatFits(in: width)

        #expect(size == NSHostingController(rootView: Text(text)).sizeThatFits(in: width))
        #expect(Self.pointerViews(in: Self.show(text, size: size)).flatMap(\.linkRects).count == 500)
    }

    @Test(arguments: [
        ("Look at \(link)", nil, 1), ("/me looks at \(link)", nil, 1), ("Nothing to open", nil, 0), ("Look at \(link)", "Look", 1)
    ])
    func `a message has the pointing hand over its links only`(body: String, highlight: String?, count: Int) {
        let window = showInWindow(Self.bubble(body, highlight: highlight))

        #expect(Self.pointerViews(in: window).flatMap(\.linkRects).count == count)
        #expect(Self.pointerViews(in: window).isEmpty == (count == 0))
    }

    @Test func `a message with a quote and no link has no view for the pointing hand`() {
        let window = showInWindow(Self.bubble("> Nothing\nto open", htmlBody: "<blockquote>Nothing</blockquote>to open"))

        #expect(Self.pointerViews(in: window).isEmpty)
    }

    @Test func `a text with links is drawn as it was, styles and highlights included`() throws {
        var text = MessageLinks.linked("Some code, bold words, and \(Self.link) to see")
        let code = try #require(text.range(of: "code"))
        text[code].backgroundColor = .gray
        let bold = try #require(text.range(of: "bold"))
        text[bold].inlinePresentationIntent = .stronglyEmphasized

        let drawn = try picture(of: Text(text, highlighting: "words"))

        #expect(try drawn == picture(of: Text(highlightingMatches(of: "words", in: text))))
        #expect(try drawn != picture(of: Text(text)))
    }

    /// A window counts from its bottom, so the first line lies in its upper half, whichever way up the pointer's view
    /// counts.
    @Test func `the pointing hand is on the line of the window that shows the link`() throws {
        let text = MessageLinks.linked("Look at \(Self.link)\nand\nthen\nmore")
        let size = Self.size(of: text)
        let window = Self.show(text, size: size)
        let view = try #require(Self.pointerViews(in: window).first)

        let rect = try view.convert(#require(view.linkRects.first), to: nil)

        #expect(rect.minY > size.height / 2)
    }

    @Test func `each link of a message with a quote has the pointing hand`() throws {
        let window = showInWindow(Self.bubble("> See \(Self.link)\nThen \(Self.link)/2", htmlBody: "<blockquote>See \(Self.link)</blockquote>Then \(Self.link)/2"))

        let rects = Self.pointerViews(in: window).flatMap(\.linkRects)
        try #require(rects.count == 2)
        #expect(rects[1].minY >= rects[0].maxY)
        // The quote's text stands in from its bar.
        #expect(rects[0].minX - Self.size(of: "See ").width > rects[1].minX - Self.size(of: "Then ").width + 1)
    }

    /// The text below opens links, selects, and has the menu.
    @Test(arguments: [
        (NSEvent.EventType.mouseMoved, true), (.cursorUpdate, true), (.leftMouseDown, false), (.leftMouseDragged, false), (.leftMouseUp, false),
        (.rightMouseDown, false), (.scrollWheel, false)
    ])
    func `only the pointer's moves over a link reach the view above the text`(event: NSEvent.EventType, isTaken: Bool) throws {
        let window = showInWindow(Self.bubble("Look at \(Self.link)"))
        let content = try #require(window.contentView)
        let view = try #require(Self.pointerViews(in: window).first)
        let link = try #require(view.linkRects.first)
        view.currentEventType = { event }
        func hit(_ point: NSPoint) -> NSView? {
            content.hitTest(content.convert(view.convert(point, to: nil), from: nil))
        }

        let overLink = try #require(hit(NSPoint(x: link.midX, y: link.midY)))

        #expect((overLink === view) == isTaken)
        #expect(overLink !== content)
        #expect(hit(NSPoint(x: link.minX - 10, y: link.midY)) !== view)
    }

    private final class RecordingPointerView: LinkPointerView {
        private(set) var cursorRects: [CGRect] = []

        override func addCursorRect(_ rect: NSRect, cursor: NSCursor) {
            #expect(cursor == .pointingHand)
            cursorRects.append(rect)
        }
    }

    private final class RecordingWindow: NSWindow {
        private(set) var invalidated: [NSView] = []

        override func invalidateCursorRects(for view: NSView) {
            invalidated.append(view)
            super.invalidateCursorRects(for: view)
        }
    }

    @Test func `the pointing hand follows the links, and stays inside what a scroll view shows of them`() {
        let window = RecordingWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let view = RecordingPointerView(frame: NSRect(x: 0, y: 0, width: 200, height: 300))
        scrollView.documentView = view
        window.contentView = scrollView

        view.linkRects = [CGRect(x: 10, y: 20, width: 50, height: 15), CGRect(x: 10, y: 90, width: 50, height: 20), CGRect(x: 10, y: 150, width: 50, height: 15)]
        view.resetCursorRects()

        #expect(window.invalidated.contains(view))
        #expect(view.cursorRects == [CGRect(x: 10, y: 20, width: 50, height: 15), CGRect(x: 10, y: 90, width: 50, height: 10)])
    }
}
