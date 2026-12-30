import SwiftUI

/// The tabs, scrolling sideways when they don't fit, with a menu of those not fully in view. Dragging a tab moves it.
/// Holds the scroll and drag state apart from `ChatTabBarView`, so neither scrolling nor moving the pointer measures the
/// names again.
struct ChatTabStrip: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let container: ChatContainerState
    let layout: ChatTabLayout
    /// The account-disambiguation labels of the tabs that need one.
    let accountLabels: [ConversationKey: String]
    @State private var scrollPosition = ScrollPosition()
    /// Where the bar is scrolled to right now, however it got there.
    @State private var offset: CGFloat = 0
    /// Held by the gesture, so it is gone however the drag ends: `onEnded` is not called for a cancelled one, as when
    /// the app hides.
    @GestureState private var press: ChatTabLayout.Press?
    /// The tab dragged last. It stays above the others, which it still covers when it is released.
    @State private var topKey: ConversationKey?
    @State private var isTouched = false

    private static let dragDistance: CGFloat = 3
    /// How long a finger rests on a tab before it moves the tab rather than the bar. Shorter than the hold that opens the
    /// tab's menu.
    private static let touchDragHold = 0.2
    private let fadeWidth: CGFloat = 22
    private let viewportSpace = NamedCoordinateSpace.named("chat-tab-viewport")

    /// The drag in progress, which is over once its tab is gone.
    private var drag: ChatTabLayout.Drag? {
        guard case let .dragging(drag) = press, layout.holds(drag.key) else { return nil }
        return drag
    }

    /// Where the dragged tab belongs, while that is not where it is.
    private var newIndex: Int? {
        guard let drag, let index = layout.index(of: drag, at: offset), layout.tabs[index].key != drag.key else { return nil }
        return index
    }

    private var edgeStep: CGFloat {
        drag.map { layout.edgeStep(for: $0, at: offset) } ?? 0
    }

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal) {
                chips
            }
            .scrollPosition($scrollPosition)
            // `.hidden` still draws the scroll bar for a user who set scroll bars to always show.
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, newOffset in
                offset = newOffset
            }
            // Without a container, SwiftUI merges a lone chip into the bar, which then reads as a single button. VoiceOver
            // and UI automation could no longer reach the tab or its `chat-tab-<jid>` identifier.
            .containerAccessibilityIdentifier("chat-tab-bar")
            .coordinateSpace(viewportSpace)
            .frame(width: layout.viewportWidth)
            .mask { edgeFade }

            if layout.scrolls {
                Spacer(minLength: 0)
                overflowMenu
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background { edgeScroller }
        .onWindowTouched { isTouched = $0 }
        .onChange(of: drag?.key) { _, key in
            if let key { topKey = key }
        }
        .onChange(of: newIndex) { moveDraggedTab() }
        .onAppear { revealSelectedTab() }
        .onChange(of: container.revealRequests) { revealSelectedTab() }
        .onChange(of: container.selectedKey) { revealSelectedTab() }
        .onChange(of: layout) { oldLayout, _ in layoutChanged(from: oldLayout) }
    }

    /// Each chip is placed by an offset rather than by a stack, so every tab's place comes from the layout alone.
    private var chips: some View {
        let order = layout.tabs.map(\.key)
        let sharedAddresses = layout.sharedAddresses
        let drag = drag
        return ZStack(alignment: .leading) {
            ForEach(layout.tabs, id: \.key) { tab in
                let isDragged = tab.key == drag?.key
                let glide: Animation? = isDragged || reduceMotion ? nil : .easeInOut(duration: 0.2)
                dragging(tab.key, ChatTabChip(
                    key: tab.key,
                    state: container.state(for: tab.key),
                    isSelected: container.selectedKey == tab.key,
                    width: tab.width,
                    accountLabel: accountLabels[tab.key],
                    sharesAddress: sharedAddresses.contains(tab.key.jid),
                    isLifted: isDragged,
                    allowsHover: drag == nil,
                    isTouched: isTouched,
                    onSelect: {
                        // A drag released over its tab also clicks it, before `press` resets.
                        if drag == nil { container.select(tab.key) }
                    },
                    onClose: { container.close(tab.key) },
                    moveLeft: moveAction(for: tab.key, by: -1),
                    moveRight: moveAction(for: tab.key, by: 1)
                ))
                // Moves the chip as one. Without it, a close button that appears during a glide is drawn where
                // the glide ends.
                .geometryGroup()
                .offset(x: layout.leadingX(of: tab, at: offset, during: drag))
                // Closing a tab can shorten the scrolled bar, which moves its offset at once. A glide would lag behind.
                .transaction(value: order.count) { $0.animation = nil }
                .animation(glide, value: order)
                // Also takes the released tab from the pointer to its place.
                .animation(glide, value: drag?.key)
                .zIndex(tab.key == topKey ? 1 : 0)
            }
        }
        .frame(width: layout.contentWidth, alignment: .leading)
        .frame(maxHeight: .infinity)
    }

    private var edgeFade: some View {
        let hiddenEdges = layout.hiddenEdges(at: offset)
        return HStack(spacing: 0) {
            LinearGradient(
                colors: [hiddenEdges.contains(.leading) ? .clear : .black, .black],
                startPoint: .leading, endPoint: .trailing
            )
            .frame(width: fadeWidth)
            Color.black
            LinearGradient(
                colors: [.black, hiddenEdges.contains(.trailing) ? .clear : .black],
                startPoint: .leading, endPoint: .trailing
            )
            .frame(width: fadeWidth)
        }
    }

    private func title(of key: ConversationKey) -> String {
        AccountIndicator.tabTitle(name: container.state(for: key)?.displayName ?? key.jid, accountLabel: accountLabels[key])
    }

    /// The unread messages of the tabs whose own count is out of view.
    private var hiddenUnreadCount: Int {
        layout.tabs(hiding: ChatTabChip.leadingSlotRange, at: offset, during: drag).reduce(0) { $0 + container.badgedUnreadCount(of: $1) }
    }

    private var overflowMenu: some View {
        let unreadCount = hiddenUnreadCount
        return Menu {
            ForEach(layout.tabsNotFullyInView(at: offset), id: \.self) { key in
                Button(title(of: key)) {
                    container.select(key)
                }
                .badge(container.badgedUnreadCount(of: key))
            }
        } label: {
            // On the menu itself, the label would leave the symbol's own "go down" beside it.
            Image(systemName: "chevron.down")
                .accessibilityLabel("More Tabs")
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        // `.borderless` draws an AppKit pop-up button, which is less tall than the label asks for.
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityValue(unreadCount > 0 ? ConversationActivitySlot.unreadDescription(unreadCount) : "")
        .accessibilityIdentifier("chat-tab-overflow")
        .overlay(alignment: .topLeading) {
            if unreadCount > 0 {
                overflowBadge(unreadCount)
            }
        }
        // Room for the count, which reaches past the button.
        .padding(.trailing, 4)
    }

    /// Starts beside the arrow and grows away from it.
    private func overflowBadge(_ count: Int) -> some View {
        Text(ConversationActivitySlot.badgeText(count))
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 3)
            .frame(minWidth: 14, minHeight: 14)
            .background(.red, in: .capsule)
            .fixedSize()
            .offset(x: 15, y: -3)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// Scrolls for as long as the dragged tab is held at an edge, also while the pointer rests there.
    private var edgeScroller: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: edgeStep == 0)) { timeline in
            Color.clear
                .onChange(of: timeline.date) {
                    guard edgeStep != 0 else { return }
                    scrollPosition.scrollTo(x: offset + edgeStep)
                }
        }
    }

    // MARK: - Moving tabs

    /// The pointer drags the tab at once. A finger does so after a short hold, since a swipe scrolls the bar. The gestures are
    /// simultaneous because the chip is a button, which would keep a plain one from starting.
    @ContentBuilder
    private func dragging(_ key: ConversationKey, _ chip: ChatTabChip) -> some View {
        if #available(macOS 27, *) {
            chip
                .simultaneousGesture(
                    DragGesture(minimumDistance: Self.dragDistance, coordinateSpace: viewportSpace, inputKinds: .all.subtracting(.directTouch))
                        .updating($press) { value, press, _ in continueDrag(of: key, with: value, in: &press) }
                )
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: Self.touchDragHold, inputKinds: .directTouch)
                        .sequenced(before: DragGesture(minimumDistance: Self.dragDistance, coordinateSpace: viewportSpace, inputKinds: .directTouch))
                        .updating($press) { value, press, _ in
                            guard case let .second(_, drag?) = value else { return }
                            continueDrag(of: key, with: drag, in: &press)
                        }
                )
        } else {
            chip.simultaneousGesture(
                DragGesture(minimumDistance: Self.dragDistance, coordinateSpace: viewportSpace)
                    .updating($press) { value, press, _ in continueDrag(of: key, with: value, in: &press) }
            )
        }
    }

    private func continueDrag(of key: ConversationKey, with value: DragGesture.Value, in press: inout ChatTabLayout.Press?) {
        // A drag that starts on the close button would freeze the chip on screen while its tab moves. A finger brings up
        // the button on the selected tab only.
        let closeButtonRange = isTouched && key != container.selectedKey ? nil : ChatTabChip.leadingSlotRange
        press = .continuing(press, to: value.location.x, ignoring: closeButtonRange) {
            layout.drag(of: key, from: value.startLocation.x, at: offset)
        }
    }

    private func moveDraggedTab() {
        guard let drag, let newIndex else { return }
        container.moveTab(drag.key, to: newIndex)
    }

    /// Nil where the tab can't move that way.
    private func moveAction(for key: ConversationKey, by offset: Int) -> (() -> Void)? {
        guard container.canMoveTab(key, by: offset) else { return nil }
        return { container.moveTab(key, by: offset) }
    }

    // MARK: - Keeping the selected tab in view

    private func layoutChanged(from oldLayout: ChatTabLayout) {
        scroll { layout.offset(keeping: $0, from: offset, after: oldLayout) }
    }

    private func revealSelectedTab() {
        scroll { layout.offset(revealing: $0, from: offset) }
    }

    /// Scrolls to the offset `target` gives for the selected tab, except during a drag.
    private func scroll(to target: (ConversationKey) -> CGFloat?) {
        guard drag == nil, let selectedKey = container.selectedKey, let target = target(selectedKey) else { return }
        // Not animated: names arriving during a glide would find the tab still out of view and leave it there.
        scrollPosition.scrollTo(x: target)
    }
}
