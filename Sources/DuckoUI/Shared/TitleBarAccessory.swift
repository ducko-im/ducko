import AppKit
import SwiftUI

/// Puts `content` at the trailing end of the title bar of the window it is in. Unlike a toolbar item it never goes into the
/// menu of a toolbar that is too narrow: the title is cut short before that. A toolbar would also give every button of one item
/// the label or the tooltip of the first.
struct TitleBarAccessory<Content: View>: NSViewRepresentable {
    let content: Content

    func makeNSView(context _: Context) -> TitleBarAccessoryAnchor<Content> {
        TitleBarAccessoryAnchor(content: content)
    }

    func updateNSView(_ view: TitleBarAccessoryAnchor<Content>, context _: Context) {
        view.update(content)
    }
}

final class TitleBarAccessoryAnchor<Content: View>: NSView {
    private let accessory = NSTitlebarAccessoryViewController()
    private let host: NSHostingView<Content>

    init(content: Content) {
        self.host = NSHostingView(rootView: content)
        super.init(frame: .zero)
        accessory.layoutAttribute = .trailing
        accessory.view = host
        host.setFrameSize(host.fittingSize)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(_ content: Content) {
        host.rootView = content
        // The title bar decides the height.
        host.setFrameSize(NSSize(width: host.fittingSize.width, height: host.frame.height))
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow !== window else { return }
        accessory.removeFromParent()
        newWindow?.addTitlebarAccessoryViewController(accessory)
    }
}
