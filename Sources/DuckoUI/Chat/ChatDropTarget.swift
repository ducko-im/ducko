import AppKit
import SwiftUI

/// Takes what is dragged onto a chat, wherever no text view in front of it does. An AppKit view, since SwiftUI's drop
/// modifiers can't load a file another app only promises.
struct ChatDropTarget: NSViewRepresentable {
    @Binding var isTargeted: Bool
    let onDrop: @MainActor (ComposerPasteboard.Attachment) -> Void

    func makeNSView(context _: Context) -> ChatDropView {
        ChatDropView()
    }

    func updateNSView(_ view: ChatDropView, context _: Context) {
        view.onTargetedChange = { isTargeted = $0 }
        view.onDrop = onDrop
    }
}

final class ChatDropView: NSView {
    var onTargetedChange: @MainActor (Bool) -> Void = { _ in }
    var onDrop: @MainActor (ComposerPasteboard.Attachment) -> Void = { _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes(ComposerPasteboard.droppableTypes)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Clicks go to the chat. Drags are looked up apart from this.
    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    /// Text has no place among the messages, so only what can be attached is taken. The answer holds until the drag leaves.
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard ComposerPasteboard.offersDroppedAttachment(sender.draggingPasteboard) else { return [] }
        onTargetedChange(true)
        return .copy
    }

    override func draggingExited(_: (any NSDraggingInfo)?) {
        onTargetedChange(false)
    }

    override func draggingEnded(_: any NSDraggingInfo) {
        onTargetedChange(false)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard case let .attachment(attachment) = ComposerPasteboard.drop(on: sender.draggingPasteboard) else { return false }
        onDrop(attachment)
        return true
    }
}
