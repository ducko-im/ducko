import AppKit
import Testing
@testable import DuckoUI

@MainActor
struct PointerTrackingViewTests {
    private final class Log {
        var changes: [Bool] = []
        var windowQuestions = 0
    }

    private let window: NSWindow
    private let cell = NSTableCellView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
    private let view = PointerTrackingView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
    private let log = Log()

    init() {
        self.window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        cell.addSubview(view)
        window.contentView?.addSubview(cell)
        view.onChange = { [log] in log.changes.append($0) }
    }

    private func rest(at location: NSPoint, inWindow isInWindow: Bool = true) {
        view.pointerLocation = { _ in location }
        view.isUnderPointer = { [log] _ in
            log.windowQuestions += 1
            return isInWindow
        }
    }

    /// As AppKit does when the row moves.
    private func update() {
        view.updateTrackingAreas()
        runLoop()
    }

    /// Runs what waits in `mode`, without waiting for more.
    private func runLoop(in mode: RunLoop.Mode = .default) {
        RunLoop.main.run(mode: mode, before: .distantPast)
    }

    private func mouseMove() throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: 0, pressure: 0
        ))
    }

    @Test func `a row that moves away from a resting pointer is left, and one that moves under it is entered`() {
        rest(at: NSPoint(x: 100, y: 20))
        update()
        cell.setFrameOrigin(NSPoint(x: 0, y: 40))
        update()
        cell.setFrameOrigin(.zero)
        update()

        #expect(log.changes == [true, false, true])
    }

    /// The message field floats over the end of the list.
    @Test func `a pointer on what covers the row is not on the row`() {
        rest(at: NSPoint(x: 100, y: 20))
        let field = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        window.contentView?.addSubview(field)
        update()
        #expect(log.changes.isEmpty)

        field.removeFromSuperview()
        update()
        #expect(log.changes == [true])
    }

    @Test func `a pointer on another window over the row is not on the row`() {
        rest(at: NSPoint(x: 100, y: 20), inWindow: false)
        update()
        #expect(log.changes.isEmpty)

        rest(at: NSPoint(x: 100, y: 20))
        update()
        rest(at: NSPoint(x: 100, y: 20), inWindow: false)
        update()
        #expect(log.changes == [true, false])
    }

    /// A grid's images share one cell, and each has a view of its own.
    @Test func `a pointer beside the view in the same row is not on it, and the window server is not asked`() {
        view.frame = NSRect(x: 0, y: 0, width: 60, height: 40)
        rest(at: NSPoint(x: 100, y: 20))
        update()
        #expect(log.changes.isEmpty)
        #expect(log.windowQuestions == 0)

        rest(at: NSPoint(x: 30, y: 20))
        update()
        #expect(log.changes == [true])
    }

    @Test func `the pointer moving onto the row and off it is noticed at once`() throws {
        rest(at: NSPoint(x: 100, y: 100))
        update()
        rest(at: NSPoint(x: 100, y: 20))
        try view.mouseMoved(with: mouseMove())
        #expect(log.changes == [true])

        rest(at: NSPoint(x: 100, y: 100))
        try view.mouseExited(with: mouseMove())
        #expect(log.changes == [true, false])
        #expect(view.trackingAreas.first?.options.isSuperset(of: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect]) == true)
    }

    /// The bar's "…" menu runs the run loop in this mode, with the pointer in the menu.
    @Test func `while a menu is open, the row counts as it did before`() throws {
        rest(at: NSPoint(x: 100, y: 20))
        update()
        rest(at: NSPoint(x: 100, y: 100))
        let view = view
        nonisolated(unsafe) let move = try mouseMove()
        RunLoop.main.perform(inModes: [.eventTracking]) {
            MainActor.assumeIsolated { view.mouseMoved(with: move) }
        }
        runLoop(in: .eventTracking)
        #expect(log.changes == [true])

        runLoop()
        #expect(log.changes == [true, false])
    }
}
