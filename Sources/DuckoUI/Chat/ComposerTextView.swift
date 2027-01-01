import AppKit
import Carbon.HIToolbox
import SwiftUI

/// The text view a chat's text is typed in: the composer, and a sent message's bubble while it is edited. A SwiftUI
/// text field cannot take a pasted file or image: its cell supplies a field editor of its own, which pastes a file's
/// path and never offers Paste for an image.
final class ComposerTextView: NSTextView {
    /// Where Paste reads from.
    var pasteboard: NSPasteboard = .general
    /// Whether a pasted file or image is added as an attachment. Without it, Paste takes only text. A dropped file is
    /// added either way.
    var acceptsAttachments = false
    /// Runs before the user's own key, shortcut, paste or drop changes the text.
    var onWillEdit: @MainActor () -> Void = {}
    var onSubmit: @MainActor () -> Void = {}
    var onCancel: @MainActor () -> Void = {}
    /// Returns whether it handled the key. Otherwise ↑ moves the cursor.
    var onUpArrow: @MainActor () -> Bool = { false }
    var onAttachments: @MainActor (ComposerPasteboard.Attachment) -> Void = { _ in }
    var onMoveToWindow: @MainActor () -> Void = {}
    /// Whether a drop of the drag over the field would add an attachment rather than insert text.
    private var attachesDrag = false

    static let font = NSFont.preferredFont(forTextStyle: .body)

    /// A scroll view around a new text view, which grows with its text and scrolls once that is taller than the
    /// scroll view.
    static func makeScrollView() -> NSScrollView {
        let textView = ComposerTextView(usingTextLayoutManager: true)
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        // As SwiftUI's text fields offer it.
        textView.writingToolsBehavior = .limited
        textView.drawsBackground = false
        textView.font = font
        textView.textColor = .textColor
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        // An overlay scroller takes no width, so a row measured offscreen is as tall as the one on screen.
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        return scrollView
    }

    /// The size of the text laid out at most `width` wide, at most `maxLines` lines high. With `hugsText`, it is as
    /// wide as its widest line, as a bubble showing the text would be, or as `placeholder` while there is no text.
    /// Otherwise it fills `width`.
    func fittingSize(width: CGFloat, maxLines: Int, hugsText: Bool, placeholder: String) -> CGSize {
        // Laid out at `width` to measure, then put back, since the scroll view sizes the text view to what it shows.
        let shownWidth = frame.width
        setFrameSize(NSSize(width: width, height: frame.height))
        defer { setFrameSize(NSSize(width: shownWidth, height: frame.height)) }
        let lineHeight = Self.lineHeight
        let maxHeight = lineHeight * CGFloat(maxLines)
        var textHeight = lineHeight
        var textWidth: CGFloat = 0
        if let layoutManager = textLayoutManager {
            if hugsText {
                layoutManager.ensureLayout(for: layoutManager.documentRange)
                textWidth = layoutManager.usageBoundsForTextContainer.width
            }
            // Only as far as the height counts, since laying out thousands of lines takes seconds.
            layoutManager.enumerateTextLayoutFragments(
                from: layoutManager.documentRange.location, options: [.ensuresLayout, .ensuresExtraLineFragment]
            ) { fragment in
                textHeight = max(textHeight, fragment.layoutFragmentFrame.maxY)
                return textHeight < maxHeight
            }
        }
        let height = min(textHeight, maxHeight).rounded(.up)
        guard hugsText else { return CGSize(width: width, height: height) }
        if string.isEmpty {
            textWidth = NSAttributedString(string: placeholder, attributes: [.font: Self.font]).size().width
        }
        let hugged = (textWidth + Self.insertionPointWidth).rounded(.up)
        return CGSize(width: min(hugged, width), height: height)
    }

    /// Kept beside the text so a line that ends at the hugged width keeps its last character and the cursor after it.
    static let insertionPointWidth: CGFloat = 1

    fileprivate static let lineHeight = NSLayoutManager().defaultLineHeight(for: font)

    // MARK: - Keys

    /// ⌘Z and ⇧⌘Z come here before the Edit menu undoes or redoes, so the undo acts on the text the tab holds.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self {
            onWillEdit()
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let wasComposing = hasMarkedText()
        onWillEdit()
        let keyCode = Int(event.keyCode)
        let isReturn = keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter
        // Return and Esc end a composition. When `onWillEdit` has just finished it while catching up with the tab's
        // text, they have nothing left to do.
        if wasComposing, !hasMarkedText(), isReturn || keyCode == kVK_Escape {
            return
        }
        // With text marked, Return commits the input method's composition.
        guard isReturn, !hasMarkedText() else {
            super.keyDown(with: event)
            return
        }
        if event.modifierFlags.isDisjoint(with: [.shift, .option]) {
            onSubmit()
        } else {
            insertText("\n", replacementRange: selectedRange())
        }
    }

    override func moveUp(_ sender: Any?) {
        guard !onUpArrow() else { return }
        super.moveUp(sender)
    }

    override func cancelOperation(_: Any?) {
        onCancel()
    }

    /// Tab moves the keyboard on, as in a text field, rather than typing a tab.
    override func insertTab(_: Any?) {
        window?.selectNextKeyView(self)
    }

    override func insertBacktab(_: Any?) {
        window?.selectPreviousKeyView(self)
    }

    // MARK: - Paste

    /// Paste and its Match Style and rich text variants, which all paste as Paste does: the text is plain anyway.
    private static let pasteActions: Set<Selector> = [#selector(paste(_:)), #selector(pasteAsPlainText(_:)), #selector(pasteAsRichText(_:))]

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let action = menuItem.action, Self.pasteActions.contains(action) else { return super.validateMenuItem(menuItem) }
        return isEditable && canPaste
    }

    /// Decided from the pasteboard's types alone, as reading its contents outside a paste raises the system's
    /// clipboard-access alert. Files are only ever attached, never pasted as their names.
    private var canPaste: Bool {
        if acceptsAttachments {
            return ComposerPasteboard.offersAttachment(pasteboard) || ComposerPasteboard.offersText(pasteboard)
        }
        return ComposerPasteboard.offersText(pasteboard) && pasteboard.types?.contains(.fileURL) != true
    }

    override func paste(_: Any?) {
        onWillEdit()
        switch ComposerPasteboard.paste(on: pasteboard) {
        case let .text(text):
            insertText(text, replacementRange: selectedRange())
        case let .attachment(attachment):
            if acceptsAttachments {
                onAttachments(attachment)
            }
        case nil:
            break
        }
    }

    override func pasteAsPlainText(_ sender: Any?) {
        paste(sender)
    }

    override func pasteAsRichText(_ sender: Any?) {
        paste(sender)
    }

    // MARK: - Drops

    /// Text and links, which the text view inserts itself. A file and a browser's picture come with an address, so drags of
    /// them arrive here too. The text view matches text only by its older type name: with `.string` it refuses a drag of
    /// text.
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        [NSPasteboard.PasteboardType("NSStringPboardType"), .URL]
    }

    /// Asks the text view only about a drag that attaches nothing, since it refuses files. The answer holds until the drag
    /// leaves.
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        attachesDrag = ComposerPasteboard.offersDroppedAttachment(sender.draggingPasteboard)
        return attachesDrag ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        attachesDrag ? .copy : super.draggingUpdated(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        attachesDrag || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        onWillEdit()
        guard case let .attachment(attachment) = ComposerPasteboard.drop(on: sender.draggingPasteboard) else {
            return super.performDragOperation(sender)
        }
        onAttachments(attachment)
        return true
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        if !attachesDrag { super.concludeDragOperation(sender) }
    }

    // MARK: - Window

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onMoveToWindow()
    }
}

// MARK: - ComposerTextEditor

extension VerticalAlignment {
    private enum ComposerLastLine: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context[VerticalAlignment.center]
        }
    }

    /// The middle of a composer's last line. Views beside the composer in a row aligned on it are centered on a single
    /// line and stay beside the last line as the text grows.
    static let composerLastLine = VerticalAlignment(ComposerLastLine.self)
}

/// A `ComposerTextView` bound to a tab's text. The composer's one editor serves every tab, so it installs a tab's text
/// when the tab changes. While the user types, it keeps its own selection and undo.
struct ComposerTextEditor: View {
    @Binding var text: String
    /// The tab `text` belongs to.
    let owner: ObjectIdentifier
    let placeholder: String
    let maxLines: Int
    /// Whether the editor is as wide as its text, as a bubble showing the text is, rather than as wide as it is offered.
    var hugsText = false
    /// Whether a pasted file or image goes to `onAttachments`. A dropped file goes there either way.
    let acceptsAttachments: Bool
    /// Set by the composer, so the chat window can find it.
    var reference: MessageFieldReference?
    let accessibilityIdentifier: String
    /// Asks the editor to take the keyboard, with the cursor at the end, once it is in a window.
    var takesFocus = false
    var onFocusTaken: @MainActor () -> Void = {}
    /// Runs once the user's own edit, such as typing, a paste, or an undo, is in `text`. Text set by the app, such as
    /// another tab's draft, doesn't count.
    var onUserEdit: @MainActor () -> Void = {}
    let onSubmit: @MainActor () -> Void
    let onCancel: @MainActor () -> Void
    var onUpArrow: @MainActor () -> Bool = { false }
    let onAttachments: @MainActor (ComposerPasteboard.Attachment) -> Void

    var body: some View {
        let halfLine = ComposerTextView.lineHeight / 2
        Representable(editor: self)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholder)
                        .font(.body)
                        .foregroundStyle(.tertiary)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            // The text has no inset, so the last line ends at the editor's bottom edge.
            .alignmentGuide(.composerLastLine) { $0[.bottom] - halfLine }
    }

    private struct Representable: NSViewRepresentable {
        private static let idealWidth: CGFloat = 200
        /// The width text that hugs is laid out at when offered any width. Finite, since an infinite one breaks the
        /// window's geometry.
        private static let unboundedHuggingWidth: CGFloat = 4000

        let editor: ComposerTextEditor

        func makeCoordinator() -> Coordinator {
            Coordinator(editor)
        }

        func makeNSView(context: Context) -> NSScrollView {
            let scrollView = ComposerTextView.makeScrollView()
            if let textView = scrollView.documentView as? ComposerTextView {
                context.coordinator.attach(to: textView)
            }
            return scrollView
        }

        func updateNSView(_ scrollView: NSScrollView, context: Context) {
            guard let textView = scrollView.documentView as? ComposerTextView else { return }
            context.coordinator.apply(editor, to: textView)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView scrollView: NSScrollView, context _: Context) -> CGSize? {
            guard let textView = scrollView.documentView as? ComposerTextView else { return nil }
            // An unspecified or unbounded width asks for the ideal size. Text that wraps and fills its width has none
            // of its own, and laying it out at an infinite width breaks the window's geometry.
            let proposed = proposal.width.flatMap { $0.isFinite ? $0 : nil }
            if editor.hugsText {
                return textView.fittingSize(
                    width: proposed ?? Self.unboundedHuggingWidth, maxLines: editor.maxLines, hugsText: true, placeholder: editor.placeholder
                )
            }
            // Text that fills its width is measured at the width it is offered. A zero or missing width is measured at
            // the width the text is shown at instead: SwiftUI asks for those on every change, and measuring at another
            // width throws away the layout the text is shown with.
            let shownWidth = textView.frame.width > 0 ? textView.frame.width : Self.idealWidth
            let layoutWidth = proposed.flatMap { $0 > 0 ? $0 : nil } ?? shownWidth
            let size = textView.fittingSize(width: layoutWidth, maxLines: editor.maxLines, hugsText: false, placeholder: editor.placeholder)
            return CGSize(width: proposed ?? Self.idealWidth, height: size.height)
        }
    }

    /// Subclasses `NSObject` solely to adopt `NSTextViewDelegate` and `NSTextStorageDelegate`.
    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate, @MainActor NSTextStorageDelegate {
        private(set) var editor: ComposerTextEditor
        private weak var textView: ComposerTextView?
        /// The editor's own, so that ⌘Z in the composer never undoes typing in an edited bubble, nor the other way round.
        private let undo = UndoManager()
        /// Set while the editor's text is installed, which is no typing to write back.
        private var isApplying = false
        private var isFocusPending = false

        init(_ editor: ComposerTextEditor) {
            self.editor = editor
        }

        func attach(to textView: ComposerTextView) {
            self.textView = textView
            textView.delegate = self
            // Undo changes the text without telling the text view's delegate, so the text is read from its storage.
            textView.textStorage?.delegate = self
            textView.onWillEdit = { [weak self] in self?.catchUpBeforeEdit() }
            textView.onSubmit = { [weak self] in self?.editor.onSubmit() }
            textView.onCancel = { [weak self] in self?.editor.onCancel() }
            textView.onUpArrow = { [weak self] in self?.editor.onUpArrow() ?? false }
            textView.onAttachments = { [weak self] in self?.editor.onAttachments($0) }
            textView.onMoveToWindow = { [weak self, weak textView] in
                guard let self, let textView else { return }
                takeFocusIfAsked(textView)
            }
            apply(editor, to: textView, installing: true)
        }

        /// Applies `editor` once the SwiftUI update in progress is over. Changing the text view's text posts
        /// accessibility notifications, and one posted from inside the update fails the accessibility action that
        /// caused it, such as pressing another tab. Applies of one turn are taken together. A view outside a window,
        /// such as the one a transcript row is measured with, posts no notifications and is measured right after, so it
        /// takes the text at once, in place of any apply still waiting.
        func apply(_ editor: ComposerTextEditor, to textView: ComposerTextView) {
            pendingEditor = editor
            guard textView.window != nil else {
                applyPending()
                return
            }
            guard pendingApply == nil else { return }
            pendingApply = Task { [weak self] in
                guard !Task.isCancelled else { return }
                self?.applyPending()
            }
        }

        /// The apply waiting for the SwiftUI update to end.
        private(set) var pendingApply: Task<Void, Never>?
        private var pendingEditor: ComposerTextEditor?

        /// Brings the view up to date before the user's key, shortcut, paste or drop changes its text, so the edit never
        /// lands in text the tab no longer holds, nor writes that text back. Two things can lag behind: the apply still
        /// waiting, and a change to the tab's text SwiftUI has not passed on yet, as when Return has just emptied the
        /// draft and the next key, or ⌘Z, is already queued.
        func catchUpBeforeEdit() {
            applyPending()
            // A composition open then is finished by the apply, since the tab's text already holds it.
            guard let textView, !textView.string.utf16.elementsEqual(editor.text.utf16) else { return }
            apply(editor, to: textView, installing: false)
        }

        /// Applies the editor waiting for the SwiftUI update to end, if any.
        func applyPending() {
            pendingApply?.cancel()
            pendingApply = nil
            guard let textView, let editor = pendingEditor else { return }
            pendingEditor = nil
            apply(editor, to: textView, installing: editor.owner != self.editor.owner)
        }

        private func apply(_ editor: ComposerTextEditor, to textView: ComposerTextView, installing ownerChanged: Bool) {
            let text = editor.text
            // Compared by UTF-16 content: `==` takes a precomposed and a decomposed accent for the same text.
            let replacesText = ownerChanged || !textView.string.utf16.elementsEqual(text.utf16)
            isApplying = true
            defer { isApplying = false }
            if replacesText, textView.hasMarkedText() {
                // A composition open as the text is replaced is finished as it stands. The text it was typed in
                // already holds it, so the input method carries none of it into the new text, where it would show twice.
                // Finishing it edits the view's text, which is no typing to write back over the text installed here.
                textView.unmarkText()
                textView.inputContext?.discardMarkedText()
            }
            self.editor = editor
            textView.acceptsAttachments = editor.acceptsAttachments
            textView.setAccessibilityIdentifier(editor.accessibilityIdentifier)
            textView.setAccessibilityPlaceholderValue(editor.placeholder)
            editor.reference?.textView = textView
            if replacesText {
                textView.string = text
                // Undo entries recorded against the replaced text would apply to ranges of other text.
                undo.removeAllActions()
                textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
                textView.enclosingScrollView?.invalidateIntrinsicContentSize()
            }
            takeFocusIfAsked(textView)
        }

        /// Deferred, since taking the keyboard changes state that the view update in progress reads.
        private func takeFocusIfAsked(_ textView: ComposerTextView) {
            guard editor.takesFocus, textView.window != nil, !isFocusPending else { return }
            isFocusPending = true
            Task { [weak self, weak textView] in
                guard let self else { return }
                isFocusPending = false
                guard editor.takesFocus, let textView, let window = textView.window, window.makeFirstResponder(textView) else { return }
                textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
                editor.onFocusTaken()
            }
        }

        // MARK: - NSTextViewDelegate

        func undoManager(for _: NSTextView) -> UndoManager? {
            undo
        }

        // MARK: - NSTextStorageDelegate

        func textStorage(
            _ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range _: NSRange, changeInLength _: Int
        ) {
            guard !isApplying, editedMask.contains(.editedCharacters) else { return }
            editor.text = textStorage.string
            editor.onUserEdit()
            textView?.enclosingScrollView?.invalidateIntrinsicContentSize()
        }
    }
}
