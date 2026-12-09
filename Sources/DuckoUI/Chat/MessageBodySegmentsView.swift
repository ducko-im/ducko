import SwiftUI

/// A styled message body: its text, code blocks and quotes, each quote drawn beside a bar.
struct MessageBodySegmentsView: View {
    let segments: [MessageBodySegment]
    let isOutgoing: Bool
    /// A search's text, whose occurrences in the message's text are highlighted.
    let highlight: String?

    /// Derived from the text color so code stands apart on either bubble color.
    private var codeTint: Color {
        Palette.bubbleText(isOutgoing: isOutgoing).opacity(0.12)
    }

    /// Derived from the text color, since the accent color would vanish on a sent message's bubble.
    private var quoteBar: Color {
        Palette.bubbleText(isOutgoing: isOutgoing).opacity(0.45)
    }

    var body: some View {
        ForEach(segments.enumerated(), id: \.offset) { _, segment in
            switch segment {
            case let .text(text):
                Text(tintingCode(in: text), highlighting: highlight)
            case let .codeBlock(code):
                CodeBlockView(code: code, tint: codeTint, highlight: highlight)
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

    private func tintingCode(in text: AttributedString) -> AttributedString {
        var text = text
        for range in MessageBodySegment.codeRanges(in: text) {
            text[range].backgroundColor = codeTint
        }
        return text
    }
}
