import AppKit
import SwiftUI

extension View {
    /// Runs `action` when the pointer comes onto this view of a table row or leaves it. Unlike `onHover`, it goes by where
    /// the pointer is each time the row moves, so a row that scrolls away from a resting pointer is left, and what covers
    /// the row, such as another window or a message field that floats over the list, does not count as the row.
    func onPointerInRow(perform action: @escaping (Bool) -> Void) -> some View {
        background { PointerTracker(action: action) }
    }
}

private struct PointerTracker: NSViewRepresentable {
    let action: (Bool) -> Void

    func makeNSView(context _: Context) -> PointerTrackingView {
        PointerTrackingView()
    }

    func updateNSView(_ view: PointerTrackingView, context _: Context) {
        view.onChange = action
    }
}

final class PointerTrackingView: NSView {
    var onChange: (Bool) -> Void = { _ in }
    /// Where the pointer is in the window.
    var pointerLocation: (NSWindow) -> NSPoint = \.mouseLocationOutsideOfEventStream
    /// Whether the window is the one under the pointer. This asks the window server.
    var isUnderPointer: (NSWindow) -> Bool = { window in
        NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber
    }

    private var isInside = false
    private var isCheckDue = false

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    /// AppKit also calls this each time the row moves in the window.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if trackingAreas.isEmpty {
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        }
        checkOnceSettled()
    }

    override func mouseEntered(with _: NSEvent) {
        check()
    }

    override func mouseMoved(with _: NSEvent) {
        check()
    }

    override func mouseExited(with _: NSEvent) {
        check()
    }

    /// Waits until the list has laid out its rows, and while a menu is open, until it has closed, since the pointer is in
    /// the menu then.
    private func checkOnceSettled() {
        guard !isCheckDue else { return }
        isCheckDue = true
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                self?.isCheckDue = false
                self?.check()
            }
        }
    }

    private func check() {
        guard RunLoop.main.currentMode != .eventTracking else {
            checkOnceSettled()
            return
        }
        let isInsideNow = isPointerInside()
        guard isInsideNow != isInside else { return }
        isInside = isInsideNow
        onChange(isInsideNow)
    }

    private func isPointerInside() -> Bool {
        guard let window, let content = window.contentView else { return false }
        let location = pointerLocation(window)
        // A view that does not clip its subviews can have a visible rectangle larger than itself. This rules out every row
        // but one before the window server is asked, since all of them check at each step of a scroll.
        guard bounds.intersection(visibleRect).contains(convert(location, from: nil)), isUnderPointer(window) else { return false }
        let hit = content.hitTest(content.superview?.convert(location, from: nil) ?? location)
        return hit?.isDescendant(of: row ?? content) == true
    }

    private var row: NSView? {
        sequence(first: self as NSView, next: \.superview).first { $0 is NSTableCellView }
    }
}
