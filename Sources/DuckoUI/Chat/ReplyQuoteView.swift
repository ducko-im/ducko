import SwiftUI

/// The message a reply answers, beside a line that tells it apart from the reply's own text.
struct ReplyQuoteView: View {
    let quote: TranscriptRow.ReplyQuote
    /// Whether it stands on the accent color of a sent message's bubble.
    let isOnSentBubble: Bool

    var body: some View {
        QuoteBarStack(bar: Palette.replyQuoteLine(isOutgoing: isOnSentBubble), spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(quote.senderName)
                    .font(.caption2)
                    .bold()

                Text(quote.previewText)
                    .font(.caption)
                    .foregroundStyle(Palette.bubbleSecondaryText(isOutgoing: isOnSentBubble))
                    .lineLimit(2)
            }
        }
    }
}
