import AppKit
import Testing
@testable import DuckoUI

@MainActor
struct TouchTrackingViewTests {
    @Test func `a touch counts until the pointer moves, and neither a click nor a further touch changes that`() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = TouchTrackingView()
        var changes: [Bool] = []
        view.onChange = { changes.append($0) }
        window.contentView?.addSubview(view)
        let recognizer = try #require(window.contentView?.gestureRecognizers.first { $0.delegate === view })
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        ))

        func pointerArea() -> NSTrackingArea? {
            window.contentView?.trackingAreas.first { $0.owner as? NSView === view }
        }

        // A trackpad's touches are indirect ones.
        #expect(recognizer.allowedTouchTypes == .direct)
        #expect(pointerArea()?.options.isSuperset(of: [.mouseMoved, .activeInActiveApp, .inVisibleRect]) == true)

        #expect(!view.gestureRecognizer(recognizer, shouldReceive: NSTouch()))
        #expect(!view.gestureRecognizer(recognizer, shouldReceive: NSTouch()))
        #expect(!view.gestureRecognizer(recognizer, shouldAttemptToRecognizeWith: click))
        #expect(changes == [true])

        view.mouseMoved(with: click)
        #expect(changes == [true, false])

        view.removeFromSuperview()
        #expect(window.contentView?.gestureRecognizers.contains { $0.delegate === view } == false)
        #expect(pointerArea() == nil)
    }
}
