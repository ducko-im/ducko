import AppKit
import SwiftUI

/// Gives the window it is in the shape of the picture, when it opens and whenever that shape changes, as `CallWindowFitting`
/// decides.
struct CallWindowShaper: NSViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Nil before the first frame.
    let shown: CallWindowShape?
    /// A window that opens again keeps this view, and what is shown can be the same as before.
    let isOpen: Bool
    let onClose: () -> Void

    func makeNSView(context _: Context) -> CallWindowShapingView {
        CallWindowShapingView()
    }

    func updateNSView(_ view: CallWindowShapingView, context _: Context) {
        view.onClose = onClose
        view.reducesMotion = reduceMotion
        view.shown = shown
        view.isOpen = isOpen
    }
}

final class CallWindowShapingView: NSView {
    /// How long a shared screen keeps a new size until the window follows. It would otherwise jump along with a window that is
    /// resized at the other side.
    private static let settlingTime: Duration = .seconds(1)

    fileprivate var onClose: () -> Void = {}
    fileprivate var reducesMotion = false
    fileprivate var shown: CallWindowShape? {
        didSet {
            if shown != oldValue { follow() }
        }
    }

    fileprivate var isOpen = false {
        didSet {
            if isOpen, !oldValue { shapeWindow() }
        }
    }

    private var fitting = CallWindowFitting()
    /// Where an animation that still runs takes the window.
    private var destination: CGRect?
    private var settling: Task<Void, Never>?
    private var observations: [any NSObjectProtocol] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // SwiftUI takes full screen from every window of the app but a document's, whatever `windowFullScreenBehavior` says, and
        // does so after this.
        Task { [weak window] in window?.collectionBehavior.insert(.fullScreenPrimary) }
        observations.forEach(NotificationCenter.default.removeObserver)
        observations = [
            observe(NSWindow.willCloseNotification) { $0.windowWillClose() },
            // The picture can have changed its shape meanwhile.
            observe(NSWindow.didExitFullScreenNotification) { $0.shapeWindow() }
        ].compactMap(\.self)
        shapeWindow()
    }

    private func observe(_ name: Notification.Name, _ action: @escaping @MainActor (CallWindowShapingView) -> Void) -> (any NSObjectProtocol)? {
        window.map { window in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self.map(action) }
            }
        }
    }

    private func follow() {
        settling?.cancel()
        settling = nil
        guard shown?.isScreen == true, fitting.fitted?.isScreen == true else { return shapeWindow() }
        settling = Task { [weak self] in
            try? await Task.sleep(for: Self.settlingTime)
            guard !Task.isCancelled else { return }
            self?.shapeWindow()
        }
    }

    private func windowWillClose() {
        // The window opens again as it closes, and not as large as for a screen.
        if let window, let place, let frame = fitting.frameAfterScreen(at: place) { window.setFrame(frame, display: false) }
        settling?.cancel()
        settling = nil
        fitting = CallWindowFitting()
        destination = nil
        onClose()
    }

    private var place: CallWindowFitting.Place? {
        guard let window, let screen = window.screen ?? NSScreen.main else { return nil }
        return CallWindowFitting.Place(
            window: destination ?? window.frame, barHeight: window.frame.height - window.contentLayoutRect.height,
            screen: screen.visibleFrame, scale: screen.backingScaleFactor
        )
    }

    private func shapeWindow() {
        guard let window, let shown, shown.size.width > 0, shown.size.height > 0, !window.styleMask.contains(.fullScreen),
              let place, let frame = fitting.frame(for: shown, at: place), frame != place.window else { return }
        guard window.isVisible, !reducesMotion else {
            destination = nil
            return window.setFrame(frame, display: true)
        }
        destination = frame
        NSAnimationContext.runAnimationGroup { context in
            context.duration = window.animationResizeTime(frame)
            window.animator().setFrame(frame, display: true)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                if self?.destination == frame { self?.destination = nil }
            }
        }
    }
}
