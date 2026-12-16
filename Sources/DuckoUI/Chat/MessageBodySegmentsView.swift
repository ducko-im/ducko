import SwiftUI

/// A styled message body: its text, code blocks and quotes, each quote drawn beside a bar.
struct MessageBodySegmentsView: View {
    let segments: [MessageBodySegment]
    let isOutgoing: Bool
    /// A search's text, whose occurrences in the message's text are highlighted.
    let highlight: String?

    /// Derived from the text color, since the accent color would vanish on a sent message's bubble.
    private var quoteBar: Color {
        Palette.bubbleText(isOutgoing: isOutgoing).opacity(0.45)
    }

    var body: some View {
        ForEach(segments.enumerated(), id: \.offset) { _, segment in
            switch segment {
            case let .text(text):
                Self.text(text, isOutgoing: isOutgoing, highlight: highlight)
            case let .codeBlock(code):
                CodeBlockView(code: code, tint: Palette.codeTint(isOutgoing: isOutgoing), highlight: highlight)
            case let .quote(quoted):
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(quoteBar)
                        .frame(width: 3)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        MessageBodySegmentsView(segments: quoted, isOutgoing: isOutgoing, highlight: highlight)
                    }
                }
                // Without this, the stack hands the bar whatever height it is offered, and a long quote is cut short to that
                // height.
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// A text segment with its code tinted.
    static func text(_ text: AttributedString, isOutgoing: Bool, highlight: String?) -> Text {
        var text = text
        for range in MessageBodySegment.codeRanges(in: text) {
            text[range].backgroundColor = Palette.codeTint(isOutgoing: isOutgoing)
        }
        return Text(text, highlighting: highlight)
    }
}
