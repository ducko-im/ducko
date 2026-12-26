import AppKit
import SwiftUI

/// Opens the macOS emoji panel and takes what the user chooses there. The panel types into what has the keyboard, which
/// has to be a text view of the window itself: a popover closes on the choice, before the emoji arrives.
struct EmojiPanelCatcher: NSViewRepresentable {
    let onInsert: (String) -> Void
    /// Runs when nothing more is to be taken: something was inserted, the keyboard or the view went elsewhere, or the panel
    /// could not be opened.
    let onEnd: () -> Void
    /// Runs after `onEnd` when the user is about to open the panel for the text they write.
    let onTurnToText: () -> Void

    func makeNSView(context _: Context) -> EmojiPanelCatcherView {
        let view = EmojiPanelCatcherView(usingTextLayoutManager: true)
        view.drawsBackground = false
        view.insertionPointColor = .clear
        view.focusRingType = .none
        view.setAccessibilityElement(false)
        view.onInsert = onInsert
        view.onEnd = onEnd
        view.onTurnToText = onTurnToText
        return view
    }

    func updateNSView(_: EmojiPanelCatcherView, context _: Context) {}
}

/// Holds no text and draws nothing.
///
/// macOS does not say when the user closes the panel without a choice. The next choice would then still come here, although
/// the user opened the panel for their text. So the wait also ends with what opens the panel there: the menu bar, or the
/// Globe key. Neither happens on the way to a choice.
final class EmojiPanelCatcherView: NSTextView {
    var onInsert: (String) -> Void = { _ in }
    var onEnd: () -> Void = {}
    var onTurnToText: () -> Void = {}
    private var menuObserver: (any NSObjectProtocol)?

    isolated deinit {
        stopFollowingMenus()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopFollowingMenus()
        if window != nil { followMenus() }
        // Both change what SwiftUI is still updating while it moves the view.
        Task { [weak self, onEnd] in
            if self?.openPanel() != true {
                onEnd()
            }
        }
    }

    /// Returns whether the panel was asked for. It serves only the window that has the keyboard.
    private func openPanel() -> Bool {
        guard let window, window.isKeyWindow, window.makeFirstResponder(self) else { return false }
        // The context of a view that has just taken the keyboard is not active yet, and without one the panel often does
        // not show. Apple's documentation leaves this call to the system, which makes it too late for the panel.
        inputContext?.activate()
        NSApp.orderFrontCharacterPalette(nil)
        return true
    }

    override func insertText(_ string: Any, replacementRange _: NSRange) {
        guard let text = string as? String ?? (string as? NSAttributedString)?.string else { return }
        onInsert(text)
        onEnd()
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        // The Globe key also arrives while the panel is open, which has the keyboard then.
        if event.modifierFlags.contains(.function), window?.isKeyWindow == true {
            turnToText()
        }
    }

    private func followMenus() {
        menuObserver = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { [weak self] in
            let menu = ($0.object as? NSMenu).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                // Not a message's own menu.
                guard let menu, menu == NSApp.mainMenu.map(ObjectIdentifier.init) else { return }
                self?.turnToText()
            }
        }
    }

    private func stopFollowingMenus() {
        if let menuObserver {
            NotificationCenter.default.removeObserver(menuObserver)
        }
        menuObserver = nil
    }

    private func turnToText() {
        guard let window, window.firstResponder === self else { return }
        window.makeFirstResponder(nil)
        onTurnToText()
    }

    override func resignFirstResponder() -> Bool {
        let resigns = super.resignFirstResponder()
        if resigns { onEnd() }
        return resigns
    }
}
