import AppKit
import DuckoUI
import SwiftUI

extension View {
    /// Opens the view's window beside the Contacts window, as `BesideContactsPlacement` lays it out, every time the
    /// window opens.
    func opensBesideContacts() -> some View {
        background(BesideContactsAnchor())
    }
}

/// A scene's `defaultWindowPlacement` is asked only when SwiftUI creates the window: a closed window is kept and shown
/// again where it was, and a second window of a `WindowGroup` is cascaded off the first. So the window is placed each
/// time it comes on screen instead.
private struct BesideContactsAnchor: NSViewRepresentable {
    func makeNSView(context _: Context) -> BesideContactsAnchorView {
        BesideContactsAnchorView()
    }

    func updateNSView(_: BesideContactsAnchorView, context _: Context) {}
}

/// Places its window the first time the window takes the keyboard after opening, which happens before it is drawn.
/// A window that opens without the keyboard, as in an inactive app, is placed once it is on screen.
private final class BesideContactsAnchorView: NSView {
    /// Set until the window has been placed since it was created or last closed.
    private var isPlacementDue = true
    private var observers: [NSObjectProtocol] = []

    isolated deinit {
        stopObserving()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopObserving()
        guard let window else { return }
        observe(NSWindow.didBecomeKeyNotification, of: window) { $0.placeIfDue() }
        observe(NSWindow.didChangeOcclusionStateNotification, of: window) { $0.placeIfDue() }
        observe(NSWindow.willCloseNotification, of: window) { $0.isPlacementDue = true }
    }

    private func placeIfDue() {
        guard isPlacementDue, let window, window.isVisible else { return }
        isPlacementDue = false
        let contacts = NSApp.windows.first { $0.identifier?.rawValue == "contacts" && $0.isVisible }
        guard let screen = contacts?.screen ?? window.screen ?? NSScreen.main else { return }
        let frame = BesideContactsPlacement.frame(
            size: window.frame.size, contacts: contacts?.frame, visibleFrame: screen.visibleFrame
        )
        window.setFrame(frame, display: true)
    }

    private func observe(_ name: Notification.Name, of window: NSWindow, _ handle: @escaping @MainActor (BesideContactsAnchorView) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                handle(self)
            }
        })
    }

    private func stopObserving() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
    }
}
