import AppKit
import SwiftUI

/// Marks a link's runs in the layout of a text.
private struct LinkMark: TextAttribute {}

extension Text {
    /// `text`, with its links marked for `linkPointer(hasLinks:)`.
    init(markingLinksIn text: AttributedString) {
        let pieces = text.runs[\.link].map { link, range in
            let piece = Text(AttributedString(text[range]))
            return link == nil ? piece : piece.customAttribute(LinkMark())
        }
        self = pieces.isEmpty ? Text(text) : Self.joined(pieces[...])
    }

    /// `pieces`, of which there is at least one, as one text. Each step joins two, because a single string with hundreds of
    /// them comes out empty.
    private static func joined(_ pieces: ArraySlice<Text>) -> Text {
        guard pieces.count > 1 else { return pieces[pieces.startIndex] }
        let middle = pieces.startIndex + pieces.count / 2
        return Text("\(joined(pieces[..<middle]))\(joined(pieces[middle...]))")
    }
}

extension View {
    /// Shows the pointing hand over the marked links of the texts in this view. The system view that makes a text
    /// selectable shows its text cursor over links too, whatever `pointerStyle` the text has. A view without links gets
    /// no overlay, since SwiftUI builds it again on each step of a scroll.
    @ContentBuilder
    func linkPointer(hasLinks: Bool) -> some View {
        if hasLinks {
            overlayPreferenceValue(Text.LayoutKey.self) { texts in
                GeometryReader { geometry in
                    LinkPointer(linkRects: texts.flatMap { text in
                        let origin = geometry[text.origin]
                        return text.layout.linkRects.map { $0.offsetBy(dx: origin.x, dy: origin.y) }
                    })
                }
            }
        } else {
            self
        }
    }
}

private extension Text.Layout {
    var linkRects: [CGRect] {
        flatMap { line in
            line.filter { $0[LinkMark.self] != nil }.map(\.typographicBounds.rect)
        }
    }
}

private struct LinkPointer: NSViewRepresentable {
    let linkRects: [CGRect]

    func makeNSView(context _: Context) -> LinkPointerView {
        LinkPointerView()
    }

    func updateNSView(_ view: LinkPointerView, context _: Context) {
        view.linkRects = linkRects
    }
}

/// Lies over a message's text and is there for the pointer's moves over a link only. Clicks and drags go to the text
/// below, which opens links and selects.
class LinkPointerView: NSView {
    var linkRects: [CGRect] = [] {
        didSet {
            guard linkRects != oldValue else { return }
            window?.invalidateCursorRects(for: self)
        }
    }

    var currentEventType: () -> NSEvent.EventType? = { NSApp.currentEvent?.type }

    override var isFlipped: Bool {
        true
    }

    override func resetCursorRects() {
        // Nothing else keeps the cursor rects inside the scroll view that shows this view.
        for rect in linkRects.map(visibleRect.intersection) where !rect.isEmpty {
            addCursorRect(rect, cursor: .pointingHand)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        switch currentEventType() {
        case .mouseMoved, .mouseEntered, .mouseExited, .cursorUpdate:
            let location = convert(point, from: superview)
            return linkRects.contains { $0.contains(location) } ? self : nil
        default:
            return nil
        }
    }
}
