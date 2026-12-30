import CoreGraphics
import SwiftUI
import Testing
@testable import DuckoUI

struct ChatTabLayoutTests {
    private static let a = key("a")
    private static let b = key("b")
    private static let c = key("c")
    private static let d = key("d")
    private static let e = key("e")
    private static let f = key("f")

    private static func key(_ name: String) -> ConversationKey {
        ConversationKey(accountID: nil, jid: "\(name)@example.com")
    }

    /// Tabs a, b, c and so on with the given natural widths.
    private static func layout(_ naturalWidths: [CGFloat], barWidth: CGFloat) -> ChatTabLayout {
        let keys = "abcdefghi".prefix(naturalWidths.count).map { key(String($0)) }
        let widths = Dictionary(uniqueKeysWithValues: zip(keys, naturalWidths))
        return ChatTabLayout(keys: keys, barWidth: barWidth) { widths[$0] ?? 0 }
    }

    /// Six tabs of 100 points, starting every 104 points, in a viewport of 308: the content is 620 points wide, so the
    /// last offset is 312.
    private static let scrolling = layout([100, 100, 100, 100, 100, 100], barWidth: 338)

    /// Tabs at 0, 104, 308 and 402, ending at 552.
    private static let uneven = layout([100, 200, 90, 150], barWidth: 600)

    struct HiddenCase {
        let offset: CGFloat
        let hidden: [ConversationKey]
        let edges: HorizontalEdge.Set
    }

    struct SlotCase {
        let offset: CGFloat
        let hidden: [ConversationKey]
    }

    struct RevealCase {
        let key: ConversationKey
        let from: CGFloat
        let to: CGFloat
    }

    /// Where the bar goes to keep a tab in view when `oldLayout` gives way to `scrolling`, or nil when it stays.
    struct KeepCase {
        let key: ConversationKey
        let from: CGFloat
        let oldLayout: ChatTabLayout
        let to: CGFloat?
    }

    /// Where a dragged tab sits, and at which index, with the pointer at `pointerX`.
    struct DragCase {
        let pointerX: CGFloat
        var offset: CGFloat = 0
        let leadingX: CGFloat
        let index: Int
    }

    struct PartlyVisibleCase {
        let key: ConversationKey
        let grabX: CGFloat
        let moved: DragCase
    }

    struct EdgeStopCase {
        let pointerX: CGFloat
        let offset: CGFloat
        let step: CGFloat
    }

    // MARK: - Widths

    @Test func `tabs that fit keep their natural width within the limits`() {
        let layout = Self.layout([100, 400, 50], barWidth: 600)

        #expect(layout.tabs.map(\.key) == [Self.a, Self.b, Self.c])
        #expect(layout.tabs.map(\.width) == [100, 320, 56])
        #expect(layout.tabs.map(\.leadingX) == [0, 104, 428])
        #expect(layout.contentWidth == 484)
        #expect(layout.viewportWidth == 600)
        #expect(!layout.scrolls)
    }

    @Test func `crowded tabs shrink the longer names alike until the bar is full`() {
        let layout = Self.layout([300, 100, 200], barWidth: 400)

        #expect(layout.tabs.map(\.width) == [146, 100, 146])
        #expect(layout.contentWidth == 400)
        #expect(!layout.scrolls)
    }

    @Test func `the bar scrolls once the tabs would shrink below 90 points`() {
        let narrowest = Self.layout([200, 200, 200], barWidth: 278)
        #expect(narrowest.tabs.map(\.width) == [90, 90, 90])
        #expect(!narrowest.scrolls)

        #expect(Self.layout([200, 200, 200], barWidth: 277).scrolls)
    }

    @Test func `tabs narrower than 90 points leave their room to the longer names before the bar scrolls`() {
        let narrowest = Self.layout([60, 200, 70], barWidth: 228)
        #expect(narrowest.tabs.map(\.width) == [60, 90, 70])
        #expect(!narrowest.scrolls)

        #expect(Self.layout([60, 200, 70], barWidth: 227).scrolls)
    }

    @Test func `tabs keep their natural width within the limits while the bar scrolls`() {
        let layout = Self.layout([400, 50, 120, 100, 200], barWidth: 338)

        #expect(layout.scrolls)
        #expect(layout.viewportWidth == 308)
        #expect(layout.tabs.map(\.width) == [320, 56, 120, 100, 200])
        #expect(layout.contentWidth == 812)
    }

    @Test func `a bar without a size yet has an empty viewport and does not scroll`() {
        let layout = Self.layout([200, 200], barWidth: -24)

        #expect(layout.viewportWidth == 0)
        #expect(!layout.scrolls)
    }

    @Test func `an address is shared while it is open under several accounts, a room's private chat being one of its own`() {
        let (first, second) = (UUID(), UUID())
        let keys = [(first, "room@x"), (first, "bob@x"), (second, "room@x"), (first, "room@x/bob")].map(ConversationKey.init)

        #expect(ChatTabLayout(keys: keys, barWidth: 600) { _ in 100 }.sharedAddresses == ["room@x"])
        #expect(Self.uneven.sharedAddresses.isEmpty)
    }

    // MARK: - Scrolling

    @Test(arguments: [
        SlotCase(offset: 0, hidden: [d, e, f]),
        // The slot of tab d ends at 332, which is 3 points before the trailing edge for an offset of 27.
        SlotCase(offset: 26, hidden: [a, d, e, f]),
        SlotCase(offset: 27, hidden: [a, e, f]),
        // The slot of tab b starts at 108, which is 3 points after the leading edge for an offset of 105.
        SlotCase(offset: 105, hidden: [a, e, f]),
        SlotCase(offset: 106, hidden: [a, b, e, f]),
        SlotCase(offset: 312, hidden: [a, b, c])
    ])
    func `a tab's mark is hidden once it is cut off or lost in the fade, also while the rest of the tab is in view`(slot: SlotCase) {
        #expect(Self.scrolling.tabs(hiding: 4 ... 20, at: slot.offset) == slot.hidden)
    }

    /// The menu lists the tabs not fully in view, so its button must not count one it leaves out.
    @MainActor @Test func `a tab in view hides no mark at any offset`() {
        for offset in stride(from: CGFloat(0), through: 312, by: 0.5) {
            let inMenu = Set(Self.scrolling.tabsNotFullyInView(at: offset))
            let withoutMark = Self.scrolling.tabs(hiding: ChatTabChip.leadingSlotRange, at: offset)
            #expect(inMenu.isSuperset(of: withoutMark))
        }
    }

    /// Tab a leads the pointer by 40 points, so it is held 30 points into the viewport.
    @Test func `a dragged tab's mark counts where the tab is held`() throws {
        var drag = try #require(Self.scrolling.drag(of: Self.a, from: 16, at: 24))
        #expect(Self.scrolling.tabs(hiding: 4 ... 20, at: 24, during: drag) == [Self.a, Self.d, Self.e, Self.f])

        drag.pointerX = 70

        #expect(Self.scrolling.tabs(hiding: 4 ... 20, at: 24, during: drag) == [Self.d, Self.e, Self.f])
    }

    @Test func `no mark is hidden while all tabs fit`() {
        #expect(Self.uneven.tabs(hiding: 4 ... 20, at: 0).isEmpty)
    }

    @Test(arguments: [
        HiddenCase(offset: 0, hidden: [d, e, f], edges: .trailing),
        HiddenCase(offset: 50, hidden: [a, d, e, f], edges: [.leading, .trailing]),
        HiddenCase(offset: 104, hidden: [a, e, f], edges: [.leading, .trailing]),
        HiddenCase(offset: 312, hidden: [a, b, c], edges: .leading)
    ])
    func `tabs cut off by an edge count as hidden there`(testCase: HiddenCase) {
        #expect(Self.scrolling.tabsNotFullyInView(at: testCase.offset) == testCase.hidden)
        #expect(Self.scrolling.hiddenEdges(at: testCase.offset) == testCase.edges)
    }

    @Test func `nothing is hidden while all tabs fit`() {
        #expect(Self.uneven.tabsNotFullyInView(at: 0).isEmpty)
        #expect(Self.uneven.hiddenEdges(at: 0) == [])
    }

    @Test(arguments: [
        HiddenCase(offset: 0.5, hidden: [d, e, f], edges: .trailing),
        HiddenCase(offset: 1.5, hidden: [a, d, e, f], edges: [.leading, .trailing]),
        HiddenCase(offset: 102.5, hidden: [a, d, e, f], edges: [.leading, .trailing]),
        HiddenCase(offset: 103.5, hidden: [a, e, f], edges: [.leading, .trailing]),
        HiddenCase(offset: 310.5, hidden: [a, b, c, f], edges: [.leading, .trailing]),
        HiddenCase(offset: 311.5, hidden: [a, b, c], edges: .leading)
    ])
    func `a tab less than a point out of view counts as in view`(testCase: HiddenCase) {
        #expect(Self.scrolling.tabsNotFullyInView(at: testCase.offset) == testCase.hidden)
        #expect(Self.scrolling.hiddenEdges(at: testCase.offset) == testCase.edges)
    }

    @Test(arguments: [
        RevealCase(key: d, from: 0, to: 130), RevealCase(key: c, from: 312, to: 182), RevealCase(key: b, from: 100, to: 78),
        RevealCase(key: b, from: 50, to: 50),
        RevealCase(key: a, from: 312, to: 0), RevealCase(key: f, from: 0, to: 312), RevealCase(key: f, from: 500, to: 312)
    ])
    func `revealing a tab scrolls no farther than its margin needs`(testCase: RevealCase) {
        #expect(Self.scrolling.offset(revealing: testCase.key, from: testCase.from) == testCase.to)
    }

    @Test func `revealing a tab scrolls nowhere while all tabs fit`() {
        #expect(Self.uneven.offset(revealing: Self.d, from: 0) == 0)
    }

    /// The second tab is 320 points wide in a viewport of 326, which leaves 3 points beside it on each side.
    @Test(arguments: [0, 400] as [CGFloat])
    func `revealing a tab with little room beside it shows it in full`(from: CGFloat) throws {
        let layout = Self.layout([100, 320, 100, 100], barWidth: 356)

        let offset = try #require(layout.offset(revealing: Self.b, from: from))

        #expect(offset == 101)
        #expect(!layout.tabsNotFullyInView(at: offset).contains(Self.b))
    }

    /// Six tabs of 90 points in the same viewport as `scrolling`: at 94 the second to fourth are in view.
    private static let narrower = layout([90, 90, 90, 90, 90, 90], barWidth: 338)
    /// The tabs of `scrolling` in a viewport of 418.
    private static let roomier = layout([100, 100, 100, 100, 100, 100], barWidth: 448)

    @Test(arguments: [
        KeepCase(key: d, from: 94, oldLayout: narrower, to: 130),
        KeepCase(key: c, from: 94, oldLayout: narrower, to: 94),
        KeepCase(key: f, from: 94, oldLayout: narrower, to: nil),
        KeepCase(key: f, from: 0, oldLayout: roomier, to: 312)
    ])
    func `a new layout keeps a tab in view, and leaves one out of view there unless the room changed`(testCase: KeepCase) {
        #expect(Self.scrolling.offset(keeping: testCase.key, from: testCase.from, after: testCase.oldLayout) == testCase.to)
    }

    // MARK: - Dragging

    /// The second of two tabs starts at 180, and at 120 once a third shares the bar. So a press at 192 is 12 points into
    /// the tab, where its close button is, and later 72.
    @Test func `a press on the close button never becomes a drag, also when the tabs shift under it`() throws {
        let two = Self.layout([200, 200], barWidth: 356)
        let three = Self.layout([200, 200, 200], barWidth: 356)
        try #require(three.drag(of: Self.b, from: 192, at: 0)?.grabOffset == 72)

        let press = ChatTabLayout.Press.continuing(nil, to: 188, ignoring: 4 ... 20) { two.drag(of: Self.b, from: 192, at: 0) }
        let laterPress = ChatTabLayout.Press.continuing(press, to: 44, ignoring: 4 ... 20) { three.drag(of: Self.b, from: 192, at: 0) }

        #expect(press == .ignored)
        #expect(laterPress == .ignored)
    }

    /// A finger brings up no close button on a tab that isn't selected.
    @Test func `a press anywhere on a tab without a close button drags it`() throws {
        let drag = try #require(Self.uneven.drag(of: Self.a, from: 12, at: 0))

        #expect(ChatTabLayout.Press.continuing(nil, to: 12, ignoring: nil) { drag } == .dragging(drag))
    }

    @Test func `a press beside the close button drags the tab from where it was grabbed`() throws {
        var expected = try #require(Self.uneven.drag(of: Self.a, from: 21, at: 0))

        var press = ChatTabLayout.Press.continuing(nil, to: 30, ignoring: 4 ... 20) { Self.uneven.drag(of: Self.a, from: 21, at: 0) }
        expected.pointerX = 30
        #expect(press == .dragging(expected))

        press = .continuing(press, to: 90, ignoring: 4 ... 20) { Self.scrolling.drag(of: Self.a, from: 21, at: 60) }
        expected.pointerX = 90
        #expect(press == .dragging(expected))
    }

    /// The tab is grabbed 40 points in, so it leads the pointer by that much.
    @Test(arguments: [
        DragCase(pointerX: 40, leadingX: 0, index: 0),
        DragCase(pointerX: 142, leadingX: 102, index: 0),
        DragCase(pointerX: 143, leadingX: 103, index: 1),
        DragCase(pointerX: 291, leadingX: 251, index: 1),
        DragCase(pointerX: 292, leadingX: 252, index: 2),
        DragCase(pointerX: 415, leadingX: 375, index: 2),
        DragCase(pointerX: 416, leadingX: 376, index: 3),
        DragCase(pointerX: 900, leadingX: 452, index: 3),
        DragCase(pointerX: -50, leadingX: 0, index: 0)
    ])
    func `the first tab dragged right passes a neighbor at its middle`(testCase: DragCase) throws {
        var drag = try #require(Self.uneven.drag(of: Self.a, from: 40, at: 0))
        drag.pointerX = testCase.pointerX

        #expect(Self.uneven.leadingX(of: drag, at: testCase.offset) == testCase.leadingX)
        #expect(Self.uneven.index(of: drag, at: testCase.offset) == testCase.index)
    }

    /// The tab is grabbed 98 points in.
    @Test(arguments: [
        DragCase(pointerX: 500, leadingX: 402, index: 3),
        DragCase(pointerX: 454, leadingX: 356, index: 3),
        DragCase(pointerX: 453, leadingX: 355, index: 2),
        DragCase(pointerX: 305, leadingX: 207, index: 2),
        DragCase(pointerX: 304, leadingX: 206, index: 1),
        DragCase(pointerX: 151, leadingX: 53, index: 1),
        DragCase(pointerX: 150, leadingX: 52, index: 0),
        DragCase(pointerX: -50, leadingX: 0, index: 0)
    ])
    func `the last tab dragged left passes a neighbor at its middle`(testCase: DragCase) throws {
        var drag = try #require(Self.uneven.drag(of: Self.d, from: 500, at: 0))
        drag.pointerX = testCase.pointerX

        #expect(Self.uneven.leadingX(of: drag, at: testCase.offset) == testCase.leadingX)
        #expect(Self.uneven.index(of: drag, at: testCase.offset) == testCase.index)
    }

    /// The third tab, grabbed 46 points in while fully in view.
    @Test(arguments: [
        DragCase(pointerX: 150, offset: 104, leadingX: 208, index: 2),
        DragCase(pointerX: 150, offset: 204, leadingX: 308, index: 3),
        DragCase(pointerX: 1000, offset: 104, leadingX: 312, index: 3),
        DragCase(pointerX: -100, offset: 104, leadingX: 104, index: 1)
    ])
    func `a dragged tab follows the scrolling and stays in view`(testCase: DragCase) throws {
        var drag = try #require(Self.scrolling.drag(of: Self.c, from: 150, at: 104))
        #expect(drag.grabOffset == 46)
        drag.pointerX = testCase.pointerX

        #expect(Self.scrolling.leadingX(of: drag, at: testCase.offset) == testCase.leadingX)
        #expect(Self.scrolling.index(of: drag, at: testCase.offset) == testCase.index)
    }

    /// The first tab sticks out by 60 points at the leading edge, the fourth by 64 at the trailing one.
    @Test(arguments: [
        PartlyVisibleCase(key: a, grabX: 20, moved: DragCase(pointerX: 23, offset: 60, leadingX: 3, index: 0)),
        PartlyVisibleCase(key: d, grabX: 300, moved: DragCase(pointerX: 297, offset: 40, leadingX: 309, index: 3))
    ])
    func `a partly visible tab stays where it was grabbed and still reaches both ends`(testCase: PartlyVisibleCase) throws {
        let moved = testCase.moved
        var drag = try #require(Self.scrolling.drag(of: testCase.key, from: testCase.grabX, at: moved.offset))

        drag.pointerX = moved.pointerX
        #expect(Self.scrolling.leadingX(of: drag, at: moved.offset) == moved.leadingX)
        #expect(Self.scrolling.index(of: drag, at: moved.offset) == moved.index)

        drag.pointerX = -100
        #expect(Self.scrolling.leadingX(of: drag, at: 0) == 0)
        #expect(Self.scrolling.index(of: drag, at: 0) == 0)

        drag.pointerX = 1000
        #expect(Self.scrolling.leadingX(of: drag, at: 312) == 520)
        #expect(Self.scrolling.index(of: drag, at: 312) == 5)
    }

    @Test func `the pointer stays on a dragged tab that shrinks`() throws {
        let drag = try #require(Self.layout([300, 300], barWidth: 620).drag(of: Self.a, from: 250, at: 0))

        let crowded = Self.layout([300, 300, 300, 300, 300, 300], barWidth: 620)

        #expect(crowded.tabs.map(\.width) == [100, 100, 100, 100, 100, 100])
        #expect(crowded.leadingX(of: drag, at: 0) == 150)
    }

    @Test func `a tab the layout does not hold has no place`() throws {
        let drag = try #require(Self.scrolling.drag(of: Self.f, from: 150, at: 312))
        var held = drag
        held.pointerX = 308

        #expect(Self.uneven.drag(of: Self.f, from: 150, at: 0) == nil)
        #expect(Self.uneven.offset(revealing: Self.f, from: 0) == nil)
        #expect(Self.uneven.leadingX(of: drag, at: 0) == nil)
        #expect(Self.uneven.index(of: drag, at: 0) == nil)
        #expect(Self.layout([100, 100, 100, 100, 100], barWidth: 338).edgeStep(for: held, at: 100) == 0)
    }

    // MARK: - Edge scrolling

    /// The step for the second tab, grabbed in the middle of the viewport and held at `pointerX`.
    private static func edgeStep(heldAt pointerX: CGFloat, offset: CGFloat) throws -> CGFloat {
        var drag = try #require(scrolling.drag(of: b, from: 150, at: 0))
        drag.pointerX = pointerX
        return scrolling.edgeStep(for: drag, at: offset)
    }

    @Test func `the bar scrolls toward the edge the tab is held at, faster nearer to it`() throws {
        #expect(try Self.edgeStep(heldAt: 275, offset: 100) >= 1)
        #expect(try Self.edgeStep(heldAt: 300, offset: 100) > Self.edgeStep(heldAt: 275, offset: 100))
        #expect(try Self.edgeStep(heldAt: 33, offset: 100) <= -1)
        #expect(try Self.edgeStep(heldAt: 8, offset: 100) < Self.edgeStep(heldAt: 33, offset: 100))
    }

    @Test func `the bar scrolls no faster for a pointer far beyond the edge`() throws {
        #expect(try Self.edgeStep(heldAt: 1000, offset: 100) == Self.edgeStep(heldAt: 334, offset: 100))
        #expect(try Self.edgeStep(heldAt: -1000, offset: 100) == Self.edgeStep(heldAt: -26, offset: 100))
    }

    @Test(arguments: [34, 150, 200, 274] as [CGFloat])
    func `the bar rests while the tab is held away from the edges`(pointerX: CGFloat) throws {
        #expect(try Self.edgeStep(heldAt: pointerX, offset: 100) == 0)
    }

    @Test(arguments: [
        EdgeStopCase(pointerX: 308, offset: 311.5, step: 0.5), EdgeStopCase(pointerX: 308, offset: 312, step: 0),
        EdgeStopCase(pointerX: 0, offset: 0.5, step: -0.5), EdgeStopCase(pointerX: 0, offset: 0, step: 0)
    ])
    func `the bar stops at the end`(testCase: EdgeStopCase) throws {
        #expect(try Self.edgeStep(heldAt: testCase.pointerX, offset: testCase.offset) == testCase.step)
    }

    @Test func `a tab grabbed beside an edge scrolls the bar only once it moves toward that edge`() throws {
        var leading = try #require(Self.scrolling.drag(of: Self.b, from: 10, at: 100))
        #expect(Self.scrolling.edgeStep(for: leading, at: 100) == 0)
        leading.pointerX = 20
        #expect(Self.scrolling.edgeStep(for: leading, at: 100) == 0)
        leading.pointerX = 5
        #expect(Self.scrolling.edgeStep(for: leading, at: 100) < 0)

        var trailing = try #require(Self.scrolling.drag(of: Self.d, from: 300, at: 100))
        trailing.pointerX = 290
        #expect(Self.scrolling.edgeStep(for: trailing, at: 100) == 0)
        trailing.pointerX = 305
        #expect(Self.scrolling.edgeStep(for: trailing, at: 100) > 0)
    }
}
