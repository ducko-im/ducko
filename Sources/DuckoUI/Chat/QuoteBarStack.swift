import SwiftUI

/// Quoted content beside a bar that tells it apart from the text around it.
struct QuoteBarStack<Content: View>: View {
    let bar: Color
    let spacing: CGFloat
    @ContentBuilder let content: Content

    var body: some View {
        HStack(spacing: spacing) {
            RoundedRectangle(cornerRadius: 1)
                .fill(bar)
                .frame(width: 3)
                .accessibilityHidden(true)

            content
        }
        // Without this, the stack hands the bar whatever height it is offered, and a long quote is cut short to that
        // height.
        .fixedSize(horizontal: false, vertical: true)
    }
}
