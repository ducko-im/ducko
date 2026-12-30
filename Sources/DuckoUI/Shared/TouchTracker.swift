import AppKit
import SwiftUI

extension View {
    /// Runs `action` with true when a finger touches the content of the view's window anywhere, and with false once the pointer
    /// moves in it again.
    func onWindowTouched(perform action: @escaping (Bool) -> Void) -> some View {
        background { TouchTracker(action: action) }
    }
}

private struct TouchTracker: NSViewRepresentable {
    let action: (Bool) -> Void

    func makeNSView(context _: Context) -> TouchTrackingView {
        TouchTrackingView()
    }

    func updateNSView(_ view: TouchTrackingView, context _: Context) {
        view.onChange = action
    }
}

/// Tells whether its window is used by touch or with a pointer. AppKit gives touches to gesture recognizers only, not to
/// event monitors, so a recognizer on the window's content notes each touch and leaves it to the others. A click says
/// nothing, since AppKit also turns a tap into one for views that don't handle touch. Only a pointing device moves the
/// pointer, so that ends the use by touch.
final class TouchTrackingView: NSView, NSGestureRecognizerDelegate {
    var onChange: (Bool) -> Void = { _ in }
    private(set) var isTouched = false
    private weak var observedView: NSView?
    private var recognizer: NSGestureRecognizer?
    private var pointerArea: NSTrackingArea?

    isolated deinit {
        stopObserving()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopObserving()
        guard let content = window?.contentView else { return }
        let recognizer = NSClickGestureRecognizer()
        recognizer.allowedTouchTypes = .direct
        recognizer.delegate = self
        content.addGestureRecognizer(recognizer)
        let pointerArea = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self)
        content.addTrackingArea(pointerArea)
        self.recognizer = recognizer
        self.pointerArea = pointerArea
        observedView = content
    }

    override func mouseMoved(with _: NSEvent) {
        note(isTouch: false)
    }

    // MARK: - NSGestureRecognizerDelegate

    func gestureRecognizer(_: NSGestureRecognizer, shouldAttemptToRecognizeWith _: NSEvent) -> Bool {
        false
    }

    func gestureRecognizer(_: NSGestureRecognizer, shouldReceive _: NSTouch) -> Bool {
        note(isTouch: true)
        return false
    }

    private func note(isTouch: Bool) {
        guard isTouch != isTouched else { return }
        isTouched = isTouch
        onChange(isTouch)
    }

    private func stopObserving() {
        recognizer.map { observedView?.removeGestureRecognizer($0) }
        recognizer = nil
        pointerArea.map { observedView?.removeTrackingArea($0) }
        pointerArea = nil
    }
}
