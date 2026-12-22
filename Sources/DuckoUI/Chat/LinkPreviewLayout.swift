import SwiftUI

/// Stacks a link preview's card on what the bubble shows below it, if anything. The bubble is as wide as the content
/// below asks for, though never narrower than `minWidth` where that much is offered, and the card fills that width.
struct LinkPreviewLayout: Layout {
    static let minWidth: CGFloat = 264

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = width(proposal: proposal, subviews: subviews)
        let height = subviews.indices.reduce(0) { height, index in
            height + subviews[index].sizeThatFits(self.proposal(at: index, width: width, proposal: proposal)).height
        }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = width(proposal: proposal, subviews: subviews)
        var y = bounds.minY
        for index in subviews.indices {
            let subviewProposal = self.proposal(at: index, width: width, proposal: proposal)
            subviews[index].place(at: CGPoint(x: bounds.minX, y: y), proposal: subviewProposal)
            y += subviews[index].sizeThatFits(subviewProposal).height
        }
    }

    private func width(proposal: ProposedViewSize, subviews: Subviews) -> CGFloat {
        let content = subviews.dropFirst().map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)).width }
        return min(content.reduce(Self.minWidth, max), proposal.width ?? .infinity)
    }

    /// The content below the card is offered what the bubble is, so that it wraps as it does in a bubble without a
    /// preview.
    private func proposal(at index: Int, width: CGFloat, proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: index == 0 ? width : proposal.width, height: nil)
    }
}
