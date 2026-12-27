import AppKit
import Carbon.HIToolbox
import Testing
@testable import DuckoUI

@MainActor
struct PopoverCloserTests {
    /// A window that closes its popovers on Esc and has a text view with the keyboard, and an open popover in that window or in
    /// another one.
    @MainActor
    private struct OpenPopover {
        let window = makeWindow()
        let popoverWindow: NSWindow
        let textView = NSTextView(usingTextLayoutManager: true)
        let popover = NSPopover()
        private let closer = PopoverCloserView()

        init(inOtherWindow: Bool = false) throws {
            self.popoverWindow = inOtherWindow ? Self.makeWindow() : window
            window.contentView?.addSubview(textView)
            window.contentView?.addSubview(closer)
            try #require(window.makeFirstResponder(textView))
            popover.animates = false
            popover.contentViewController = NSViewController()
            popover.contentViewController?.view = NSView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))
            let anchor = try #require(popoverWindow.contentView)
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
            try #require(popover.isShown && popover.contentViewController?.view.window?.parent === popoverWindow)
        }

        /// A popover shows only in a window that is on screen.
        private static func makeWindow() -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.orderFrontRegardless()
            return window
        }

        func close() {
            popover.close()
            popoverWindow.close()
            window.close()
        }

        /// Returns whether Esc still goes to what has the keyboard.
        func pressEsc() throws -> Bool {
            try closer.handleKey(.keyDown(kVK_Escape, characters: "\u{1B}", in: window)) != nil
        }
    }

    @Test func `Esc closes an open popover before it reaches the text view with the keyboard`() throws {
        let fixture = try OpenPopover()
        defer { fixture.close() }

        #expect(try !fixture.pressEsc())
        #expect(!fixture.popover.isShown)
        #expect(try fixture.pressEsc())
    }

    @Test func `Esc ends an input method's composition before it closes a popover`() throws {
        let fixture = try OpenPopover()
        defer { fixture.close() }
        fixture.textView.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: fixture.textView.selectedRange())

        #expect(try fixture.pressEsc())
        #expect(fixture.popover.isShown)
    }

    @Test func `Esc leaves a popover of another window open`() throws {
        let fixture = try OpenPopover(inOtherWindow: true)
        defer { fixture.close() }

        #expect(try fixture.pressEsc())
        #expect(fixture.popover.isShown)
    }
}
