import AppKit
import Testing
@testable import DuckoUI

@MainActor
struct ChatKeyboardKeeperTests {
    /// Counts how often it is activated.
    private final class CountingContext: NSTextInputContext {
        var activations = 0

        override func activate() {
            activations += 1
        }
    }

    private final class TextView: NSTextView {
        lazy var context = CountingContext(client: self)

        override var inputContext: NSTextInputContext? {
            context
        }
    }

    /// The macOS emoji panel inserts its choice as the window gets the keyboard back.
    @Test(arguments: [true, false])
    func `the text view with the keyboard takes input at once when the window gets the keyboard back`(hasKeyboard: Bool) throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let textView = TextView(usingTextLayoutManager: true)
        window.contentView?.addSubview(textView)
        window.contentView?.addSubview(ChatKeyboardKeeperView(
            selectedKey: nil, isOpeningQuietly: false, isSearching: false, composerFocusRequest: 0, messageField: MessageFieldReference()
        ))
        try #require(window.makeFirstResponder(hasKeyboard ? textView : nil))
        let before = textView.context.activations

        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)

        #expect(textView.context.activations - before == (hasKeyboard ? 1 : 0))
    }
}
