import AppKit
import DuckoUI

/// Shows a window without interrupting: it comes up behind the window the user is in, or was in before switching to
/// another app, and that window keeps the keyboard and what had it.
@MainActor
enum QuietWindow {
    /// How long after asking for the window it is still put back. A window that is being created comes to the front
    /// a moment after the call that opened it, and can do so more than once.
    private static let settlingTime: Duration = .seconds(1)
    private static let checkInterval: Duration = .milliseconds(20)

    /// Counts the watches, so an earlier one ends when a later one starts or the user takes the window.
    private static var watch = 0
    private static var endCurrentWatch: (() -> Void)?
    /// The window the user is in during a watch.
    private static var userWindow: UserWindow?

    @MainActor
    private struct UserWindow {
        let window: NSWindow
        let focus: KeyboardFocus

        init(_ window: NSWindow) {
            self.window = window
            self.focus = KeyboardFocus(in: window)
        }
    }

    /// `open` asks for the window with `identifier`, which comes up behind the window the user is in. One that is
    /// already on screen or in the Dock is left as it is. With a `group`, the window belongs right behind that window
    /// group: it goes behind the group's window once that opens, and one already open is moved too, unless the user is
    /// in it. `settling` is told when the window starts and stops being put back: in between it can have the keyboard
    /// for a moment without the user having gone to it.
    static func show(identifier: String, behind group: String? = nil, open: () -> Void, settling: @escaping (Bool) -> Void) {
        // In a background app no window has the keyboard.
        let current = NSApp.keyWindow ?? frontmostWindow(besides: identifier)
        let existing = window(identifier)
        if let existing, existing.isVisible || existing.isMiniaturized {
            // The user can be in the window already.
            guard group != nil, existing !== current else { return }
        }
        guard let current else {
            // With no window of the app to keep it behind, the window is simply opened. In an active app it is then
            // the focused window, and its chat counts as looked at.
            open()
            return
        }

        let wasActive = NSApp.isActive
        stopWatching()
        userWindow = UserWindow(current)
        watchForUser(identifier: identifier, group: group, settling: settling)
        settling(true)
        if let existing, existing.isVisible {
            existing.order(.below, relativeTo: current.windowNumber)
        } else {
            open()
        }
        keepBack(identifier: identifier, group: group, wasActive: wasActive)
    }

    /// Follows the user to the window they go to during the watch.
    private static func watchForUser(identifier: String, group: String?, settling: @escaping (Bool) -> Void) {
        // A click in the window is the user going to it.
        let clicks = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            if event.window?.identifier?.rawValue == identifier { stopWatching() }
            return event
        }
        // Another window can open or be clicked meanwhile, and the user is then in that one.
        let keyChanges = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil
        ) { _ in
            MainActor.assumeIsolated {
                // The tracked window has just got the keyboard back, and what had it inside the window is not restored yet. The
                // focus noted before is the right one.
                guard let key = NSApp.keyWindow, key.identifier?.rawValue != identifier, key !== userWindow?.window else { return }
                userWindow = UserWindow(key)
                if let group, isWindow(key, in: group), let window = window(identifier), window.isVisible {
                    window.order(.below, relativeTo: key.windowNumber)
                }
            }
        }
        endCurrentWatch = {
            if let clicks { NSEvent.removeMonitor(clicks) }
            NotificationCenter.default.removeObserver(keyChanges)
            userWindow = nil
            settling(false)
        }
    }

    /// Puts the window back behind the user's whenever it comes to the front, until it has settled.
    private static func keepBack(identifier: String, group: String?, wasActive: Bool) {
        let currentWatch = watch
        Task {
            let deadline = ContinuousClock.now + settlingTime
            while ContinuousClock.now < deadline, currentWatch == watch {
                // The user came back to the app meanwhile, and whichever window they came back to is theirs.
                if !wasActive, NSApp.isActive { break }
                keepUserWindowCurrent(besides: identifier, group: group)
                if let window = window(identifier), let user = userWindow, user.window.isVisible, isAhead(window, of: user.window) {
                    window.order(.below, relativeTo: user.window.windowNumber)
                    user.window.makeKey()
                    user.focus.restore(in: user.window)
                }
                try? await Task.sleep(for: checkInterval)
            }
            if currentWatch == watch { stopWatching() }
        }
    }

    /// Leaves the window where it is from now on. For when the user asks for the window themselves.
    static func stopWatching() {
        watch += 1
        endCurrentWatch?()
        endCurrentWatch = nil
    }

    /// Notes where the keyboard is in the user's window, or moves on to the next window once that one left the screen.
    /// With a `group`, only a window of that group is next. While none of them is on screen, the user goes on in the
    /// window with `identifier`, and it is not put back.
    private static func keepUserWindowCurrent(besides identifier: String, group: String?) {
        guard let window = userWindow?.window else { return }
        if window.isKeyWindow {
            userWindow = UserWindow(window)
        } else if !window.isVisible, let next = frontmostWindow(besides: identifier, in: group) {
            userWindow = UserWindow(next)
        }
    }

    /// SwiftUI identifies each window of a group as `<group id>-AppWindow-<number>`.
    private static func isWindow(_ window: NSWindow, in group: String) -> Bool {
        window.identifier?.rawValue.hasPrefix("\(group)-") == true
    }

    private static func window(_ identifier: String) -> NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue == identifier }
    }

    /// The frontmost window the user could be in, of `group` if given. The one with `identifier` is left out, since it
    /// may be in front just because it is opening.
    private static func frontmostWindow(besides identifier: String, in group: String? = nil) -> NSWindow? {
        windowsFrontToBack.first { window in
            window.isVisible && window.canBecomeKey && window.styleMask.contains(.titled) && window.identifier?.rawValue != identifier
                && group.map { isWindow(window, in: $0) } != false
        }
    }

    /// Whether `window` has the keyboard or stands in front of `other`.
    private static func isAhead(_ window: NSWindow, of other: NSWindow) -> Bool {
        if window.isKeyWindow { return true }
        let ordered = windowsFrontToBack
        guard let windowIndex = ordered.firstIndex(of: window), let otherIndex = ordered.firstIndex(of: other) else {
            return false
        }
        return windowIndex < otherIndex
    }

    /// The app's windows front to back, panels included, which `NSApp.orderedWindows` leaves out.
    private static var windowsFrontToBack: [NSWindow] {
        var windows: [NSWindow] = []
        NSApp.enumerateWindows(options: .orderedFrontToBack) { window, _ in windows.append(window) }
        return windows
    }
}
