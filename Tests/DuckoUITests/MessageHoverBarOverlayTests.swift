import AppKit
import DuckoCore
import Foundation
import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct MessageHoverBarOverlayTests {
    private nonisolated static let long = String(repeating: "A message long enough to wrap onto several lines. ", count: 8)
    private nonisolated static let width: CGFloat = 400

    /// What a message's row draws and how tall it is. The bar holds a menu, which only a view in a window draws.
    private struct Drawing {
        let height: CGFloat
        let bitmap: NSBitmapImageRep

        /// The rectangle, in points from the top left, around what differs from `other`, or from the top left pixel.
        func difference(from other: Drawing? = nil) -> CGRect {
            let background = bitmap.colorAt(x: 0, y: 0)
            let scale = CGFloat(bitmap.pixelsWide) / MessageHoverBarOverlayTests.width
            var box = CGRect.null
            for x in 0 ..< bitmap.pixelsWide {
                for y in 0 ..< bitmap.pixelsHigh where bitmap.colorAt(x: x, y: y) != (other.map { $0.bitmap.colorAt(x: x, y: y) } ?? background) {
                    box = box.union(CGRect(x: CGFloat(x) / scale, y: CGFloat(y) / scale, width: 1 / scale, height: 1 / scale))
                }
            }
            return box
        }

        /// How far down the leftmost `width` points of what is drawn begin and end.
        func verticalExtent(ofLeftmost width: CGFloat) -> ClosedRange<Int> {
            let scale = CGFloat(bitmap.pixelsWide) / MessageHoverBarOverlayTests.width
            let start = Int(difference().minX * scale)
            let background = bitmap.colorAt(x: 0, y: 0)
            let rows = (0 ..< bitmap.pixelsHigh).filter { y in
                (start ..< start + Int(width * scale)).contains { bitmap.colorAt(x: $0, y: y) != background }
            }
            return (rows.first ?? 0) ... (rows.last ?? 0)
        }
    }

    private func draw(
        _ body: String, isOutgoing: Bool, sendState: ChatMessage.SendState? = nil, reactions: [TranscriptRow.Reaction] = [], showsBar: Bool
    ) async throws -> Drawing {
        let fixture = try await ChatWindowFixture.make()
        let windowState = fixture.windowState
        var row = makeMessageRow(ChatMessage(
            id: UUID(), conversationID: UUID(), stanzaID: "m1", fromJID: "bob@example.com", body: body, timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: isOutgoing, isDelivered: false, isEdited: false, type: "chat"
        ), sendState: sendState)
        row.reactions = reactions
        let view = MessageBubbleView(row: row, windowState: windowState)
            .messageRowFrame(row)
            .modifier(MessageHoverBarOverlay(
                row: row, windowState: windowState, isTile: false, isHovering: showsBar, offer: .constant(nil), pickReaction: {}
            ))
            .environment(fixture.environment)
            .environment(RemoteImageConsent())
        let height = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: Self.width, height: .greatestFiniteMagnitude)).height
        let window = showInWindow(view, size: CGSize(width: Self.width, height: height))
        let content = try #require(window.contentView)
        let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        return Drawing(height: height, bitmap: bitmap)
    }

    @Test(arguments: [
        ("Hi", false, nil), ("Hi", true, nil), (long, false, nil), (long, true, nil), ("Hi", true, ChatMessage.SendState.unconfirmed)
    ])
    func `the bar shows beside the message, and leaves the row's height and all it draws as they were`(
        body: String, isOutgoing: Bool, sendState: ChatMessage.SendState?
    ) async throws {
        let without = try await draw(body, isOutgoing: isOutgoing, sendState: sendState, showsBar: false)
        let with = try await draw(body, isOutgoing: isOutgoing, sendState: sendState, showsBar: true)

        let message = without.difference()
        let bar = with.difference(from: without)
        #expect(with.height == without.height)
        #expect(!bar.isNull)
        #expect(isOutgoing ? bar.maxX <= message.minX : bar.minX >= message.maxX)
    }

    /// The other side's messages begin at their avatars, and the user's own end with their bubbles, both a row's padding
    /// away from the window's edge.
    @Test(arguments: [(false, nil), (true, nil), (true, ChatMessage.SendState.unconfirmed)])
    func `the bar beside the widest message ends no nearer to the window's edge than other messages do`(
        isOutgoing: Bool, sendState: ChatMessage.SendState?
    ) async throws {
        let message = try await draw(Self.long, isOutgoing: isOutgoing, sendState: sendState, showsBar: false).difference()
        let rowPadding: CGFloat = 16

        let freeSide = isOutgoing ? message.minX - rowPadding : Self.width - rowPadding - message.maxX

        #expect(freeSide >= MessageHoverBar.gap + MessageHoverBar.widestWidth)
    }

    /// Where the bar is on `content`, drawn at the top left of a window.
    private func barFrame(on content: some View, isTile: Bool, isOutgoing: Bool = false) async throws -> CGRect {
        let fixture = try await ChatWindowFixture.make()
        let row = makeMessageRow(ChatMessage(
            id: UUID(), conversationID: UUID(), stanzaID: "m1", fromJID: "bob@example.com", body: "Hi", timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: isOutgoing, isDelivered: false, isEdited: false, type: "chat"
        ))
        let draw = { (showsBar: Bool) in
            let view = content
                .modifier(MessageHoverBarOverlay(
                    row: row, windowState: fixture.windowState, isTile: isTile, isHovering: showsBar, offer: .constant(nil), pickReaction: {}
                ))
                .frame(width: Self.width, height: 200, alignment: .topLeading)
                .environment(fixture.environment)
            let window = showInWindow(view, size: CGSize(width: Self.width, height: 200))
            let contentView = try #require(window.contentView)
            let bitmap = try #require(contentView.bitmapImageRepForCachingDisplay(in: contentView.bounds))
            contentView.cacheDisplay(in: contentView.bounds, to: bitmap)
            return Drawing(height: 200, bitmap: bitmap)
        }
        return try draw(true).difference(from: draw(false))
    }

    /// The picker is attached to the bar, and the pointer leaves the message on its way into it.
    @Test func `the bar stays while the picker is open and the pointer is off the message`() async throws {
        let fixture = try await ChatWindowFixture.make()
        let row = makeMessageRow(ChatMessage(
            id: UUID(), conversationID: UUID(), stanzaID: "m1", fromJID: "bob@example.com", body: "Hi", timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
        ))
        let draw = { (offer: ReactionOffer?) in
            let view = Color.clear.frame(width: 100, height: 50).messageHoverAnchor()
                .modifier(MessageHoverBarOverlay(
                    row: row, windowState: fixture.windowState, isTile: false, isHovering: false, offer: .constant(offer), pickReaction: {}
                ))
                .frame(width: Self.width, height: 100, alignment: .topLeading)
                .environment(fixture.environment)
            let content = try #require(showInWindow(view, size: CGSize(width: Self.width, height: 100)).contentView)
            let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: bitmap)
            return Drawing(height: 100, bitmap: bitmap)
        }

        let open = try draw(ReactionOffer(emojis: ["👍"], takesOthers: true, hasEncryptionLine: false))
        #expect(try !open.difference(from: draw(nil)).isNull)
    }

    /// The wait for the panel's choice goes on after the user closed the panel, which nothing tells.
    @Test(arguments: [false, true])
    func `while the emoji panel's choice is awaited, the bar shows only with the pointer on the message`(isHovering: Bool) async throws {
        let fixture = try await ChatWindowFixture.make()
        let row = makeMessageRow(ChatMessage(
            id: UUID(), conversationID: UUID(), stanzaID: "m1", fromJID: "bob@example.com", body: "Hi", timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
        ))
        let draw = { (isHovering: Bool) in
            let view = Color.clear.frame(width: 100, height: 50).messageHoverAnchor()
                .modifier(MessageHoverBarOverlay(
                    row: row, windowState: fixture.windowState, isTile: false, isHovering: isHovering, offer: .constant(nil), pickReaction: {}
                ))
                .frame(width: Self.width, height: 100, alignment: .topLeading)
                .environment(fixture.environment)
            let content = try #require(showInWindow(view, size: CGSize(width: Self.width, height: 100)).contentView)
            let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: bitmap)
            return Drawing(height: 100, bitmap: bitmap)
        }
        let without = try draw(false)

        fixture.windowState.reactions.panelRequest = EmojiPanelRequest(messageID: row.message.id, acceptsUnencrypted: false)

        #expect(try draw(isHovering).difference(from: without).isNull == !isHovering)
    }

    /// Reveal in Finder has the top trailing corner.
    @Test(arguments: [false, true])
    func `on a tile, the bar is in the top leading corner`(isOutgoing: Bool) async throws {
        let bar = try await barFrame(on: Color.clear.frame(width: 118, height: 118), isTile: true, isOutgoing: isOutgoing)

        #expect(abs(bar.minX - 4) < 1 && abs(bar.minY - 4) < 1)
        #expect(bar.maxX < 118 - MessageHoverBar.buttonSize - 4)
    }

    @Test func `the bar stands beside an image narrower than the frame it is drawn in`() async throws {
        let image = Color.clear.frame(width: 60, height: 100).messageHoverAnchor().frame(width: 200)

        let besideFrame = try await barFrame(on: image.messageHoverAnchor().frame(width: 390, alignment: .leading), isTile: false)
        let besideImage = try await barFrame(on: image.messageHoverAnchor(keepsImage: true).frame(width: 390, alignment: .leading), isTile: false)

        // The image is centered in its frame.
        #expect(abs(besideFrame.minX - besideImage.minX - 70) < 1)
    }

    @Test func `reactions below the bubble do not move the bar`() async throws {
        let reaction = TranscriptRow.Reaction(id: "👍", emoji: "👍", people: ["Bob"], isOwn: false)
        let bar = { (reactions: [TranscriptRow.Reaction]) in
            let without = try await draw("Hello there", isOutgoing: false, reactions: reactions, showsBar: false)
            return try await draw("Hello there", isOutgoing: false, reactions: reactions, showsBar: true).difference(from: without)
        }

        let barWithoutReactions = try await bar([])
        #expect(!barWithoutReactions.isNull)
        #expect(try await bar([reaction]) == barWithoutReactions)
    }

    /// The list would otherwise move under the pointer, which is about to put the emoji back.
    @Test func `while all reactions are listed, the row keeps its height when the last one goes`() async throws {
        let height = { (hasReaction: Bool, isListing: Bool) in
            let windowState = try await ChatWindowFixture.make().windowState
            var row = makeMessageRow(ChatMessage(
                id: UUID(), conversationID: UUID(), stanzaID: "m1", fromJID: "bob@example.com", body: "Hi", timestamp: Date(timeIntervalSince1970: 1_700_000_000),
                isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
            ))
            row.reactions = hasReaction ? [TranscriptRow.Reaction(id: "👍", emoji: "👍", people: ["You"], isOwn: true)] : []
            row.listsAllReactions = isListing
            return NSHostingController(rootView: MessageBubbleView(row: row, windowState: windowState)).sizeThatFits(in: CGSize(width: 400, height: 1000)).height
        }

        let withReaction = try await height(true, false)
        #expect(try await height(false, true) == withReaction)
        #expect(try await height(false, false) < withReaction)
    }

    @Test func `reactions below the bubble do not move the mark of a message that may not have been sent`() async throws {
        let reaction = TranscriptRow.Reaction(id: "👍", emoji: "👍", people: ["Bob"], isOwn: false)
        let markExtent = { (reactions: [TranscriptRow.Reaction]) in
            try await draw("Hello there", isOutgoing: true, sendState: .unconfirmed, reactions: reactions, showsBar: false).verticalExtent(ofLeftmost: 8)
        }

        let withoutReactions = try await markExtent([])
        #expect(withoutReactions.count > 8)
        #expect(try await markExtent([reaction]) == withoutReactions)
    }
}
