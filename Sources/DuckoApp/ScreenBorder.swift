import AppKit
import DuckoCore
import DuckoUI

/// Marks the display or window the user shares, from their choice until sharing ends, whether or not Ducko is in front, hidden
/// or has a window open. Clicks go through it. It lives for the app's lifetime, since its observation never ends.
@MainActor
final class ScreenBorder {
    /// How often it is checked whether the border still lies on the shared window, which goes to the front without it.
    private static let orderInterval: Duration = .milliseconds(200)

    private struct Shared: Equatable {
        let place: any CallScreenPlace
        let kind: CallScreenKind

        static func == (left: Shared, right: Shared) -> Bool {
            left.place === right.place
        }
    }

    private var shared: Shared?
    private var panel: NSPanel?
    private var following: [Task<Void, Never>] = []

    init(environment: AppEnvironment) {
        Task { [weak self] in
            let screens = Observations { environment.callService.current?.screen }
            for await screen in screens {
                self?.show(screen.flatMap { screen in
                    screen.isOn ? screen.kind.map { Shared(place: screen.place, kind: $0) } : nil
                })
            }
        }
        Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didChangeScreenParametersNotification) {
                self?.follow()
            }
        }
    }

    private func show(_ shared: Shared?) {
        guard shared != self.shared else { return }
        self.shared = shared
        following.forEach { $0.cancel() }
        following = []
        panel?.orderOut(nil)
        panel = nil
        guard let shared else { return }
        panel = makePanel(for: shared.kind)
        following = [
            Task { [weak self] in
                for await _ in shared.place.frames() {
                    self?.follow()
                }
            }
        ]
        if case .window = shared.kind {
            following.append(Task { [weak self] in
                while !Task.isCancelled {
                    self?.keepOnWindow()
                    try? await Task.sleep(for: Self.orderInterval)
                }
            })
        }
    }

    private func makePanel(for kind: CallScreenKind) -> NSPanel {
        let panel = NSPanel.bare(titled: "Shared Screen")
        panel.ignoresMouseEvents = true
        panel.isExcludedFromWindowsMenu = true
        panel.hasShadow = false
        // The controls tell what is shared, in words.
        panel.setAccessibilityElement(false)
        switch kind {
        case .display:
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            // The other side would see it too.
            panel.sharingType = .none
        case .window:
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        }
        // Drawn by the window server, so that following a window costs no drawing.
        let view = NSView()
        view.wantsLayer = true
        view.layer?.borderColor = NSColor(Palette.sharedScreenBorder).cgColor
        view.layer?.borderWidth = ScreenBorderFrame.lineWidth
        view.layer?.cornerCurve = .continuous
        panel.contentView = view
        return panel
    }

    /// Goes where the shared display or window is now. Nothing marks a window that no screen shows.
    private func follow() {
        guard let shared, let panel else { return }
        let screens = NSScreen.screens.map { ScreenBorderFrame.Screen(frame: $0.frame, top: $0.visibleFrame.maxY) }
        guard let frame = shared.place.frame, let border = ScreenBorderFrame(around: frame, isWindow: shared.kind == .window, on: screens) else {
            return panel.orderOut(nil)
        }
        panel.contentView?.layer?.cornerRadius = border.cornerRadius
        if panel.frame != border.rect { panel.setFrame(border.rect, display: true) }
        guard !panel.isVisible else { return }
        panel.orderFrontRegardless()
        keepOnWindow()
    }

    /// Puts the border right above the shared window, so that whatever covers that covers the border too.
    private func keepOnWindow() {
        guard let panel, panel.isVisible, let id = shared?.place.windowID else { return }
        let options: CGWindowListOption = [.optionOnScreenAboveWindow, .optionIncludingWindow]
        guard let windows = CGWindowListCopyWindowInfo(options, id) as? [[CFString: Any]] else { return }
        let stack = windows.compactMap(ScreenBorderOrder.Window.init)
        guard let order = ScreenBorderOrder(of: CGWindowID(panel.windowNumber), on: id, in: stack), !order.isRight else { return }
        panel.level = NSWindow.Level(order.level)
        panel.order(.above, relativeTo: Int(id))
    }
}

/// Whether the border lies on the shared window, and not on others that cover it.
struct ScreenBorderOrder {
    struct Window {
        let id: CGWindowID
        let owner: pid_t
        let level: Int

        init(id: CGWindowID, owner: pid_t, level: Int) {
            self.id = id
            self.owner = owner
            self.level = level
        }

        init?(_ info: [CFString: Any]) {
            guard let id = info[kCGWindowNumber] as? CGWindowID, let owner = info[kCGWindowOwnerPID] as? pid_t,
                  let level = info[kCGWindowLayer] as? Int else { return nil }
            self.init(id: id, owner: owner, level: level)
        }
    }

    let isRight: Bool
    /// The shared window's.
    let level: Int

    /// Reads the order from `stack`, front to back. Nil when the shared window is not in it.
    init?(of border: CGWindowID, on shared: CGWindowID, in stack: [Window]) {
        guard let sharedIndex = stack.firstIndex(where: { $0.id == shared }) else { return nil }
        let window = stack[sharedIndex]
        self.level = window.level
        guard let index = stack.firstIndex(where: { $0.id == border }), index < sharedIndex, stack[index].level == window.level else {
            self.isRight = false
            return
        }
        // macOS puts a mark of its own on a shared window, which belongs to the window's app and stays in between.
        self.isRight = stack[index + 1 ..< sharedIndex].allSatisfy { $0.owner == window.owner }
    }
}
