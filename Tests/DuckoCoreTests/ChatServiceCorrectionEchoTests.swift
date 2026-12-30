import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCore

/// What the room's echo of a correction sent from here does, beside the corrections of the user's phone. The room's order
/// decides, and the echo tells where the one sent from here comes in it.
@MainActor
struct ChatServiceCorrectionEchoTests {
    private let room = ConversationKind.roomJID

    enum Step {
        /// The phone's correction to "Phone" arrives.
        case phone
        /// The echo arrives. A gateway to IRC sends one for each line of the text.
        case echo(line: String)
        /// An older copy arrives, as a room replays it on join.
        case delayedCopy
        /// The phone's encrypted correction to "secret" arrives.
        case encryptedPhone
        case sendEnds
        /// The write fails. A resumed stream can still deliver what it held.
        case sendFails
    }

    struct Case: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let steps: [Step]
        let stored: [String]
    }

    nonisolated static let cases = [
        Case(testDescription: "nothing else", steps: [.sendEnds, .echo(line: "Mac"), .echo(line: "text")], stored: ["Mac\ntext"]),
        Case(testDescription: "phone before", steps: [.sendEnds, .phone, .echo(line: "Mac"), .echo(line: "text")], stored: ["Mac\ntext", "Phone", "Mac\ntext"]),
        Case(testDescription: "phone after", steps: [.sendEnds, .echo(line: "Mac"), .phone], stored: ["Mac\ntext", "Phone"]),
        Case(testDescription: "phone between the lines", steps: [.sendEnds, .echo(line: "Mac"), .phone, .echo(line: "text")], stored: ["Mac\ntext", "Phone"]),
        Case(testDescription: "echo during the send, phone before", steps: [.phone, .echo(line: "Mac"), .sendEnds], stored: ["Phone", "Mac\ntext"]),
        Case(testDescription: "echo during the send, phone after", steps: [.echo(line: "Mac"), .phone, .sendEnds], stored: ["Mac\ntext", "Phone"]),
        Case(
            testDescription: "echo during the send, phone between the lines", steps: [.echo(line: "Mac"), .sendEnds, .phone, .echo(line: "text")],
            stored: ["Mac\ntext", "Phone"]
        ),
        Case(testDescription: "failed send delivered", steps: [.sendFails, .echo(line: "Mac"), .echo(line: "text")], stored: ["Mac\ntext"]),
        Case(testDescription: "older copy after the phone", steps: [.sendEnds, .phone, .delayedCopy], stored: ["Mac\ntext", "Phone"]),
        Case(testDescription: "encrypted phone before", steps: [.sendEnds, .encryptedPhone, .echo(line: "Mac")], stored: ["Mac\ntext", "secret"])
    ]

    @Test(arguments: cases)
    func `the last correction in the room's order is the text that stays`(testCase: Case) async throws {
        let staged = try await joinedRoom()
        let (harness, chat, original) = (staged.harness, staged.chat, staged.original)
        await harness.transport.blockSends { $0.contains("<replace") }
        let send = Task { try await harness.chatService.sendCorrection(of: original, newBody: "Mac\ntext", in: chat, accountID: harness.accountID) }
        let id = try await heldCorrection(on: harness.transport)

        for step in testCase.steps {
            switch step {
            case .phone: try await receive("Phone", id: "phone", in: harness)
            case let .echo(line): try await receive(line, id: id, in: harness)
            case .delayedCopy: try await receive("Mac\ntext", id: id, sentAt: "2026-03-01T10:00:00Z", in: harness)
            case .encryptedPhone: try await receiveEncrypted("secret", id: "phone", in: chat, of: harness)
            case .sendEnds:
                await harness.transport.releaseBlockedSends()
                try await send.value
            case .sendFails:
                await harness.transport.failBlockedSends(with: XMPPClientError.notConnected)
                await #expect(throws: (any Error).self) { try await send.value }
            }
        }

        #expect(await harness.transcripts.amendments.map(\.amendment.body) == testCase.stored)
        #expect(try await harness.transcripts.findMessage(id: original.id, conversationID: chat.id)?.body == testCase.stored.last)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    /// When the next one fails, the first one is still the newest that went out.
    @Test(arguments: [false, true])
    func `the echo of a correction counts when the next one fails, and not when it was sent`(isSent: Bool) async throws {
        let staged = try await joinedRoom()
        let (harness, chat, original) = (staged.harness, staged.chat, staged.original)
        let service = harness.chatService
        try await service.sendCorrection(of: original, newBody: "First", in: chat, accountID: harness.accountID)
        let sent = try #require(await harness.transport.waitForSent { $0.contains("<body>First</body>") })
        let first = try #require(extractIQID(from: sent))
        await harness.transport.blockSends { $0.contains("<body>Second</body>") }
        let second = Task { try await service.sendCorrection(of: original, newBody: "Second", in: chat, accountID: harness.accountID) }
        await harness.transport.waitForBlockedSend()
        if isSent {
            await harness.transport.releaseBlockedSends()
            try await second.value
        } else {
            await harness.transport.failBlockedSends(with: XMPPClientError.notConnected)
            await #expect(throws: (any Error).self) { try await second.value }
        }

        try await receive("Phone", id: "phone", in: harness)
        try await receive("First", id: first, in: harness)

        let stored = try await harness.transcripts.findMessage(id: original.id, conversationID: chat.id)
        #expect(stored?.body == (isSent ? "Phone" : "First"))
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    /// It is newer than the edit the message already shows, and a correction made between the two can still be read.
    @Test(arguments: [false, true])
    func `a correction to the text a message already shows is stored with its own time`(echoesFirst: Bool) async throws {
        let staged = try await joinedRoom()
        let (harness, chat, original) = (staged.harness, staged.chat, staged.original)
        let earlier = Date(timeIntervalSinceNow: -3600)
        try await harness.transcripts.appendAmendment(
            TranscriptAmendment(action: .edit, targetMessageID: original.id, timestamp: earlier, body: "Same"), conversationID: chat.id
        )
        await harness.transport.blockSends { $0.contains("<replace") }
        let send = Task { try await harness.chatService.sendCorrection(of: original, newBody: "Same", in: chat, accountID: harness.accountID) }
        let id = try await heldCorrection(on: harness.transport)

        if echoesFirst { try await receive("Same", id: id, in: harness) }
        await harness.transport.releaseBlockedSends()
        try await send.value
        if !echoesFirst { try await receive("Same", id: id, in: harness) }

        #expect(await harness.transcripts.amendments.count == 2)
        let editedAt = try #require(try await harness.transcripts.findMessage(id: original.id, conversationID: chat.id)?.editedAt)
        #expect(editedAt > earlier.addingTimeInterval(60))
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    /// Stamped with the start of its send, it could share its second with a correction that came during the send. A replay of
    /// that other one could then win.
    @Test func `a correction is stored as made when its send ends`() async throws {
        let staged = try await joinedRoom()
        let (harness, chat, original) = (staged.harness, staged.chat, staged.original)
        await harness.transport.blockSends { $0.contains("<replace") }
        let send = Task { try await harness.chatService.sendCorrection(of: original, newBody: "Mac", in: chat, accountID: harness.accountID) }
        _ = try await heldCorrection(on: harness.transport)
        try await receive("Phone", id: "phone", in: harness)

        await harness.transport.releaseBlockedSends()
        try await send.value

        let times = await harness.transcripts.amendments.map(\.amendment.timestamp)
        try #require(times.count == 2)
        #expect(times[1] > times[0])
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    /// Its turn can come later, when another device has corrected the message again.
    @Test func `an echo that waited in line restores the text with the time it arrived`() async throws {
        let staged = try await joinedRoom()
        let (harness, chat, original) = (staged.harness, staged.chat, staged.original)
        try await harness.chatService.sendCorrection(of: original, newBody: "Mac", in: chat, accountID: harness.accountID)
        let sent = try #require(await harness.transport.waitForSent { $0.contains("<replace") })
        let id = try #require(extractIQID(from: sent))
        try await receive("Phone", id: "phone", in: harness)
        let release = AsyncSemaphore()
        harness.chatService.holdArrivals(from: room, accountID: harness.accountID, until: release)

        let echo = Task { try await receive("Mac", id: id, in: harness) }
        await Task { @MainActor in }.value
        try #require(harness.chatService.pendingArrivals(from: room, accountID: harness.accountID) == 2)
        let arrived = Date()
        await release.signal()
        try await echo.value

        let restored = try #require(await harness.transcripts.amendments.last?.amendment)
        #expect(restored.body == "Mac")
        #expect(restored.timestamp <= arrived)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    @Test func `a correction whose message is retracted before its echo reports that when the send ends`() async throws {
        let staged = try await joinedRoom()
        let (harness, chat, original) = (staged.harness, staged.chat, staged.original)
        await harness.transport.blockSends { $0.contains("<replace") }
        let send = Task { try await harness.chatService.sendCorrection(of: original, newBody: "Mac", in: chat, accountID: harness.accountID) }
        let id = try await heldCorrection(on: harness.transport)
        try await harness.transcripts.appendAmendment(TranscriptAmendment(action: .retract, targetMessageID: original.id), conversationID: chat.id)

        try await receive("Mac", id: id, in: harness)
        await harness.transport.releaseBlockedSends()

        let error = await #expect(throws: ChatService.ChatServiceError.self) { try await send.value }
        let isRetracted = if case .messageRetracted? = error { true } else { false }
        #expect(isRetracted)
        #expect(await harness.transcripts.amendments.count == 1)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    @Test func `an echo that could not be stored leaves the correction to the end of its send`() async throws {
        let staged = try await joinedRoom()
        let (harness, chat, original) = (staged.harness, staged.chat, staged.original)
        await harness.transport.blockSends { $0.contains("<replace") }
        let send = Task { try await harness.chatService.sendCorrection(of: original, newBody: "Mac", in: chat, accountID: harness.accountID) }
        let id = try await heldCorrection(on: harness.transport)
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        await harness.transcripts.installAmendmentGate(entered: entered, release: release, error: CocoaError(.fileWriteOutOfSpace))
        await release.signal()

        try await receive("Mac", id: id, in: harness)
        try #require(try await boundedOutcome { await entered.wait() } != nil, "The echo was not to be stored")
        #expect(await harness.transcripts.amendments.isEmpty)
        await harness.transport.releaseBlockedSends()
        try await send.value

        #expect(await harness.transcripts.amendments.map(\.amendment.body) == ["Mac"])
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    /// The room chooses the id of an encrypted correction, which nothing in the encryption names.
    @Test func `an encrypted correction with the id of one sent from here is not taken for its echo`() async throws {
        let staged = try await joinedRoom()
        let (harness, chat, original) = (staged.harness, staged.chat, staged.original)
        let clear = TranscriptAmendment(action: .edit, targetMessageID: original.id, body: "sent in the clear")
        harness.chatService.sentCorrections[harness.accountID] = [original.id: ["c1": SentCorrection(edit: clear)]]

        try await receiveEncrypted("secret", id: "c1", in: chat, of: harness)

        let stored = try #require(try await harness.transcripts.findMessage(id: original.id, conversationID: chat.id))
        #expect(stored.body == "secret")
        #expect(stored.isEncrypted)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    // MARK: - Staging

    /// A room the account is in, with its own message.
    private struct Staged {
        let harness: FilterHarness
        let chat: Conversation
        let original: ChatMessage
    }

    /// The room has no occupant ids, so the real address tells that a correction is the user's own.
    private var author: RoomAuthorIdentity {
        RoomAuthorIdentity(roomSupportsOccupantIDs: false, realJID: BareJID.parse(testJIDString))
    }

    private func joinedRoom() async throws -> Staged {
        let (harness, chat) = try await ConversationKind.room.connected(as: "alice")
        let original = ConversationKind.room.message(in: chat, stanzaID: "own", body: "Helo", isOutgoing: true)
        await harness.transcripts.addMessage(original)
        return Staged(harness: harness, chat: chat, original: original)
    }

    private func heldCorrection(on transport: MockTransport) async throws -> String {
        await transport.waitForBlockedSend()
        let stanza = try #require(await transport.lastBlockedStanza)
        return try #require(extractIQID(from: stanza))
    }

    /// Receives the user's own correction to `body`. With `sentAt`, it carries the room's delay stamp of that time.
    private func receive(_ body: String, id: String, sentAt stamp: String? = nil, in harness: FilterHarness) async throws {
        let from = try #require(JID.parse("\(room)/alice"))
        let delay = stamp.map {
            DuckoXMPP.XMLElement(name: "delay", namespace: XMPPNamespaces.delay, attributes: ["from": room.description, "stamp": $0])
        }
        await harness.chatService.handleEvent(
            .correction(
                originalID: "own", newBody: body, from: from, messageType: .groupchat, roomAuthor: author, id: id, besides: [delay].compactMap(\.self)
            ),
            accountID: harness.accountID
        )
    }

    private func receiveEncrypted(_ body: String, id: String, in chat: Conversation, of harness: FilterHarness) async throws {
        var message = XMPPMessage(type: .groupchat, id: id)
        message.from = JID.parse("\(room)/alice")
        message.body = body
        message.element.addChild(DuckoXMPP.XMLElement(name: "replace", namespace: XMPPNamespaces.messageCorrect, attributes: ["id": "own"]))
        let correction = try #require(MessageAmendment(message, timestamp: Date(), roomAuthor: author, in: chat, isDecrypted: true))
        _ = await harness.chatService.apply(
            correction, in: chat, facts: harness.chatService.sessionFacts(for: room, accountID: harness.accountID)
        )
    }
}
