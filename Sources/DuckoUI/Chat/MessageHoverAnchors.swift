import SwiftUI

/// Where a message's bubble and the problem mark beside it are drawn, which its hover bar stands beside. The view around
/// them also holds the message's other parts, such as reactions wider than the bubble.
struct MessageHoverAnchors {
    var bubble: Anchor<CGRect>?
    var mark: Anchor<CGRect>?

    struct Key: PreferenceKey {
        static let defaultValue = MessageHoverAnchors()

        static func reduce(value: inout MessageHoverAnchors, nextValue: () -> MessageHoverAnchors) {
            let next = nextValue()
            value.bubble = value.bubble ?? next.bubble
            value.mark = value.mark ?? next.mark
        }
    }
}

extension View {
    /// Has the message's hover bar stand beside this view. With `keepsImage`, a saved image within that reported itself
    /// stays the one, since it can be narrower than the frame it is drawn in.
    func messageHoverAnchor(keepsImage: Bool = false) -> some View {
        transformAnchorPreference(key: MessageHoverAnchors.Key.self, value: .bounds) { anchors, bounds in
            if !keepsImage || anchors.bubble == nil {
                anchors.bubble = bounds
            }
        }
    }
}
