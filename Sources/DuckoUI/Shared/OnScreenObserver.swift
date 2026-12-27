import AppKit
import SwiftUI

/// Tells when its place in a window comes on screen and when it leaves it, by whatever way: the view goes, or its window
/// closes, is put into the Dock, is left on another Space or is covered whole by other windows. `onDisappear` misses a window
/// that is only taken off the screen, as a menu bar item's is.
struct OnScreenObserver: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context _: Context) -> OnScreenView {
        OnScreenView()
    }

    func updateNSView(_ view: OnScreenView, context _: Context) {
        view.onChange = onChange
    }

    static func dismantleNSView(_ view: OnScreenView, coordinator _: ()) {
        view.report(false)
    }
}

final class OnScreenView: NSView {
    fileprivate var onChange: (Bool) -> Void = { _ in }
    private var isOnScreen = false
    private var observation: (any NSObjectProtocol)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observation.map(NotificationCenter.default.removeObserver)
        observation = window.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.follow() }
            }
        }
        follow()
    }

    private func follow() {
        report(window?.occlusionState.contains(.visible) == true)
    }

    fileprivate func report(_ isOnScreen: Bool) {
        guard isOnScreen != self.isOnScreen else { return }
        self.isOnScreen = isOnScreen
        // Not while SwiftUI updates the window's views.
        Task { [onChange] in onChange(isOnScreen) }
    }
}
