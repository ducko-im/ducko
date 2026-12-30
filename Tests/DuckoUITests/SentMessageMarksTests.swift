import AppKit
import DuckoTestSupport
import DuckoXMPP
import Foundation
import SwiftUI
import Testing
@testable import DuckoCore
@testable import DuckoUI

/// What a sent message shows for how far it has come: the icon beside its time, and the mark of one that may be lost.
@MainActor
struct SentMessageMarksTests {
    struct Send {
        var awaitsAcknowledgement = true
        var isAcknowledged = false
        var isDelivered = false
        var isDisplayed = false
        var errorText: String?
        var isOutgoing = true
        var live: ChatService.LiveSendState?
        var shown: ChatMessage.SendState?
    }

    @Test(arguments: [
        Send(shown: .unconfirmed),
        Send(live: .sending, shown: .sending),
        Send(live: .sent, shown: .sent),
        Send(isAcknowledged: true, live: .sending, shown: .sent),
        Send(isAcknowledged: true, shown: .sent),
        Send(isDelivered: true, live: .sending, shown: .delivered),
        Send(isDelivered: true, isDisplayed: true, live: .sent, shown: .read),
        Send(errorText: "The server refused the message"),
        Send(awaitsAcknowledgement: false),
        Send(awaitsAcknowledgement: false, isDelivered: true, isOutgoing: false)
    ])
    func `stored proof comes before the live state, and only a message with neither may be lost`(send: Send) {
        var message = ChatMessage(
            id: UUID(), conversationID: UUID(), fromJID: "bob@example.com", body: "Hello", timestamp: Date(), isOutgoing: send.isOutgoing,
            isDelivered: send.isDelivered, isDisplayed: send.isDisplayed, isEdited: false, type: "chat", errorText: send.errorText
        )
        message.awaitsAcknowledgement = send.awaitsAcknowledgement
        message.isAcknowledged = send.isAcknowledged

        #expect(message.sendState(live: send.live) == send.shown)
    }

    /// All are equally large, so only what is drawn tells them apart.
    @Test func `the time has an icon of its own for each delivery state, and none for a message that may not have been sent`() throws {
        let draw = { (state: ChatMessage.SendState?) in
            try picture(of: MessageMetadataView(message: Self.message, sendState: state, style: .bubble(isOutgoing: true)))
        }

        let pictures = try [nil, .sending, .sent, .delivered, .read].map(draw)

        for (index, picture) in pictures.enumerated() {
            #expect(!pictures[..<index].contains(picture))
        }
        #expect(try draw(.unconfirmed) == pictures[0])
    }

    @Test func `a message that may not have been sent has its mark beside the bubble`() {
        let width = { (state: ChatMessage.SendState) in
            NSHostingController(rootView: MessageContentView(
                message: Self.message, isGroupchatIncoming: false, actionSenderName: "", loadsIncomingImagesOnSight: false,
                transferStatus: nil, sendState: state, sentFiles: [:]
            )).sizeThatFits(in: CGSize(width: 400, height: 2000)).width
        }

        #expect(width(.unconfirmed) > width(.sending))
    }

    /// A view hosted in a test has no accessibility tree to read, so the test looks for the element's kind in what the
    /// bubble is made of.
    @Test(arguments: [
        (ChatMessage.SendState.sending, "AccessibilityChildBehavior.Combine"), (.unconfirmed, "AccessibilityChildBehavior.Contain")
    ])
    func `a bubble is one accessibility element until its message has a mark, which stands apart`(
        state: ChatMessage.SendState, kind: String
    ) async throws {
        let fixture = try await ChatWindowFixture.make()
        let row = makeMessageRow(Self.message, sendState: state)
        var structure = ""
        dump(MessageBubbleView(row: row, windowState: fixture.windowState).bubble(reactionActions: nil, listAllReactions: { _ in }), to: &structure, maxDepth: 10)

        let kinds = Set(structure.matches(of: /AccessibilityChildBehavior\.\w+/).map { String($0.output) })
        #expect(kinds == [kind])
    }

    private static let message = ChatMessage(
        id: UUID(), conversationID: UUID(), fromJID: "bob@example.com", body: "Hello", timestamp: Date(timeIntervalSince1970: 1_700_000_000),
        isOutgoing: true, isDelivered: false, isEdited: false, type: "chat"
    )

    /// The transcript lags the acknowledgement, so until it is written only the live state shows the message as sent.
    @Test func `an acknowledged message reads sent in the chat and in an open History day while that is still being stored`() async throws {
        let transport = MockTransport()
        let fixture = try await ChatWindowFixture.make(clientFactory: MockXMPPClientFactory(transport: transport, modules: [ChatModule()]))
        let environment = fixture.environment
        let server = MockServerSession(transport: transport)
        try await server.connect(environment, accountID: fixture.accountID, postAuthFeatures: testFeaturesBindWithSM) { server in
            try await server.exchange("<enable ", "<enabled xmlns='urn:xmpp:sm:3' id='session' max='300'/>")
        }
        let entered = AsyncSemaphore(), release = AsyncSemaphore()
        await fixture.transcripts.installAmendmentGate(entered: entered, release: release)

        await fixture.windowState.sendMessage("Hello", replyingTo: fixture.windowState.replyingTo)
        await fixture.windowState.refreshMessages()
        let history = TranscriptViewerState(environment: environment)
        await history.start(with: nil)
        #expect(try shown(in: fixture.windowState, environment) == .sending)
        #expect(try shown(in: history, environment) == .sending)

        let streamManagement = try #require(environment.accountService.connectedStreamManagement(for: fixture.accountID))
        let handled = try #require(streamManagement.resumeState?.outgoingCounter)
        await transport.simulateReceive("<a xmlns='urn:xmpp:sm:3' h='\(handled)'/>")
        try #require(try await boundedOutcome(timeout: arrivalTimeout) { await entered.wait() } != nil)
        await fixture.windowState.refreshMessages()
        try #require(fixture.windowState.messages.last?.deliveryState == nil)
        #expect(try shown(in: fixture.windowState, environment) == .sent)
        #expect(try shown(in: history, environment) == .sent)

        await release.signal()
        try await eventually {
            await fixture.windowState.refreshMessages()
            return fixture.windowState.messages.last?.deliveryState == .sent
        }
        #expect(try shown(in: fixture.windowState, environment) == .sent)
        #expect(try shown(in: history, environment) == .sent)
        await transport.ackSyncRequests(from: streamManagement)
        await environment.accountService.disconnect(accountID: fixture.accountID)
    }

    private func shown(in windowState: ChatWindowState, _ environment: AppEnvironment) throws -> ChatMessage.SendState? {
        try shown(in: TranscriptRows.chat(
            items: windowState.timelineItems, details: TranscriptRows.Details(), transfers: TranscriptRows.Transfers(),
            liveSendState: { environment.chatService.liveSendState(messageID: $0) }, linkPreview: { _ in nil }
        ))
    }

    private func shown(in history: TranscriptViewerState, _ environment: AppEnvironment) throws -> ChatMessage.SendState? {
        try shown(in: TranscriptRows.history(
            items: history.timelineItems, positions: history.positions, details: TranscriptRows.Details(), transfers: [],
            liveSendState: { environment.chatService.liveSendState(messageID: $0) }
        ))
    }

    /// How far the last row shows its message to have come.
    private func shown(in rows: [TranscriptRow]) throws -> ChatMessage.SendState? {
        guard case let .message(row) = try #require(rows.last).kind else {
            Issue.record("Expected a message row")
            return nil
        }
        return row.sendState
    }
}
