import AppKit
import Carbon.HIToolbox
import SwiftUI

extension View {
    /// Lets Esc close an open popover of the view's window first, wherever the keyboard is in that window, unless an input
    /// method is composing. Text that has the keyboard would otherwise take Esc, and end a search or an edit.
    func closesPopoversOnEsc() -> some View {
        background { PopoverCloser() }
    }
}

private struct PopoverCloser: NSViewRepresentable {
    func makeNSView(context _: Context) -> PopoverCloserView {
        PopoverCloserView()
    }

    func updateNSView(_: PopoverCloserView, context _: Context) {}
}

/// Follows the keys typed in the window it is in, and the popovers that open.
final class PopoverCloserView: NSView {
    /// Every popover of the app that opened and still exists. One has no window yet when it says that it opens, and says that
    /// it has opened only after its animation, when Esc can already have been pressed.
    private let popovers = NSHashTable<NSPopover>.weakObjects()
    private var observation: (any NSObjectProtocol)?
    private var keyMonitor: Any?

    isolated deinit {
        stopObserving()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopObserving()
        guard window != nil else { return }
        observation = NotificationCenter.default.addObserver(forName: NSPopover.willShowNotification, object: nil, queue: nil) { [weak self] notification in
            let popover = notification.object as? NSPopover
            MainActor.assumeIsolated { self?.popovers.add(popover) }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return handleKey(event)
        }
    }

    /// Returns `event` for what has the keyboard, or nil when it closed a popover.
    func handleKey(_ event: NSEvent) -> NSEvent? {
        guard Int(event.keyCode) == kVK_Escape, let window, event.window === window,
              let popover = openPopover(of: window), !Self.isComposing(in: window) else { return event }
        popover.performClose(nil)
        return nil
    }

    private func openPopover(of window: NSWindow) -> NSPopover? {
        popovers.allObjects.first { $0.isShown && $0.contentViewController?.view.window?.parent === window }
    }

    /// Whether an input method is composing text, which Esc ends.
    private static func isComposing(in window: NSWindow) -> Bool {
        (window.firstResponder as? NSTextView)?.hasMarkedText() == true
    }

    private func stopObserving() {
        observation.map(NotificationCenter.default.removeObserver)
        observation = nil
        keyMonitor.map(NSEvent.removeMonitor)
        keyMonitor = nil
    }
}
