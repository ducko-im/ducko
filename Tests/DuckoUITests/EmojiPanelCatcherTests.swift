import AppKit
import DuckoCore
import DuckoTestSupport
import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct EmojiPanelCatcherTests {
    private final class Log {
        /// Kept here, since a view does not keep its window.
        var window: NSWindow?
        var inserted: [String] = []
        var ends = 0
        var turnsToText = 0
    }

    private func focusedCatcher() throws -> (view: EmojiPanelCatcherView, log: Log) {
        let log = Log()
        let view = EmojiPanelCatcherView(usingTextLayoutManager: true)
        view.onInsert = { log.inserted.append($0) }
        view.onEnd = { log.ends += 1 }
        view.onTurnToText = { log.turnsToText += 1 }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(view)
        try #require(window.makeFirstResponder(view))
        log.window = window
        return (view, log)
    }

    @Test(arguments: [false, true])
    func `an insertion is passed on, kept nowhere and ends the wait`(isAttributed: Bool) throws {
        let (view, log) = try focusedCatcher()

        view.insertText(isAttributed ? NSAttributedString(string: "👀") : "👀", replacementRange: NSRange(location: NSNotFound, length: 0))

        #expect(log.inserted == ["👀"])
        #expect(log.ends == 1)
        #expect(view.string.isEmpty)
    }

    @Test func `the wait ends when the keyboard goes elsewhere`() throws {
        let (_, log) = try focusedCatcher()

        log.window?.makeFirstResponder(nil)

        #expect(log.ends == 1)
        #expect(log.inserted.isEmpty)
    }

    /// The panel was closed without a choice, and the user opens it for their text.
    @Test func `the wait ends when the menu bar opens, but not for another menu`() throws {
        let (view, log) = try focusedCatcher()
        let mainMenu = NSMenu()
        let previous = NSApp.mainMenu
        NSApp.mainMenu = mainMenu
        defer { NSApp.mainMenu = previous }

        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: NSMenu())
        #expect(log.ends == 0)
        #expect(log.window?.firstResponder === view)

        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: mainMenu)
        #expect(log.ends == 1)
        #expect(log.turnsToText == 1)
        #expect(log.window?.firstResponder !== view)

        // The keyboard is elsewhere by now.
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: mainMenu)
        #expect(log.turnsToText == 1)
    }

    /// The panel has the keyboard while it is open, so the window is not key.
    @Test func `the Globe key leaves the wait alone while the panel is open`() throws {
        let (view, log) = try focusedCatcher()

        try view.flagsChanged(with: #require(NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: .function, timestamp: 0, windowNumber: 0, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: 63
        )))

        #expect(log.window?.isKeyWindow == false)
        #expect(log.ends == 0)
    }

    @Test func `the wait ends when the row goes`() async throws {
        let (view, log) = try focusedCatcher()
        // A window without the keyboard gets no panel.
        try await eventually { log.ends == 1 }

        view.removeFromSuperview()

        try await eventually { log.ends == 2 }
    }

    private func catcher(in view: NSView) -> EmojiPanelCatcherView? {
        if let catcher = view as? EmojiPanelCatcherView { return catcher }
        return view.subviews.lazy.compactMap { catcher(in: $0) }.first
    }

    @Test func `the wait goes on when the message's first reaction arrives`() async throws {
        let fixture = try await ChatWindowFixture.make()
        let windowState = fixture.windowState
        let message = ChatMessage(
            id: UUID(), conversationID: fixture.conversationID, stanzaID: "m1", fromJID: "bob@example.com", body: "Hi", timestamp: Date(),
            isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
        )
        windowState.reactions.panelRequest = EmojiPanelRequest(messageID: message.id, acceptsUnencrypted: false)
        let list = { (reactions: [TranscriptRow.Reaction]) in
            var row = makeMessageRow(message)
            row.reactions = reactions
            return TranscriptListView(
                rows: [TranscriptRow(id: message.id, kind: .message(row))], scroller: windowState.scroller, context: .chat(windowState),
                transcriptAttachments: windowState.transcriptAttachments, restsShortContentAtEnd: true, bottomPadding: 0, showsJumpToNewest: false
            )
            .environment(fixture.environment)
        }
        let host = NSHostingView(rootView: list([]))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.layoutIfNeeded()
        let before = try #require(catcher(in: host))

        host.rootView = list([TranscriptRow.Reaction(id: "👍", emoji: "👍", people: ["Bob"], isOwn: false)])
        window.layoutIfNeeded()

        #expect(catcher(in: host) === before)
    }
}
