import SwiftUI

/// Lets a vertical scroll view be as tall as its content, up to `maximum`, and shrink down to `minimum` where there is less
/// room. A scroll view by itself takes all the height it is offered.
struct HeightLimit: Layout {
    let minimum: CGFloat
    let maximum: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        guard let content = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) else { return .zero }
        let height = min(content.height, maximum)
        return CGSize(width: proposal.width ?? content.width, height: min(height, max(proposal.height ?? height, minimum)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
