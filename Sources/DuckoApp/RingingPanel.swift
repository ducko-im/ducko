import AppKit
import DuckoCore
import DuckoUI
import SwiftUI

/// Shows an incoming call at the top right of the screen the pointer is on, above every app, and rings for it. The panel
/// never takes the keyboard and never brings Ducko to the front, also when the call is accepted. It lives for the app's
/// lifetime, since its observation never ends.
@MainActor
final class RingingPanel {
    private static let margin: CGFloat = 14

    private let model: IncomingCallModel
    private let ringtone = RepeatedSound(.ringtone, every: .seconds(3.8))
    private var panel: NSPanel?
    private var hosting: FirstMouseHostingView<IncomingCallView>?
    /// Where the panel's top right corner stays while its content changes.
    private var corner = NSPoint.zero
    /// What VoiceOver was told about the call shown last.
    private var announced: (callID: UUID, texts: Set<String>)?

    init(model: IncomingCallModel) {
        self.model = model
        Task { [weak self] in
            for await content in Observations({ model.content }) {
                self?.show(content)
            }
        }
    }

    private func show(_ content: IncomingCallContent?) {
        guard let content else {
            ringtone.stop()
            panel?.orderOut(nil)
            panel = nil
            hosting = nil
            return
        }
        if content.isAudible { ringtone.start() } else { ringtone.stop() }
        let view = IncomingCallView(content: content, model: model)
        if let hosting {
            hosting.rootView = view
        } else {
            open(view)
        }
        fitPanel()
        panel?.orderFrontRegardless()
        announce(content)
    }

    private func open(_ view: IncomingCallView) {
        let panel = NSPanel.bare(titled: "Incoming Call")
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hasShadow = true
        // A name too long for the panel shows in full as a tooltip.
        panel.allowsToolTipsWhenApplicationIsInactive = true
        let hosting = FirstMouseHostingView(rootView: view)
        panel.contentView = hosting
        self.panel = panel
        self.hosting = hosting
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
        corner = screen.map { NSPoint(x: $0.visibleFrame.maxX - Self.margin, y: $0.visibleFrame.maxY - Self.margin) } ?? .zero
    }

    private func fitPanel() {
        guard let panel, let hosting else { return }
        let size = hosting.fittingSize
        panel.setFrame(NSRect(x: corner.x - size.width, y: corner.y - size.height, width: size.width, height: size.height), display: true)
        // The shadow keeps the shape it was first drawn for.
        panel.invalidateShadow()
    }

    /// Says once what the panel shows, since VoiceOver does not move to a window that takes no focus.
    private func announce(_ content: IncomingCallContent) {
        let text = content.announcement
        if announced?.callID != content.callID { announced = (content.callID, []) }
        guard announced?.texts.insert(text).inserted == true else { return }
        NSAccessibility.announce(text)
    }
}

/// Takes clicks in a window that is never the key window. The first click would otherwise only be spent on the window.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }
}
