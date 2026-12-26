import SwiftUI

/// Places a message's reaction chips at its bubble's lower edge, or on an image that shares its bubble with others, a
/// little in from the leading edge. Chips too wide for that start at the message's own side of the chat and run on toward
/// the middle. The subviews are the bubble or image and, when there are reactions, the chips.
struct ReactionEdgeLayout: Layout {
    let place: ReactionChips.Place
    let isOutgoing: Bool
    /// Whether the chips start at the edge of the image drawn in the first subview, which can be narrower than its frame.
    let startsAtImage: Bool

    private struct Arrangement {
        let bubbleX: CGFloat
        let chips: CGPoint
        let size: CGSize
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count > 1 else { return subviews[0].sizeThatFits(proposal) }
        return arrangement(proposal: proposal, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count > 1 else {
            subviews[0].place(at: bounds.origin, proposal: proposal)
            return
        }
        let arrangement = arrangement(proposal: proposal, subviews: subviews)
        subviews[0].place(at: CGPoint(x: bounds.minX + arrangement.bubbleX, y: bounds.minY), proposal: bubbleProposal(proposal))
        subviews[1].place(
            at: CGPoint(x: bounds.minX + arrangement.chips.x, y: bounds.minY + arrangement.chips.y), proposal: chipsProposal(proposal)
        )
    }

    private func arrangement(proposal: ProposedViewSize, subviews: Subviews) -> Arrangement {
        let dimensions = subviews[0].dimensions(in: bubbleProposal(proposal))
        let bubble = CGSize(width: dimensions.width, height: dimensions.height)
        let chips = subviews[1].sizeThatFits(chipsProposal(proposal))
        let width = max(bubble.width, chips.width + 2 * place.inset)
        let start = startsAtImage ? dimensions[.imageLeading] : 0
        let bubbleX = isOutgoing ? width - bubble.width : 0
        let chipsX = if start + chips.width + 2 * place.inset <= bubble.width {
            bubbleX + start + place.inset
        } else {
            isOutgoing ? width - place.inset - chips.width : place.inset
        }
        return Arrangement(
            bubbleX: bubbleX, chips: CGPoint(x: chipsX, y: bubble.height + place.overhang - ReactionChip.height - place.bottomMargin),
            size: CGSize(width: width, height: bubble.height + place.overhang)
        )
    }

    private func bubbleProposal(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: proposal.width, height: proposal.height.map { max(0, $0 - place.overhang) })
    }

    private func chipsProposal(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: proposal.width.map { max(0, $0 - 2 * place.inset) }, height: nil)
    }
}

extension HorizontalAlignment {
    private enum ImageLeading: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context[.leading]
        }
    }

    /// The leading edge of a saved image that is narrower than the frame it is drawn in.
    static let imageLeading = HorizontalAlignment(ImageLeading.self)
}
