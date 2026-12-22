import SwiftUI

/// Places a bubble's metadata in its bottom trailing corner: beside the last line of its text when the metadata fits
/// there, and on a line of its own below the content otherwise.
///
/// With `besideLastLine`, the subviews are a probe, the text, and the metadata. The probe is the same text, broken into
/// the same lines and followed by the metadata's reserve: when it is no taller than the text alone, the metadata fits
/// after the last line. Otherwise the subviews are the content and the metadata.
struct BubbleCornerLayout: Layout {
    /// Whether the content is one text the metadata may sit beside, given with its probe.
    let besideLastLine: Bool
    /// The least width to take where that much is offered, so the metadata reaches the corner of a bubble that is wider
    /// than its text.
    var minWidth: CGFloat = 0

    private static let lineSpacing: CGFloat = 2

    private struct Sizes {
        let content: CGSize
        let metadata: CGSize
        let fitsBeside: Bool

        func size(minWidth: CGFloat) -> CGSize {
            CGSize(
                width: max(content.width, metadata.width, minWidth),
                height: fitsBeside ? content.height : content.height + lineSpacing + metadata.height
            )
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        sizes(proposal: proposal, subviews: subviews).size(minWidth: min(minWidth, proposal.width ?? minWidth))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = sizes(proposal: proposal, subviews: subviews)
        let contentProposal = ProposedViewSize(width: proposal.width, height: nil)
        if besideLastLine {
            subviews[0].place(at: bounds.origin, proposal: contentProposal)
        }
        subviews[contentIndex].place(at: bounds.origin, proposal: contentProposal)
        subviews[metadataIndex].place(
            at: CGPoint(x: bounds.maxX - sizes.metadata.width, y: bounds.maxY - sizes.metadata.height),
            proposal: .unspecified
        )
    }

    private var contentIndex: Int {
        besideLastLine ? 1 : 0
    }

    private var metadataIndex: Int {
        besideLastLine ? 2 : 1
    }

    private func sizes(proposal: ProposedViewSize, subviews: Subviews) -> Sizes {
        let contentProposal = ProposedViewSize(width: proposal.width, height: nil)
        let content = subviews[contentIndex].sizeThatFits(contentProposal)
        let metadata = subviews[metadataIndex].sizeThatFits(.unspecified)
        guard besideLastLine else { return Sizes(content: content, metadata: metadata, fitsBeside: false) }
        let probe = subviews[0].sizeThatFits(contentProposal)
        guard probe.height <= content.height else { return Sizes(content: content, metadata: metadata, fitsBeside: false) }
        // The probe's last line runs on to the reserve's end, which is where the metadata ends.
        return Sizes(content: CGSize(width: max(content.width, probe.width), height: content.height), metadata: metadata, fitsBeside: true)
    }
}
