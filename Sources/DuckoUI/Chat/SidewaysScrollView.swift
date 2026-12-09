import AppKit
import SwiftUI

/// Scrolls its content sideways, without a scroll bar. SwiftUI's scroll view keeps a vertical scroll it cannot use,
/// so the list around it would stop scrolling while the pointer is over the content. This one passes it on.
struct SidewaysScrollView<Content: View>: NSViewRepresentable {
    /// A hosting view starts with an environment of its own, so the text color and text selection of the bubble
    /// around it are carried over.
    private struct Hosted: View {
        let content: Content
        let environment: EnvironmentValues

        var body: some View {
            content.environment(\.self, environment)
        }
    }

    let content: Content

    func makeNSView(context: Context) -> SidewaysNSScrollView {
        let scrollView = SidewaysNSScrollView()
        // No scroll bar. With scroll bars set to always show, one takes height in the window that the transcript's
        // offscreen row measurement does not count, so the row would be cut short.
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.drawsBackground = false
        scrollView.verticalScrollElasticity = .none
        scrollView.documentView = NSHostingView(rootView: Hosted(content: content, environment: context.environment))
        return scrollView
    }

    func updateNSView(_ scrollView: SidewaysNSScrollView, context: Context) {
        guard let host = scrollView.documentView as? NSHostingView<Hosted> else { return }
        host.rootView = Hosted(content: content, environment: context.environment)
        host.frame.size = host.fittingSize
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scrollView: SidewaysNSScrollView, context: Context) -> CGSize? {
        guard let host = scrollView.documentView as? NSHostingView<Hosted> else { return nil }
        let size = host.fittingSize
        return CGSize(width: min(proposal.width ?? size.width, size.width), height: size.height)
    }
}

/// Passes a mostly vertical scroll gesture to the scroll view around it, keeping the direction a gesture began in
/// through its momentum. A mouse wheel's events have no phase, so each one is judged on its own.
final class SidewaysNSScrollView: NSScrollView {
    private var passesGesture = false

    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
            passesGesture = abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX)
        }
        if passesGesture, let outer = superview?.enclosingScrollView {
            outer.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}
