import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct ComposerTextViewTests {
    /// One tab's text, and what the editor reported for it.
    @MainActor
    final class Tab {
        var text: String
        var userEdits = 0
        /// The tab's text as the last of the user's edits was reported.
        var textAtLastEdit: String?
        var submits = 0
        var cancels = 0
        var attachments: [ComposerPasteboard.Attachment] = []
        var upArrows = 0
        /// What the tab answers to ↑: whether it handled the key.
        var handlesUpArrow = false

        init(_ text: String = "") {
            self.text = text
        }

        func editor(acceptsAttachments: Bool = true) -> ComposerTextEditor {
            ComposerTextEditor(
                text: Binding(get: { self.text }, set: { self.text = $0 }),
                owner: ObjectIdentifier(self),
                placeholder: "Message",
                maxLines: 5,
                acceptsAttachments: acceptsAttachments,
                accessibilityIdentifier: "message-field",
                onUserEdit: {
                    self.userEdits += 1
                    self.textAtLastEdit = self.text
                },
                onSubmit: { self.submits += 1 },
                onCancel: { self.cancels += 1 },
                onUpArrow: {
                    self.upArrows += 1
                    return self.handlesUpArrow
                },
                onAttachments: { self.attachments.append($0) }
            )
        }
    }

    /// A text view bound to `tab`, reading `board`, in a window of its own.
    @MainActor
    final class Fixture {
        let window: NSWindow
        let textView: ComposerTextView
        let coordinator: ComposerTextEditor.Coordinator

        init(_ tab: Tab, board: ComposerPasteboardTests.Board? = nil, acceptsAttachments: Bool = true, window: NSWindow? = nil) throws {
            let window = window ?? NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true
            )
            window.isReleasedWhenClosed = false
            let scrollView = ComposerTextView.makeScrollView()
            scrollView.frame = NSRect(x: 0, y: 0, width: 300, height: 100)
            window.contentView?.addSubview(scrollView)
            let textView = try #require(scrollView.documentView as? ComposerTextView)
            if let board {
                textView.pasteboard = board.pasteboard
            }
            self.coordinator = ComposerTextEditor.Coordinator(tab.editor(acceptsAttachments: acceptsAttachments))
            coordinator.attach(to: textView)
            self.window = window
            self.textView = textView
        }

        /// Applies `editor` as a view update does, and waits for it to take effect.
        func apply(_ editor: ComposerTextEditor) async {
            coordinator.apply(editor, to: textView)
            await coordinator.pendingApply?.value
        }

        /// Types `text` at the selection as one undoable step.
        func type(_ text: String) {
            let undo = textView.undoManager
            undo?.groupsByEvent = false
            undo?.beginUndoGrouping()
            textView.insertText(text, replacementRange: textView.selectedRange())
            undo?.endUndoGrouping()
            textView.breakUndoCoalescing()
        }

        func press(_ keyCode: Int, characters: String = "\r", modifiers: NSEvent.ModifierFlags = []) throws {
            try textView.keyDown(with: .keyDown(keyCode, characters: characters, modifiers: modifiers, in: window))
        }

        /// Offers a key equivalent to the window's views, as AppKit does before the menu bar sees it, and returns
        /// whether a view took it.
        func pressShortcut(_ keyCode: Int, characters: String, modifiers: NSEvent.ModifierFlags) throws -> Bool {
            try window.performKeyEquivalent(with: .keyDown(keyCode, characters: characters, modifiers: modifiers, in: window))
        }
    }

    private static let pasteItem = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "")
    private static let pasteAndMatchStyleItem = NSMenuItem(
        title: "Paste and Match Style", action: #selector(NSTextView.pasteAsPlainText(_:)), keyEquivalent: ""
    )

    // MARK: - Paste

    @Test(arguments: [true, false])
    func `Paste is offered for an image only where attachments are taken, and for text everywhere`(acceptsAttachments: Bool) throws {
        let board = ComposerPasteboardTests.Board()
        let fixture = try Fixture(Tab(), board: board, acceptsAttachments: acceptsAttachments)

        try board.write([[.png: ComposerPasteboardTests.image(.png)]])
        #expect(fixture.textView.validateMenuItem(Self.pasteItem) == acceptsAttachments)

        board.write([[.string: ComposerPasteboardTests.text("hello")]])
        #expect(fixture.textView.validateMenuItem(Self.pasteItem))
    }

    @Test func `pasting text that comes with an image inserts the text at the selection`() throws {
        let board = ComposerPasteboardTests.Board()
        let tab = Tab("Hi there")
        let fixture = try Fixture(tab, board: board)
        fixture.textView.setSelectedRange(NSRange(location: 3, length: 5))
        try board.write([[.string: ComposerPasteboardTests.text("you"), .png: ComposerPasteboardTests.image(.png)]])

        fixture.textView.paste(nil)

        #expect(tab.text == "Hi you")
        #expect(tab.attachments.isEmpty)
    }

    @Test(arguments: [false, true])
    func `pasting an address or a caption beside an image inserts it`(isRichText: Bool) throws {
        let board = ComposerPasteboardTests.Board()
        let tab = Tab()
        let fixture = try Fixture(tab, board: board)
        let text: [NSPasteboard.PasteboardType: Data] = if isRichText {
            try [.rtf: ComposerPasteboardTests.rtf("A caption")]
        } else {
            [.URL: ComposerPasteboardTests.text(ComposerPasteboardTests.imageAddress)]
        }
        try board.write([text, [.png: ComposerPasteboardTests.image(.png)]])

        fixture.textView.paste(nil)

        #expect(tab.text == (isRichText ? "A caption" : ComposerPasteboardTests.imageAddress))
        #expect(tab.attachments.isEmpty)
    }

    @Test(arguments: [false, true])
    func `pasting an image that carries its own address beside a caption inserts the caption`(captionFirst: Bool) throws {
        let board = ComposerPasteboardTests.Board()
        let tab = Tab()
        let fixture = try Fixture(tab, board: board)
        let image = try [NSPasteboard.PasteboardType.png: ComposerPasteboardTests.image(.png), .string: ComposerPasteboardTests.text(ComposerPasteboardTests.imageAddress)]
        let caption = try [NSPasteboard.PasteboardType.rtf: ComposerPasteboardTests.rtf("A caption")]
        board.write(captionFirst ? [caption, image] : [image, caption])

        fixture.textView.paste(nil)

        #expect(tab.text == "A caption")
        #expect(tab.attachments.isEmpty)
    }

    @Test func `pasting rich text inserts its plain text`() throws {
        let board = ComposerPasteboardTests.Board()
        let tab = Tab()
        let fixture = try Fixture(tab, board: board)
        try board.write([[.rtf: ComposerPasteboardTests.rtf("Plain words")]])

        fixture.textView.paste(nil)

        #expect(tab.text == "Plain words")
    }

    @Test func `pasting an image with empty text attaches the image`() throws {
        let board = ComposerPasteboardTests.Board()
        let tab = Tab()
        let fixture = try Fixture(tab, board: board)
        let image = try ComposerPasteboardTests.image(.png)
        board.write([[.png: image, .string: ComposerPasteboardTests.text("")]])

        fixture.textView.paste(nil)

        #expect(tab.attachments == [.image(image, name: "Pasted Image")])
        #expect(tab.text.isEmpty)
    }

    @Test func `an edited message's text takes no files, so Paste is off and pastes nothing, not even their names`() throws {
        let board = ComposerPasteboardTests.Board()
        let tab = Tab("Draft")
        let fixture = try Fixture(tab, board: board, acceptsAttachments: false)
        let file = URL(fileURLWithPath: "/tmp/notes.txt")
        board.write([[.fileURL: ComposerPasteboardTests.text(file.absoluteString), .string: ComposerPasteboardTests.text("notes.txt")]])

        #expect(!fixture.textView.validateMenuItem(Self.pasteItem))
        #expect(!fixture.textView.validateMenuItem(Self.pasteAndMatchStyleItem))
        fixture.textView.paste(nil)
        fixture.textView.pasteAsPlainText(nil)

        #expect(tab.text == "Draft")
        #expect(tab.attachments.isEmpty)
    }

    @Test func `Paste and Match Style attaches a copied file, as Paste does`() throws {
        let board = ComposerPasteboardTests.Board()
        let tab = Tab()
        let fixture = try Fixture(tab, board: board)
        let file = URL(fileURLWithPath: "/tmp/notes.txt")
        board.write([[.fileURL: ComposerPasteboardTests.text(file.absoluteString), .string: ComposerPasteboardTests.text("notes.txt")]])

        #expect(fixture.textView.validateMenuItem(Self.pasteAndMatchStyleItem))
        fixture.textView.pasteAsPlainText(nil)

        #expect(tab.attachments == [.files([file])])
        #expect(tab.text.isEmpty)
    }

    // MARK: - Keys

    @Test func `Return submits, Shift+Return and Option+Return break the line at the selection, and Esc cancels`() throws {
        let tab = Tab("ab")
        let fixture = try Fixture(tab)
        fixture.textView.setSelectedRange(NSRange(location: 1, length: 0))

        try fixture.press(kVK_Return)
        try fixture.press(kVK_Return, modifiers: .shift)
        try fixture.press(kVK_Return, modifiers: .option)
        fixture.textView.cancelOperation(nil)

        #expect(tab.submits == 1)
        #expect(tab.text == "a\n\nb")
        #expect(tab.cancels == 1)
    }

    @Test func `Return while an input method composes text does not submit`() throws {
        let tab = Tab()
        let fixture = try Fixture(tab)
        try #require(fixture.window.makeFirstResponder(fixture.textView))
        fixture.textView.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: fixture.textView.selectedRange())

        try fixture.press(kVK_Return)

        #expect(tab.submits == 0)
    }

    @Test func `Tab moves the keyboard on rather than typing a tab`() throws {
        let tab = Tab("ab")
        let fixture = try Fixture(tab)
        let next = NSTextField(frame: NSRect(x: 0, y: 150, width: 100, height: 20))
        fixture.window.contentView?.addSubview(next)
        fixture.textView.nextKeyView = next
        try #require(fixture.window.makeFirstResponder(fixture.textView))

        try fixture.press(kVK_Tab, characters: "\t")

        #expect(tab.text == "ab")
        #expect(fixture.window.firstResponder !== fixture.textView)
    }

    @Test(arguments: [false, true])
    func `↑ goes to the tab first, and moves the cursor only when the tab leaves it`(handled: Bool) throws {
        let tab = Tab("a\nb")
        tab.handlesUpArrow = handled
        let fixture = try Fixture(tab)
        fixture.textView.setSelectedRange(NSRange(location: 3, length: 0))

        fixture.textView.moveUp(nil)

        #expect(tab.upArrows == 1)
        #expect((fixture.textView.selectedRange().location == 3) == handled)
    }

    // MARK: - The user's own edits

    @Test func `typing and undoing it each count as the user's edit, with the new text in place`() throws {
        let tab = Tab()
        let fixture = try Fixture(tab)

        fixture.type("Hi")
        #expect(tab.userEdits == 1)
        #expect(tab.textAtLastEdit == "Hi")
        fixture.type("!")
        fixture.textView.undoManager?.undo()

        #expect(tab.userEdits == 3)
        #expect(tab.textAtLastEdit == "Hi")
    }

    @Test func `a paste counts as the user's edit`() throws {
        let board = ComposerPasteboardTests.Board()
        let tab = Tab()
        let fixture = try Fixture(tab, board: board)
        board.write([[.string: ComposerPasteboardTests.text("Hi")]])

        fixture.textView.paste(nil)

        #expect(tab.userEdits == 1)
        #expect(tab.textAtLastEdit == "Hi")
    }

    @Test func `text the app sets and another tab's text are no edit of the user's`() async throws {
        let first = Tab("First")
        let second = Tab("Second")
        let fixture = try Fixture(first)

        first.text = "Filled in"
        await fixture.apply(first.editor())
        #expect(fixture.textView.string == "Filled in")
        await fixture.apply(second.editor())
        #expect(fixture.textView.string == "Second")

        #expect(first.userEdits == 0)
        #expect(second.userEdits == 0)
    }

    // MARK: - Applying a tab's text

    @Test func `⌘Z undoes typing, and the tab's text follows`() throws {
        let tab = Tab()
        let fixture = try Fixture(tab)
        fixture.type("Hello")
        fixture.type(" world")

        fixture.textView.undoManager?.undo()

        #expect(fixture.textView.string == "Hello")
        #expect(tab.text == "Hello")
    }

    @Test(arguments: [false, true])
    func `an undo or redo before the tab's new text reaches the view leaves that new text`(redoes: Bool) throws {
        let tab = Tab()
        let fixture = try Fixture(tab)
        fixture.type("Hello")
        fixture.type(" world")
        if redoes {
            fixture.textView.undoManager?.undo()
            #expect(fixture.textView.undoManager?.canRedo == true)
        }
        try #require(fixture.window.makeFirstResponder(fixture.textView))
        // Return has emptied the draft, and the shortcut comes before SwiftUI passes the change on.
        tab.text = ""

        // The window offers the shortcut to its views first, and the composer leaves it for the Edit menu.
        #expect(try !fixture.pressShortcut(kVK_ANSI_Z, characters: "z", modifiers: redoes ? [.command, .shift] : .command))
        if redoes {
            fixture.textView.undoManager?.redo()
        } else {
            fixture.textView.undoManager?.undo()
        }

        #expect(tab.text.isEmpty)
        #expect(fixture.textView.string.isEmpty)
    }

    @Test func `undo in one text view leaves another's typing alone`() throws {
        let composer = Tab()
        let bubble = Tab()
        let first = try Fixture(composer)
        let second = try Fixture(bubble, window: first.window)
        first.type("Draft")
        second.type("Edit")

        // The typing undone is the first view's, though the second view's came after it.
        first.textView.undoManager?.undo()

        #expect(composer.text.isEmpty)
        #expect(bubble.text == "Edit")
    }

    @Test func `another tab's text is installed with the cursor at its end, and the earlier typing cannot be undone`() async throws {
        let first = Tab()
        let second = Tab("Other tab")
        let fixture = try Fixture(first)
        fixture.type("Typed")

        await fixture.apply(second.editor())

        #expect(fixture.textView.string == "Other tab")
        #expect(fixture.textView.selectedRange() == NSRange(location: 9, length: 0))
        #expect(fixture.textView.undoManager?.canUndo == false)
        #expect(first.text == "Typed")
    }

    @Test func `drafts that differ only in how an accent is encoded are each installed exactly`() async throws {
        let precomposed = Tab("caf\u{E9}")
        let decomposed = Tab("cafe\u{301}")
        let fixture = try Fixture(precomposed)

        await fixture.apply(decomposed.editor())
        #expect(Array(fixture.textView.string.unicodeScalars) == Array("cafe\u{301}".unicodeScalars))

        await fixture.apply(precomposed.editor())
        #expect(Array(fixture.textView.string.unicodeScalars) == Array("caf\u{E9}".unicodeScalars))
    }

    @Test func `a composition in progress when the tab changes stays with the tab it was typed in`() async throws {
        let first = Tab("ab")
        let second = Tab("xyz")
        let fixture = try Fixture(first)
        try #require(fixture.window.makeFirstResponder(fixture.textView))
        fixture.textView.setSelectedRange(NSRange(location: 2, length: 0))
        fixture.textView.setMarkedText("c", selectedRange: NSRange(location: 1, length: 0), replacementRange: fixture.textView.selectedRange())

        await fixture.apply(second.editor())

        #expect(first.text == "abc")
        #expect(second.text == "xyz")
        #expect(fixture.textView.string == "xyz")
        await fixture.apply(first.editor())
        #expect(fixture.textView.string == "abc")
    }

    /// A composition of "かな" in an empty composer, whose tab then gets a send that failed meanwhile put back ahead
    /// of it, before the view has the new text.
    private static func composingWhenTextComesBack() throws -> (Tab, Fixture) {
        let tab = Tab("")
        let fixture = try Fixture(tab)
        try #require(fixture.window.makeFirstResponder(fixture.textView))
        fixture.textView.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0), replacementRange: fixture.textView.selectedRange())
        try #require(tab.text == "かな")
        tab.text = "Hello\nかな"
        return (tab, fixture)
    }

    @Test func `the tab's new text replaces a composition in progress without the composition written back over it`() async throws {
        let (tab, fixture) = try Self.composingWhenTextComesBack()

        await fixture.apply(tab.editor())

        #expect(tab.text == "Hello\nかな")
        #expect(fixture.textView.string == "Hello\nかな")
    }

    @Test func `a key typed while composing, before the tab's new text reaches the view, edits that new text`() throws {
        let (tab, fixture) = try Self.composingWhenTextComesBack()

        try fixture.press(kVK_ANSI_X, characters: "x")

        #expect(tab.text == "Hello\nかなx")
        #expect(fixture.textView.string == "Hello\nかなx")
    }

    @Test(arguments: [kVK_Return, kVK_Escape])
    func `Return or Esc pressed to end a composition that catching up already ended does nothing more`(keyCode: Int) throws {
        let (tab, fixture) = try Self.composingWhenTextComesBack()

        try fixture.press(keyCode, characters: keyCode == kVK_Return ? "\r" : "\u{1B}")

        #expect(tab.text == "Hello\nかな")
        #expect(tab.submits == 0)
        #expect(tab.cancels == 0)
    }

    @Test func `a key pressed before a waiting apply edits the text that apply installs`() throws {
        let first = Tab("First")
        let second = Tab("Second")
        let fixture = try Fixture(first)
        try #require(fixture.window.makeFirstResponder(fixture.textView))
        fixture.coordinator.apply(second.editor(), to: fixture.textView)
        #expect(fixture.coordinator.pendingApply != nil)

        try fixture.press(kVK_ANSI_X, characters: "x")

        #expect(second.text == "Secondx")
        #expect(first.text == "First")
        #expect(fixture.textView.string == "Secondx")
    }

    @Test func `a key pressed before the tab's new text reaches the view edits that new text`() throws {
        let tab = Tab("Sent")
        let fixture = try Fixture(tab)
        try #require(fixture.window.makeFirstResponder(fixture.textView))
        // Return has emptied the draft, and the next key comes before SwiftUI passes the change on.
        tab.text = ""

        try fixture.press(kVK_ANSI_X, characters: "x")

        #expect(tab.text == "x")
        #expect(fixture.textView.string == "x")
    }

    @Test func `a paste before a waiting apply edits the text that apply installs`() throws {
        let board = ComposerPasteboardTests.Board()
        let first = Tab("First")
        let second = Tab("Second")
        let fixture = try Fixture(first, board: board)
        fixture.coordinator.apply(second.editor(), to: fixture.textView)
        #expect(fixture.coordinator.pendingApply != nil)
        board.write([[.string: ComposerPasteboardTests.text("x")]])

        fixture.textView.paste(nil)

        #expect(second.text == "Secondx")
        #expect(first.text == "First")
        #expect(fixture.textView.string == "Secondx")
    }

    @Test func `an apply out of a window takes the place of one still waiting`() async throws {
        let first = Tab("First")
        let second = Tab("Second")
        let third = Tab("Third")
        let fixture = try Fixture(first)
        fixture.coordinator.apply(second.editor(), to: fixture.textView)
        let waiting = fixture.coordinator.pendingApply
        fixture.textView.enclosingScrollView?.removeFromSuperview()

        fixture.coordinator.apply(third.editor(), to: fixture.textView)
        await waiting?.value

        #expect(fixture.textView.string == "Third")
        fixture.type("!")
        #expect(third.text == "Third!")
        #expect(second.text == "Second")
    }

    // MARK: - Size

    @Test func `measuring at another width leaves the shown width as it was`() throws {
        let fixture = try Fixture(Tab("Some words that wrap"))
        let shownWidth = fixture.textView.frame.width

        _ = fixture.textView.fittingSize(width: 60, maxLines: 5, hugsText: false, placeholder: "Message")

        #expect(fixture.textView.frame.width == shownWidth)
    }

    @Test func `text that hugs is as wide as its text, or as its placeholder while empty`() async throws {
        let tab = Tab("ok")
        let fixture = try Fixture(tab)
        let short = fixture.textView.fittingSize(width: 300, maxLines: 10, hugsText: true, placeholder: "Message")
        tab.text = ""
        await fixture.apply(tab.editor())
        let empty = fixture.textView.fittingSize(width: 300, maxLines: 10, hugsText: true, placeholder: "Message")

        let font = ComposerTextView.font
        let okWidth = NSAttributedString(string: "ok", attributes: [.font: font]).size().width
        let placeholderWidth = NSAttributedString(string: "Message", attributes: [.font: font]).size().width
        #expect(short.width == (okWidth + ComposerTextView.insertionPointWidth).rounded(.up))
        #expect(empty.width == (placeholderWidth + ComposerTextView.insertionPointWidth).rounded(.up))
    }

    @Test func `text grows one line at a time up to its line limit`() async throws {
        let tab = Tab("1")
        let fixture = try Fixture(tab)
        let oneLine = fixture.textView.fittingSize(width: 300, maxLines: 3, hugsText: false, placeholder: "").height
        tab.text = "1\n2"
        await fixture.apply(tab.editor())
        let twoLines = fixture.textView.fittingSize(width: 300, maxLines: 3, hugsText: false, placeholder: "").height
        tab.text = "1\n2\n3\n4\n5\n6"
        await fixture.apply(tab.editor())
        let sixLines = fixture.textView.fittingSize(width: 300, maxLines: 3, hugsText: false, placeholder: "").height

        let lineHeight = twoLines - oneLine
        #expect(lineHeight > 0)
        #expect(sixLines == oneLine + 2 * lineHeight)
    }

    @Test func `text far over its line limit is laid out only as far as it shows`() throws {
        let fixture = try Fixture(Tab(String(repeating: "a\n", count: 2000)))
        let layoutManager = try #require(fixture.textView.textLayoutManager)
        layoutManager.invalidateLayout(for: layoutManager.documentRange)

        _ = fixture.textView.fittingSize(width: fixture.textView.frame.width, maxLines: 5, hugsText: false, placeholder: "")

        var laidOut = 0
        layoutManager.enumerateTextLayoutFragments(from: layoutManager.documentRange.location) { fragment in
            guard fragment.state == .layoutAvailable else { return false }
            laidOut += 1
            return true
        }
        #expect((5 ... 100).contains(laidOut))
    }

    @Test func `text replaced within one tab puts the cursor at its end, and unchanged text keeps the selection`() async throws {
        let tab = Tab("Hello")
        let fixture = try Fixture(tab)
        fixture.textView.setSelectedRange(NSRange(location: 1, length: 2))

        await fixture.apply(tab.editor())
        #expect(fixture.textView.selectedRange() == NSRange(location: 1, length: 2))

        tab.text = "Restored text"
        await fixture.apply(tab.editor())
        #expect(fixture.textView.selectedRange() == NSRange(location: 13, length: 0))
    }
}
