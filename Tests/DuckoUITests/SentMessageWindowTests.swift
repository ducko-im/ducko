import AppKit
import DuckoTestSupport
import DuckoXMPP
import Foundation
import SwiftUI
import Testing
@testable import DuckoCore
@testable import DuckoUI

/// What the chat and History windows' own views hand their rows about a sent message.
@MainActor
struct SentMessageWindowTests {
    @Test func `the chat's list follows a send as it comes along`() async throws {
        let (fixture, message) = try await Self.fixtureWithUnconfirmedMessage()
        let window = showInWindow(MessageListView(windowState: fixture.windowState).environment(fixture.environment))
        defer { window.close() }

        try await Self.expectRowFollowsSend(of: message, in: window, fixture.environment)
    }

    @Test func `an open History day follows a send as it comes along`() async throws {
        let (fixture, message) = try await Self.fixtureWithUnconfirmedMessage()
        let history = TranscriptViewerState(environment: fixture.environment)
        await history.start(with: nil)
        let window = showInWindow(TranscriptDetailView(state: history).environment(fixture.environment), size: CGSize(width: 800, height: 400))
        defer { window.close() }

        try await Self.expectRowFollowsSend(of: message, in: window, fixture.environment)
    }

    /// The proof of a message sent before a relaunch reaches only the stored messages, with no live state ahead of it.
    @Test func `an open History day drops the mark of a message once its proof is stored`() async throws {
        let (fixture, message) = try await Self.fixtureWithUnconfirmedMessage()
        let history = TranscriptViewerState(environment: fixture.environment)
        await history.start(with: nil)
        let window = showInWindow(TranscriptDetailView(state: history).environment(fixture.environment), size: CGSize(width: 800, height: 400))
        defer { window.close() }
        try await eventually { Self.row(of: message, in: window)?.sendState == .unconfirmed }

        try await fixture.transcripts.appendAmendment(
            TranscriptAmendment(action: .delivery, targetMessageID: message.id), conversationID: fixture.conversationID
        )
        await fixture.environment.chatService.messagesChanged(in: fixture.conversationID)

        try await eventually { Self.row(of: message, in: window)?.sendState == .delivered }
    }

    @Test func `reading an open History day again brings the proof in and leaves the reader's place alone`() async throws {
        let (fixture, message) = try await Self.fixtureWithUnconfirmedMessage()
        let history = TranscriptViewerState(environment: fixture.environment)
        await history.start(with: nil)
        try #require(history.messages.last?.sendState(live: nil) == .unconfirmed)
        let list = StandInTranscriptList(attachedTo: history.scroller)
        let place = TranscriptPosition.reading(id: message.id, offset: -40)
        list.arrive(at: place)
        try await fixture.transcripts.appendAmendment(
            TranscriptAmendment(action: .delivery, targetMessageID: message.id), conversationID: fixture.conversationID
        )

        await history.refreshDay()

        #expect(history.messages.last?.sendState(live: nil) == .delivered)
        #expect(list.settledPositions.isEmpty)
        #expect(history.scroller.position == place)
    }

    @Test func `History reads a day once when it is opened, and again only when its own conversation changes`() async throws {
        let library = try TranscriptLibraryFixture()
        await library.seed()
        await library.state.load()
        let chat = library.environment.chatService
        await chat.messagesChanged(in: library.alice.id)
        let window = showInWindow(
            TranscriptDetailView(state: library.state).environment(library.environment), size: CGSize(width: 800, height: 400)
        )
        defer { window.close() }
        let read = TranscriptRead.day(library.alice.id, library.day(3, of: library.alice).date)
        // What the view asks for after a change, it asks for in the update that follows it.
        let readsOnceUpdated = {
            for _ in 0 ..< 2 {
                window.layoutIfNeeded()
                await leaveTimeForUnwantedWork()
            }
            return await library.gates.seen.count { $0 == read }
        }

        await library.state.select(.conversation(library.alice.id))?.value
        let message = try #require(library.state.messages.last)
        try await eventually { Self.row(of: message, in: window) != nil }
        #expect(await readsOnceUpdated() == 1)

        await chat.messagesChanged(in: library.bob.id)
        #expect(await readsOnceUpdated() == 1)

        await chat.messagesChanged(in: library.alice.id)
        try await eventually {
            window.layoutIfNeeded()
            return await library.gates.seen.count { $0 == read } == 2
        }
    }

    // MARK: - Fixture

    private static func fixtureWithUnconfirmedMessage() async throws -> (ChatWindowFixture, ChatMessage) {
        let fixture = try await ChatWindowFixture.make(loads: false)
        let message = ChatMessage(
            id: UUID(), conversationID: fixture.conversationID, stanzaID: "sent", fromJID: ChatWindowFixture.jidString, body: "Hello",
            timestamp: Date(timeIntervalSince1970: 1_700_000_000), isOutgoing: true, awaitsAcknowledgement: true, isDelivered: false,
            isEdited: false, type: "chat"
        )
        await fixture.transcripts.addMessage(message)
        await fixture.windowState.load()
        return (fixture, message)
    }

    private static func expectRowFollowsSend(of message: ChatMessage, in window: NSWindow, _ environment: AppEnvironment) async throws {
        try await eventually { row(of: message, in: window)?.sendState == .unconfirmed }

        environment.chatService.liveSendStates[message.id] = .sending
        try await eventually { row(of: message, in: window)?.sendState == .sending }

        environment.chatService.liveSendStates[message.id] = .sent
        try await eventually { row(of: message, in: window)?.sendState == .sent }
    }

    /// The row of `message` as the window's list hosts it, or nil while the list has none.
    private static func row(of message: ChatMessage, in window: NSWindow) -> TranscriptRow.Message? {
        window.layoutIfNeeded()
        return window.contentView.flatMap { cells(in: $0) }?.lazy.compactMap { cell -> TranscriptRow.Message? in
            guard case let .message(row) = cell.content.row.kind, row.message.id == message.id else { return nil }
            return row
        }.first
    }

    private static func cells(in view: NSView) -> [TranscriptListCell] {
        if let cell = view as? TranscriptListCell { return [cell] }
        return view.subviews.flatMap { cells(in: $0) }
    }
}
