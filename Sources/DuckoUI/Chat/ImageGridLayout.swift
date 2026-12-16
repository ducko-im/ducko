import SwiftUI

/// Lays a grid's tiles out two to a line, square, the first spanning its line when the count is odd. The grid takes the
/// width it is offered, up to an image's largest, so it fits a narrow window as a file's bubble does.
struct ImageGridLayout: Layout {
    static let spacing: CGFloat = 3

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = min(max(proposal.width ?? AttachmentView.maxImageSize, 0), AttachmentView.maxImageSize)
        return CGSize(width: width, height: Self.frames(count: subviews.count, width: width).last?.maxY ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, Self.frames(count: subviews.count, width: bounds.width)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    /// Each tile's frame, in order. A tile that spans its line is a little over half as tall as it is wide, so it does
    /// not tower over the others.
    static func frames(count: Int, width: CGFloat) -> [CGRect] {
        let side = (width - spacing) / 2
        var frames: [CGRect] = []
        var top: CGFloat = 0
        if !count.isMultiple(of: 2) {
            let height = width / 2 * 1.15
            frames.append(CGRect(x: 0, y: 0, width: width, height: height))
            top = height + spacing
        }
        while frames.count < count {
            frames.append(CGRect(x: 0, y: top, width: side, height: side))
            frames.append(CGRect(x: side + spacing, y: top, width: side, height: side))
            top += side + spacing
        }
        return frames
    }
}
