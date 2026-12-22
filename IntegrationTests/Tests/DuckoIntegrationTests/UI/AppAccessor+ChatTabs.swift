import ApplicationServices
import CoreGraphics

/// Drags of the chat window's tabs, posted as mouse events. A drag past a neighbor holds the tab past the middle of the one
/// beside it but short of that tab's place, so the two change places while the dragged one is still away from the ends of
/// the bar.
extension AppAccessor {
    /// The middle of a tab's leading slot, where the close button takes the place of the presence dot under the pointer.
    /// Accessibility does not show the button, since the tab is one element.
    private static let closeButtonOffset: CGFloat = 12

    private struct TabDrag {
        let start: CGPoint
        let end: CGPoint
        /// How far into the tab `start` lies.
        let grabOffset: CGFloat
    }

    /// Drags the tab `identifier` past `neighbor`. Returns how far the pointer had slipped along the tab by the time it
    /// was held there.
    func dragTab(_ identifier: String, past neighbor: String) async throws -> CGFloat {
        let drag = try await tabDrag(of: identifier, past: neighbor)
        var heldFrame: CGRect?
        axDriver.postDrag(from: drag.start, to: drag.end, modifiers: []) {
            heldFrame = (try? axDriver.resolveElement(identifier: identifier)).flatMap { axDriver.elementFrame(of: $0) }
        }
        try await waitForTabsToRest()
        guard let heldFrame else { throw TestHarnessError.elementNotFound(identifier: identifier) }
        return abs(drag.end.x - heldFrame.minX - drag.grabOffset)
    }

    /// Drags like `dragTab(_:past:)`, but by the tab's close button.
    func dragTabByCloseButton(_ identifier: String, past neighbor: String) async throws {
        let drag = try await tabDrag(of: identifier, past: neighbor, grabOffset: Self.closeButtonOffset)
        try await hover(at: drag.start)
        axDriver.postDrag(from: drag.start, to: drag.end, modifiers: [])
        try await waitForTabsToRest()
    }

    /// Clicks where `dragTabByCloseButton(_:past:)` takes hold of the tab.
    func clickCloseButton(ofTab identifier: String) async throws {
        let tab = try await frame(identifier: identifier)
        let point = CGPoint(x: tab.minX + Self.closeButtonOffset, y: tab.midY)
        try await hover(at: point)
        axDriver.postClickPair(at: point, clickState: 1)
    }

    /// Drags like `dragTab(_:past:)`, but hides the app while the tab is held and shows it again after the release.
    func dragTabHidingApp(_ identifier: String, past neighbor: String) async throws {
        let drag = try await tabDrag(of: identifier, past: neighbor)
        try await dragHidingApp(from: drag.start, to: drag.end)
    }

    /// Holds the tab `identifier` at the trailing edge of the bar until the bar has scrolled to its end and the tab is the
    /// last one there. Fails after ten seconds.
    func dragTabToEnd(_ identifier: String) async throws {
        let drag = try await dragToTrailingEdge(of: identifier, distance: 10)
        var isAtEnd = false
        axDriver.postDrag(from: drag.start, to: drag.end, modifiers: []) {
            var lastFrame: CGRect?
            for _ in 0 ..< 100 where !isAtEnd {
                usleep(100_000)
                let tabs = tabsInOrder()
                isAtEnd = tabs.last?.identifier == identifier && tabs.first?.frame == lastFrame
                lastFrame = tabs.first?.frame
            }
        }
        try await waitForTabsToRest()
        guard isAtEnd else { throw TestHarnessError.timeout }
    }

    /// Holds the tab `identifier` near the trailing edge of the bar, where the bar scrolls slowly, hides the app while it
    /// does, and shows it again after the release.
    func dragTabToTrailingEdgeHidingApp(_ identifier: String) async throws {
        // The app can take a second or two to hide. The bar must not get to its end by then.
        let drag = try await dragToTrailingEdge(of: identifier, distance: 30)
        try await dragHidingApp(from: drag.start, to: drag.end)
    }

    /// A drag that ends `distance` before the edge. The bar scrolls within 34 points of it, faster nearer to it.
    private func dragToTrailingEdge(of identifier: String, distance: CGFloat) async throws -> (start: CGPoint, end: CGPoint) {
        let start = try await raiseTab(identifier)
        let bar = try await frame(identifier: "chat-tab-bar")
        return (start, CGPoint(x: bar.maxX - distance, y: start.y))
    }

    private func dragHidingApp(from start: CGPoint, to end: CGPoint) async throws {
        var isHidden = false
        axDriver.postDrag(from: start, to: end, modifiers: []) { isHidden = axDriver.hideApplication() }
        guard isHidden else { throw TestHarnessError.timeout }
        _ = await bringToFront()
        try await waitForTabsToRest()
    }

    /// Raises the chat window, and fails while another window covers the tab. Returns the tab's middle.
    @discardableResult
    private func raiseTab(_ identifier: String) async throws -> CGPoint {
        try await retryOnStaleElement(identifier: identifier) {
            try await self.unoccludedCenter(of: self.axDriver.resolveElement(identifier: identifier), identifier: identifier)
        }
    }

    /// The frames of all tabs by identifier, those scrolled out of view included.
    func tabFrames() -> [String: CGRect] {
        Dictionary(tabsInOrder().map { ($0.identifier, $0.frame) }) { first, _ in first }
    }

    /// The tabs the bar does not show in full, in order.
    func tabsOutOfView() async throws -> [String] {
        let bar = try await frame(identifier: "chat-tab-bar")
        return tabsInOrder().filter { !Self.isInView($0.frame, bar: bar) }.map(\.identifier)
    }

    /// The bar rounds its scroll offset, which can put a tab at its edge a fraction out of view.
    private static func isInView(_ tab: CGRect, bar: CGRect) -> Bool {
        tab.minX >= bar.minX - 1 && tab.maxX <= bar.maxX + 1
    }

    /// Waits until the bar shows the tab `identifier` in full.
    func waitForTabInView(_ identifier: String) async throws {
        try await pollUntil(timeout: TestTimeout.uiElement) {
            guard let tab = self.tabFrames()[identifier] else { return false }
            return try await Self.isInView(tab, bar: self.frame(identifier: "chat-tab-bar"))
        }
    }

    private func tabsInOrder() -> [(identifier: String, frame: CGRect)] {
        guard let bar = try? axDriver.resolveElement(identifier: "chat-tab-bar"),
              let tabs = axDriver.readAttribute(bar, kAXChildrenAttribute) as? [AXUIElement] else { return [] }
        return tabs.compactMap { tab in
            guard let identifier = axDriver.readAttribute(tab, kAXIdentifierAttribute) as? String, identifier.hasPrefix("chat-tab-"),
                  let frame = axDriver.elementFrame(of: tab) else { return nil }
            return (identifier, frame)
        }
    }

    /// The frame of `identifier` on the screen.
    func frame(identifier: String) async throws -> CGRect {
        try await retryOnStaleElement(identifier: identifier) {
            guard let frame = try self.axDriver.elementFrame(of: self.axDriver.resolveElement(identifier: identifier)) else {
                throw TestHarnessError.elementNotFound(identifier: identifier)
            }
            return frame
        }
    }

    /// A drag of the tab `identifier` that starts `grabOffset` into it, or in its middle, and ends three quarters of the
    /// way to the place of `neighbor`.
    private func tabDrag(of identifier: String, past neighbor: String, grabOffset: CGFloat? = nil) async throws -> TabDrag {
        try await raiseTab(identifier)
        let tab = try await frame(identifier: identifier)
        let neighborTab = try await frame(identifier: neighbor)
        let distance = neighborTab.minX > tab.minX ? neighborTab.maxX - tab.maxX : neighborTab.minX - tab.minX
        let grabOffset = grabOffset ?? tab.width / 2
        let start = CGPoint(x: tab.minX + grabOffset, y: tab.midY)
        return TabDrag(start: start, end: CGPoint(x: start.x + distance * 0.75, y: start.y), grabOffset: grabOffset)
    }

    /// Moves the pointer to `point` and gives the tab there the time to show its close button.
    private func hover(at point: CGPoint) async throws {
        axDriver.postMove(to: point)
        try await Task.sleep(for: .milliseconds(300))
    }

    /// Waits out the glide that takes a released tab to its place.
    private func waitForTabsToRest() async throws {
        try await Task.sleep(for: .milliseconds(500))
    }
}
