import SwiftUI

/// Places an image tile's reaction chips and its time at the tile's lower edge, on one line, so the chips line up with those
/// of the tile beside it. Only on a tile too narrow for that do the chips stand above the time. The subviews are the chips
/// and the time, either of which can be missing.
struct ImageFooterLayout: Layout {
    let hasTime: Bool

    private struct Arrangement {
        var chips = CGRect.zero
        var time = CGRect.zero
        /// The widths the chips and the time were offered. Offered only what they took, either could choose a narrower form.
        var chipsRoom: CGFloat = 0
        var timeRoom: CGFloat = 0
        var size = CGSize.zero
    }

    private static let place = ReactionChips.Place.image
    /// How far the chips can reach into the margin the time keeps around itself.
    private static let overlap: CGFloat = 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(proposal: proposal, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arrangement = arrangement(proposal: proposal, subviews: subviews)
        let (chips, time) = parts(of: subviews)
        chips?.place(at: arrangement.chips.offsetBy(dx: bounds.minX, dy: bounds.minY).origin, proposal: ProposedViewSize(width: arrangement.chipsRoom, height: nil))
        time?.place(at: arrangement.time.offsetBy(dx: bounds.minX, dy: bounds.minY).origin, proposal: ProposedViewSize(width: arrangement.timeRoom, height: nil))
    }

    private func parts(of subviews: Subviews) -> (chips: LayoutSubview?, time: LayoutSubview?) {
        (subviews.count > (hasTime ? 1 : 0) ? subviews.first : nil, hasTime ? subviews.last : nil)
    }

    private func arrangement(proposal: ProposedViewSize, subviews: Subviews) -> Arrangement {
        let (chips, time) = parts(of: subviews)
        if let chips, let time, let shared = sharedLine(chips: chips, time: time, width: proposal.width) { return shared }

        let inset = Self.place.inset
        let width = proposal.width ?? (chips.map { inset + $0.sizeThatFits(.unspecified).width } ?? time?.sizeThatFits(.unspecified).width ?? 0)
        var arrangement = Arrangement(chipsRoom: max(0, width - 2 * inset), timeRoom: width, size: CGSize(width: width, height: 0))
        if let chips {
            arrangement.chips = CGRect(origin: CGPoint(x: inset, y: 0), size: chips.sizeThatFits(ProposedViewSize(width: arrangement.chipsRoom, height: nil)))
            // The time below keeps a margin of its own.
            arrangement.size.height = arrangement.chips.height + (time == nil ? Self.place.bottomMargin : 0)
        }
        if let time {
            let size = time.sizeThatFits(ProposedViewSize(width: arrangement.timeRoom, height: nil))
            arrangement.time = CGRect(origin: CGPoint(x: width - size.width, y: arrangement.size.height), size: size)
            arrangement.size.height += size.height
        }
        return arrangement
    }

    /// The chips and the time on one line. The chips take the room the time leaves them when it keeps its smaller margin,
    /// with the rest of them behind "+N". The time gives way further as far as it stays readable. Nil where that is not
    /// enough.
    private func sharedLine(chips: LayoutSubview, time: LayoutSubview, width proposedWidth: CGFloat?) -> Arrangement? {
        let inset = Self.place.inset
        let timeWidth = time.sizeThatFits(.unspecified).width
        let width = proposedWidth ?? inset + chips.sizeThatFits(.unspecified).width + timeWidth
        let slack = 2 * (ImageTimeStrip.margin - ImageTimeStrip.tightMargin) + Self.overlap
        let chipsRoom = max(0, width - inset - timeWidth + slack)
        let chipsSize = chips.sizeThatFits(ProposedViewSize(width: chipsRoom, height: nil))
        let timeRoom = width - inset - chipsSize.width + Self.overlap
        guard timeRoom > 0 else { return nil }
        let shownTime = time.dimensions(in: ProposedViewSize(width: timeRoom, height: nil))
        guard shownTime[explicit: .readableTime] != nil, shownTime.width <= timeRoom else { return nil }

        let height = max(chipsSize.height + Self.place.bottomMargin, shownTime.height)
        let chipsFrame = CGRect(origin: CGPoint(x: inset, y: height - Self.place.bottomMargin - chipsSize.height), size: chipsSize)
        return Arrangement(
            chips: chipsFrame,
            time: CGRect(
                x: width - shownTime.width, y: min(chipsFrame.midY - shownTime.height / 2, height - shownTime.height),
                width: shownTime.width, height: shownTime.height
            ),
            chipsRoom: chipsRoom, timeRoom: timeRoom,
            size: CGSize(width: width, height: height)
        )
    }
}
