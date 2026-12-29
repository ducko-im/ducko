import AppKit
import DuckoCore
import DuckoTestSupport
import Foundation
import SwiftUI
import Testing
@testable import DuckoUI

/// The list of all reactions on a chat row that stands in a window.
@MainActor
struct AllReactionsPopoverTests {
    private let reaction = TranscriptRow.Reaction(id: "👍", emoji: "👍", people: ["You"], isOwn: true)

    private func message(isRetracted: Bool = false, id: UUID = UUID()) -> ChatMessage {
        ChatMessage(
            id: id, conversationID: UUID(), stanzaID: "m1", fromJID: "bob@example.com", body: "Hi", timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: false, isDelivered: false, isEdited: false, type: "chat", isRetracted: isRetracted
        )
    }

    private func content(
        _ message: ChatMessage, reactions: [TranscriptRow.Reaction] = [], editText: String? = nil, in fixture: ChatWindowFixture
    ) -> TranscriptRowView {
        var row = makeMessageRow(message, editText: editText)
        row.reactions = reactions
        row.listsAllReactions = fixture.windowState.listsAllReactions(on: message).wrappedValue
        return TranscriptRowView(
            row: TranscriptRow(id: message.id, kind: .message(row)), context: .chat(fixture.windowState), environment: fixture.environment,
            transcriptAttachments: TranscriptAttachments(), callVideo: nil
        )
    }

    /// Hosts the row of `message` with its list open, and hands it to `body`.
    private func withOpenList(_ body: (ChatWindowFixture, ChatMessage, NSHostingView<TranscriptRowView>) async throws -> Void) async throws {
        let fixture = try await ChatWindowFixture.make()
        let message = message()
        let host = NSHostingView(rootView: content(message, reactions: [reaction], in: fixture))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.layoutIfNeeded()
        fixture.windowState.listsAllReactions(on: message).wrappedValue = true
        try await body(fixture, message, host)
    }

    /// Every message that arrives and every row that scrolls into reach is measured, by one hidden copy that they share.
    @Test func `the list stays open while rows are measured, its own and others`() async throws {
        try await withOpenList { fixture, message, _ in
            let measurer = TranscriptRowMeasurer()
            let rows = [content(message, reactions: [reaction], in: fixture), content(self.message(), in: fixture)]
            for row in rows + rows {
                _ = measurer.height(of: row, width: 400)
                // The list measures at each settle, not all rows in one go.
                await leaveTimeForUnwantedWork()
            }

            #expect(fixture.windowState.listsAllReactions(on: message).wrappedValue)
        }
    }

    @Test func `the list stays open when the last reaction goes`() async throws {
        try await withOpenList { fixture, message, host in
            host.rootView = content(message, in: fixture)
            host.layoutSubtreeIfNeeded()
            await leaveTimeForUnwantedWork()

            #expect(fixture.windowState.listsAllReactions(on: message).wrappedValue)
        }
    }

    enum End: CaseIterable {
        case retraction, edit, otherRow
    }

    @Test(arguments: End.allCases)
    func `the list closes with a retraction, an edit and the row itself`(end: End) async throws {
        try await withOpenList { fixture, message, host in
            host.rootView = switch end {
            case .retraction: content(self.message(isRetracted: true, id: message.id), in: fixture)
            case .edit: content(message, reactions: [reaction], editText: "Hi", in: fixture)
            case .otherRow: content(self.message(), in: fixture)
            }
            host.layoutSubtreeIfNeeded()

            try await eventually { !fixture.windowState.listsAllReactions(on: message).wrappedValue }
        }
    }

    /// The bar comes with the pointer and goes with it, as `PointerTrackingView` finds it.
    @Test func `the bar shows while the pointer is on the row`() async throws {
        let fixture = try await ChatWindowFixture.make()
        let window = showInWindow(content(message(), in: fixture), size: CGSize(width: 400, height: 60))
        let content = try #require(window.contentView)
        let tracker = try #require(descendant(of: content, as: PointerTrackingView.self))
        let viewCount = { count(of: content) }
        let without = viewCount()
        tracker.isUnderPointer = { _ in true }

        tracker.pointerLocation = { _ in tracker.convert(NSPoint(x: tracker.bounds.midX, y: tracker.bounds.midY), to: nil) }
        tracker.updateTrackingAreas()
        try await eventually { window.layoutIfNeeded(); return viewCount() > without }
        tracker.pointerLocation = { _ in NSPoint(x: -10, y: -10) }
        tracker.updateTrackingAreas()
        try await eventually { window.layoutIfNeeded(); return viewCount() == without }
    }

    private func descendant<Found: NSView>(of view: NSView, as type: Found.Type) -> Found? {
        view as? Found ?? view.subviews.lazy.compactMap { descendant(of: $0, as: type) }.first
    }

    private func count(of view: NSView) -> Int {
        1 + view.subviews.map { count(of: $0) }.reduce(0, +)
    }
}
