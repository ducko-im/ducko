import SwiftUI

/// Where the chat window's tabs sit in their bar, which of them are in view, and where a dragged one belongs.
///
/// Tab places are measured from the leading edge of the first tab. An offset is how far the bar is scrolled, and a
/// pointer's x is measured from the leading edge of the viewport.
struct ChatTabLayout: Equatable {
    struct Tab: Equatable {
        let key: ConversationKey
        let leadingX: CGFloat
        let width: CGFloat

        var trailingX: CGFloat {
            leadingX + width
        }
    }

    struct Drag: Equatable {
        let key: ConversationKey
        /// How far into the tab the pointer took hold of it.
        let grabOffset: CGFloat
        /// How far the tab stuck out of view at each edge when it was grabbed.
        fileprivate let leadingOverhang: CGFloat
        fileprivate let trailingOverhang: CGFloat
        fileprivate let startX: CGFloat
        var pointerX: CGFloat
    }

    /// What a press on a tab amounts to once the pointer has moved.
    enum Press: Equatable {
        case ignored
        case dragging(Drag)

        /// The press after the pointer moved to `pointerX`. It is ignored when it took hold of the tab in `ignoredRange`,
        /// or when `start` gives no drag. That is settled at the first move, while `press` is still nil, since the tabs
        /// can shift under a held pointer.
        static func continuing(
            _ press: Press?, to pointerX: CGFloat, ignoring ignoredRange: ClosedRange<CGFloat>?, start: () -> Drag?
        ) -> Press {
            var drag: Drag
            switch press {
            case .ignored:
                return .ignored
            case let .dragging(current):
                drag = current
            case nil:
                guard let started = start(), ignoredRange?.contains(started.grabOffset) != true else { return .ignored }
                drag = started
            }
            drag.pointerX = pointerX
            return .dragging(drag)
        }
    }

    /// Room to click a tab with a very short name beside its close button.
    private static let minTabWidth: CGFloat = 56
    /// Below this a shortened name is no longer usable, so the bar scrolls rather than shrinking tabs past legibility.
    private static let minShrunkWidth: CGFloat = 90
    /// Cap so one very long name can't crowd everything else out; a name wider than this truncates even when the bar
    /// has room.
    private static let maxTabWidth: CGFloat = 320
    private static let tabSpacing: CGFloat = 4
    /// Footprint reserved for the overflow menu while the bar scrolls.
    private static let controlWidth: CGFloat = 30
    /// A tab cut off by less than this counts as in view, since a scroll view rounds its offset to whole pixels.
    private static let viewTolerance: CGFloat = 1
    /// A mark closer than this to an edge with hidden tabs is all but lost in the fade. The leading slot of a tab that counts
    /// as in view is never that close.
    private static let fadedMargin: CGFloat = 3
    /// Shows a piece of the neighbor beside a revealed tab. A wide tab gets at most half of the room it leaves.
    private static let revealMargin: CGFloat = 26
    private static let edgeZone: CGFloat = 34
    /// How deep into an edge zone, and past the edge, a pointer still speeds up the scrolling.
    private static let maxEdgeDepth: CGFloat = 60

    /// The tabs in the order they were given.
    let tabs: [Tab]
    /// Whether the bar scrolls and shows the overflow menu, as it does once two or more tabs don't fit even at their
    /// smallest.
    let scrolls: Bool
    let viewportWidth: CGFloat

    var contentWidth: CGFloat {
        tabs.last?.trailingX ?? 0
    }

    private var maxOffset: CGFloat {
        scrolls ? contentWidth - viewportWidth : 0
    }

    /// `barWidth` is the room for the tabs and the overflow menu together. `naturalWidth` is the width that shows a
    /// tab's name in full; the layout applies the limits.
    init(keys: [ConversationKey], barWidth: CGFloat, naturalWidth: (ConversationKey) -> CGFloat) {
        let naturalWidths = keys.map { min(Self.maxTabWidth, max(Self.minTabWidth, naturalWidth($0))) }
        let smallestContent = naturalWidths.reduce(Self.gaps(keys.count)) { $0 + min($1, Self.minShrunkWidth) }
        self.scrolls = keys.count > 1 && barWidth > 0 && smallestContent > barWidth
        self.viewportWidth = max(0, scrolls ? barWidth - Self.controlWidth : barWidth)

        // A bar that scrolls has room for every tab, so only the limits apply.
        let cap = scrolls ? Self.maxTabWidth : Self.shrinkingCap(for: naturalWidths, budget: barWidth - Self.gaps(keys.count))
        self.tabs = Self.place(zip(keys, naturalWidths).map { ($0, min($1, cap)) })
    }

    /// The addresses open in several tabs, each under an account of its own.
    var sharedAddresses: Set<String> {
        Set(Dictionary(grouping: tabs, by: \.key.jid).filter { $0.value.count > 1 }.keys)
    }

    // MARK: - Scrolling

    func tabsNotFullyInView(at offset: CGFloat) -> [ConversationKey] {
        tabs.filter {
            $0.leadingX < offset - Self.viewTolerance || $0.trailingX > offset + viewportWidth + Self.viewTolerance
        }.map(\.key)
    }

    /// The tabs whose `slot`, a range from their leading edge, is out of view or all but lost in the fade at an edge. The
    /// dragged tab counts where it is held.
    func tabs(hiding slot: ClosedRange<CGFloat>, at offset: CGFloat, during drag: Drag? = nil) -> [ConversationKey] {
        let hiddenEdges = hiddenEdges(at: offset)
        return tabs.filter { tab in
            let leadingX = leadingX(of: tab, at: offset, during: drag) - offset
            let leading = leadingX + slot.lowerBound
            let trailing = leadingX + slot.upperBound
            return hiddenEdges.contains(.leading) && leading < Self.fadedMargin
                || hiddenEdges.contains(.trailing) && trailing > viewportWidth - Self.fadedMargin
        }.map(\.key)
    }

    /// The edges beyond which tabs are hidden.
    func hiddenEdges(at offset: CGFloat) -> HorizontalEdge.Set {
        var edges: HorizontalEdge.Set = []
        if offset > Self.viewTolerance { edges.insert(.leading) }
        if offset < maxOffset - Self.viewTolerance { edges.insert(.trailing) }
        return edges
    }

    /// The offset nearest to `offset` that shows the tab in full, provided it fits the viewport, with a margin beside it
    /// where there is more to scroll to. Nil for a tab the layout does not hold.
    func offset(revealing key: ConversationKey, from offset: CGFloat) -> CGFloat? {
        guard let tab = tab(for: key) else { return nil }
        let margin = min(Self.revealMargin, (viewportWidth - tab.width) / 2)
        let lowest = tab.trailingX + margin - viewportWidth
        let highest = tab.leadingX - margin
        return min(max(min(max(offset, lowest), highest), 0), maxOffset)
    }

    /// The offset that brings the tab back into view if `oldLayout` had it in view, as when late names change the widths
    /// or another tab closes. Nil for a tab the user scrolled away from, unless the room for the tabs changed, and for
    /// one the layout does not hold.
    func offset(keeping key: ConversationKey, from offset: CGFloat, after oldLayout: ChatTabLayout) -> CGFloat? {
        let wasInView = !oldLayout.tabsNotFullyInView(at: offset).contains(key)
        guard wasInView || oldLayout.viewportWidth != viewportWidth else { return nil }
        return self.offset(revealing: key, from: offset)
    }

    // MARK: - Dragging

    func holds(_ key: ConversationKey) -> Bool {
        tab(for: key) != nil
    }

    /// A drag that takes hold of the tab at `pointerX`. Nil for a tab the layout does not hold.
    func drag(of key: ConversationKey, from pointerX: CGFloat, at offset: CGFloat) -> Drag? {
        guard let tab = tab(for: key) else { return nil }
        return Drag(
            key: key,
            grabOffset: pointerX + offset - tab.leadingX,
            leadingOverhang: max(0, offset - tab.leadingX),
            trailingOverhang: max(0, tab.trailingX - offset - viewportWidth),
            startX: pointerX,
            pointerX: pointerX
        )
    }

    /// Where the tab is drawn: in its place, or where it is held if it is the dragged one.
    func leadingX(of tab: Tab, at offset: CGFloat, during drag: Drag?) -> CGFloat {
        guard let drag, drag.key == tab.key else { return tab.leadingX }
        return leadingX(of: drag, at: offset) ?? tab.leadingX
    }

    /// Where the dragged tab sits: under the pointer, but inside the content and no farther out of view than it was
    /// when grabbed. Nil once the layout no longer holds the tab.
    func leadingX(of drag: Drag, at offset: CGFloat) -> CGFloat? {
        guard let width = tab(for: drag.key)?.width else { return nil }
        // The tab may have shrunk since it was grabbed, and the pointer has to stay on it.
        let underPointer = drag.pointerX + offset - min(drag.grabOffset, width)
        let lowest = offset - drag.leadingOverhang
        let highest = offset + viewportWidth + drag.trailingOverhang - width
        let inView = min(max(underPointer, lowest), highest)
        return min(max(inView, 0), contentWidth - width)
    }

    /// The index the dragged tab belongs at. Nil once the layout no longer holds the tab.
    func index(of drag: Drag, at offset: CGFloat) -> Int? {
        guard let leadingX = leadingX(of: drag, at: offset) else { return nil }
        let others = Self.place(tabs.filter { $0.key != drag.key }.map { ($0.key, $0.width) })
        return others.count { $0.leadingX + ($0.width + Self.tabSpacing) / 2 < leadingX }
    }

    /// How far to scroll in one 60th of a second while the dragged tab is held where it is, negative toward the
    /// leading edge. Zero away from the edges, at the end of the content, and at an edge the pointer has not moved
    /// toward since the grab.
    func edgeStep(for drag: Drag, at offset: CGFloat) -> CGFloat {
        guard holds(drag.key) else { return 0 }
        if drag.pointerX < drag.startX {
            return -min(Self.stepLength(distanceToEdge: drag.pointerX), max(0, offset))
        }
        if drag.pointerX > drag.startX {
            return min(Self.stepLength(distanceToEdge: viewportWidth - drag.pointerX), max(0, maxOffset - offset))
        }
        return 0
    }

    /// Never less than a point inside the zone, since a scroll view rounds its offset to whole pixels and would not
    /// move for less.
    private static func stepLength(distanceToEdge: CGFloat) -> CGFloat {
        let depth = min(maxEdgeDepth, edgeZone - distanceToEdge)
        return depth > 0 ? 1 + depth / 8 : 0
    }

    // MARK: - Width math

    private func tab(for key: ConversationKey) -> Tab? {
        tabs.first { $0.key == key }
    }

    private static func place(_ widths: [(key: ConversationKey, width: CGFloat)]) -> [Tab] {
        var leadingX: CGFloat = 0
        return widths.map { key, width in
            defer { leadingX += width + tabSpacing }
            return Tab(key: key, leadingX: leadingX, width: width)
        }
    }

    /// Width consumed by the gaps between `count` tabs.
    private static func gaps(_ count: Int) -> CGFloat {
        CGFloat(max(0, count - 1)) * tabSpacing
    }

    /// The width that makes the tabs fit `budget`: short tabs keep their natural width while the longer ones share the
    /// remainder equally, so names are shown in full whenever there is room and truncated only when crowded.
    private static func shrinkingCap(for naturalWidths: [CGFloat], budget: CGFloat) -> CGFloat {
        var remaining = budget
        for (index, width) in naturalWidths.sorted().enumerated() {
            let share = remaining / CGFloat(naturalWidths.count - index)
            if width > share { return max(minShrunkWidth, share) }
            remaining -= width
        }
        return maxTabWidth
    }
}
