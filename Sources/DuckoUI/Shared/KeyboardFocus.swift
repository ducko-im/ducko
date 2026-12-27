import AppKit

/// What has the keyboard inside a window, so it can be handed back. A window that loses the keyboard to another one,
/// even for a moment, ends the editing of the text field the user was typing in, and getting the keyboard back does
/// not resume it.
@MainActor
public struct KeyboardFocus {
    /// Weak, because a SwiftUI control's responder kept past its control crashes once asked anything.
    private weak var responder: NSResponder?
    /// The selection in the text field being typed in, which starting to edit it again would otherwise replace with
    /// the whole text.
    private let selection: NSRange?

    public init(in window: NSWindow) {
        // A text field is typed in through the window's shared editor, which goes back to the window when editing
        // ends. The field itself is what can be given the keyboard again.
        if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSTextField {
            self.responder = field
            self.selection = editor.selectedRange()
        } else {
            self.responder = window.firstResponder
            self.selection = nil
        }
    }

    public func restore(in window: NSWindow) {
        // One that has left the window or been switched off since is passed over: asked to give it the keyboard, the
        // window would take the keyboard from whatever has it now and keep it for itself.
        guard let responder, responder !== window, (responder as? NSView).map({ $0.window === window }) ?? true,
              responder.acceptsFirstResponder else { return }
        if let field = responder as? NSTextField {
            guard field.currentEditor() == nil, window.makeFirstResponder(field) else { return }
            if let selection, let editor = field.currentEditor() {
                // The text can have changed since, and a range past its end would raise.
                let length = editor.string.utf16.count
                let location = min(selection.location, length)
                editor.selectedRange = NSRange(location: location, length: min(selection.length, length - location))
            }
        } else if window.firstResponder !== responder {
            window.makeFirstResponder(responder)
        }
    }
}
