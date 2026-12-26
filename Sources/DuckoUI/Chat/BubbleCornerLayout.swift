import SwiftUI

/// Places a bubble's metadata in its bottom trailing corner: beside the last line of its text when the metadata fits
/// there, and on a line of its own below the content otherwise.
///
/// With `besideLastLine`, the subviews are a probe, the text, and the metadata. The probe is the same text, broken into
/// the same lines and followed by the metadata's reserve: when it is no taller than the text alone, the metadata fits
/// after the last line. Otherwise the subviews are the content and the metadata.
///
/// With `hasQuote`, a reply's quote is the first subview in both cases. It stands above the content, and the bubble is at
/// least as wide as the quote.
struct BubbleCornerLayout: Layout {
    /// Whether the content is one text the metadata may sit beside, given with its probe.
    let besideLastLine: Bool
    var hasQuote = false
    /// The least width to take where that much is offered, so the metadata reaches the corner of a bubble that is wider
    /// than its text.
    var minWidth: CGFloat = 0

    static let quoteSpacing: CGFloat = 4
    private static let lineSpacing: CGFloat = 2

    private struct Sizes {
        let quote: CGSize?
        let content: CGSize
        let metadata: CGSize
        let fitsBeside: Bool

        func size(minWidth: CGFloat) -> CGSize {
            CGSize(
                width: max(quote?.width ?? 0, content.width, metadata.width, minWidth),
                height: contentY + (fitsBeside ? content.height : content.height + lineSpacing + metadata.height)
            )
        }

        var contentY: CGFloat {
            quote.map { $0.height + quoteSpacing } ?? 0
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        sizes(proposal: proposal, subviews: subviews).size(minWidth: min(minWidth, proposal.width ?? minWidth))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = sizes(proposal: proposal, subviews: subviews)
        let contentProposal = ProposedViewSize(width: proposal.width, height: nil)
        let contentOrigin = CGPoint(x: bounds.minX, y: bounds.minY + sizes.contentY)
        if hasQuote {
            subviews[0].place(at: bounds.origin, proposal: contentProposal)
        }
        if besideLastLine {
            subviews[probeIndex].place(at: contentOrigin, proposal: contentProposal)
        }
        subviews[contentIndex].place(at: contentOrigin, proposal: contentProposal)
        subviews[metadataIndex].place(
            at: CGPoint(x: bounds.maxX - sizes.metadata.width, y: bounds.maxY - sizes.metadata.height),
            proposal: .unspecified
        )
    }

    private var probeIndex: Int {
        hasQuote ? 1 : 0
    }

    private var contentIndex: Int {
        besideLastLine ? probeIndex + 1 : probeIndex
    }

    private var metadataIndex: Int {
        contentIndex + 1
    }

    private func sizes(proposal: ProposedViewSize, subviews: Subviews) -> Sizes {
        let contentProposal = ProposedViewSize(width: proposal.width, height: nil)
        let quote = hasQuote ? subviews[0].sizeThatFits(contentProposal) : nil
        let content = subviews[contentIndex].sizeThatFits(contentProposal)
        let metadata = subviews[metadataIndex].sizeThatFits(.unspecified)
        guard besideLastLine else { return Sizes(quote: quote, content: content, metadata: metadata, fitsBeside: false) }
        let probe = subviews[probeIndex].sizeThatFits(contentProposal)
        guard probe.height <= content.height else { return Sizes(quote: quote, content: content, metadata: metadata, fitsBeside: false) }
        // The probe's last line runs on to the reserve's end, which is where the metadata ends.
        let width = max(content.width, probe.width)
        return Sizes(quote: quote, content: CGSize(width: width, height: content.height), metadata: metadata, fitsBeside: true)
    }
}
