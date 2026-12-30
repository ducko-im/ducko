import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoUI

/// Editing a sent message inside its bubble, apart from the composer's draft, reply and send error.
@MainActor
struct ChatWindowEditingTests {
    /// A chat tab whose account is connected, and the transport its corrections go out on.
    private static func connectedChat() async throws -> (ChatWindowFixture, MockTransport) {
        let transport = MockTransport()
        let fixture = try await ChatWindowFixture.make(clientFactory: MockXMPPClientFactory(transport: transport, modules: [ChatModule()]))
        try await MockServerSession(transport: transport).connect(fixture.environment, accountID: fixture.accountID)
        return (fixture, transport)
    }

    private static func corrections(on transport: MockTransport) async -> [String] {
        await transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }.filter { $0.contains("<replace") }
    }

    // MARK: - Starting and closing

    @Test func `starting an edit leaves the draft and the reply, and replaces an edit already open`() async throws {
        let fixture = try await ChatWindowFixture.make()
        let windowState = fixture.windowState
        let first = await ChatWindowStateTests.ownMessage("First", stanzaID: "m1", in: fixture)
        let second = await ChatWindowStateTests.ownMessage("Second", stanzaID: "m2", in: fixture)
        let question = ChatWindowStateTests.contactMessage("q", in: fixture)
        windowState.draftText = "draft"
        windowState.startReply(to: question)

        windowState.startEdit(of: first)
        #expect(windowState.editText == "First")
        #expect(windowState.pendsEditFocus)
        windowState.startEdit(of: second)

        #expect(windowState.editingMessage?.id == second.id)
        #expect(windowState.editText == "Second")
        #expect(windowState.draftText == "draft")
        #expect(windowState.replyingTo?.id == question.id)
    }

    @Test func `cancelling an edit closes it and gives the composer the keyboard back with its draft`() async throws {
        let fixture = try await ChatWindowFixture.make()
        let windowState = fixture.windowState
        windowState.draftText = "draft"
        await windowState.startEdit(of: ChatWindowStateTests.ownMessage("Mine", stanzaID: "m1", in: fixture))
        windowState.editError = "Earlier failure"
        let focusRequest = windowState.composerFocusRequest

        windowState.cancelEdit()

        #expect(windowState.editingMessage == nil)
        #expect(windowState.editError == nil)
        #expect(windowState.composerFocusRequest == focusRequest + 1)
        #expect(windowState.draftText == "draft")
    }

    @Test func `cancelling a reply keeps the draft`() async throws {
        let fixture = try await ChatWindowFixture.make()
        fixture.windowState.draftText = "draft"
        fixture.windowState.startReply(to: ChatWindowStateTests.contactMessage("q", in: fixture))

        fixture.windowState.cancelReply()

        #expect(fixture.windowState.replyingTo == nil)
        #expect(fixture.windowState.draftText == "draft")
    }

    // MARK: - Changed Since

    /// A chat tab with a stored message from the contact that the open reply answers.
    private static func replyingChat() async throws -> (ChatWindowFixture, MockTransport) {
        let (fixture, transport) = try await connectedChat()
        let question = ChatWindowStateTests.contactMessage("q", in: fixture)
        await fixture.transcripts.addMessage(question)
        await fixture.windowState.refreshMessages()
        fixture.windowState.startReply(to: question)
        return (fixture, transport)
    }

    private static func amend(_ message: ChatMessage, _ action: TranscriptAmendment.Action, body: String? = nil, in fixture: ChatWindowFixture) async throws {
        try await fixture.transcripts.appendAmendment(
            TranscriptAmendment(action: action, targetMessageID: message.id, body: body), conversationID: fixture.conversationID
        )
    }

    @Test func `the reply bar follows a correction, closes on a retraction, and stays when its message is not loaded`() async throws {
        let (fixture, _) = try await Self.replyingChat()
        let windowState = fixture.windowState
        let question = try #require(windowState.replyingTo)
        windowState.draftText = "draft"
        try await Self.amend(question, .edit, body: "Dinner?", in: fixture)
        await windowState.refreshMessages()
        #expect(windowState.replyingTo?.body == "Dinner?")

        try await Self.amend(question, .retract, in: fixture)
        await windowState.refreshMessages()
        #expect(windowState.replyingTo == nil)
        #expect(windowState.draftText == "draft")

        let unloaded = ChatWindowStateTests.contactMessage("elsewhere", in: fixture)
        windowState.startReply(to: unloaded)
        await windowState.refreshMessages()
        #expect(windowState.replyingTo?.id == unloaded.id)
    }

    /// The window has not shown the retraction yet as the user submits, or the retraction comes right after. The bar can also
    /// close before the refusal, as when the window shows the retraction while files upload.
    @Test(arguments: [false, true], [false, true])
    func `a submitted reply to a retracted message is refused, which restores the text and closes the bar`(
        isRetractedAfter: Bool, closesBarBefore: Bool
    ) async throws {
        let (fixture, transport) = try await Self.replyingChat()
        let windowState = fixture.windowState
        let question = try #require(windowState.replyingTo)
        if !isRetractedAfter { try await Self.amend(question, .retract, in: fixture) }
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        await fixture.store.installFetchConversationsGate(entered: entered, release: release)

        let submission = windowState.submit("Yes")
        #expect(windowState.draftText.isEmpty)
        await entered.wait()
        if isRetractedAfter { try await Self.amend(question, .retract, in: fixture) }
        if closesBarBefore { windowState.cancelReply() }
        await release.signal()
        await submission.value

        #expect(windowState.lastSendError == ChatService.ChatServiceError.messageRetracted.localizedDescription)
        #expect(windowState.draftText == "Yes")
        #expect(windowState.replyingTo == nil)
        #expect(await !transport.sentBytes.contains { String(decoding: $0, as: UTF8.self).contains("<body>") })

        _ = await windowState.submit("Yes").value
        #expect(windowState.lastSendError == nil)
    }

    @Test func `a submitted text answers its message when another reply is started meanwhile, and a file that failed still shows its error`() async throws {
        let (fixture, transport) = try await Self.replyingChat()
        let windowState = fixture.windowState
        let question = try #require(windowState.replyingTo)
        let next = ChatWindowStateTests.contactMessage("next", in: fixture)
        await fixture.transcripts.addMessage(next)
        windowState.addAttachment(url: URL(fileURLWithPath: "/nonexistent/notes.txt"))

        let submission = windowState.submit("Yes")
        windowState.startReply(to: next)
        await submission.value

        let sent = try #require(await transport.waitForSent { $0.contains("<reply") })
        #expect(try sent.contains("id=\"\(#require(question.replyReference))\""))
        #expect(windowState.replyingTo?.id == next.id)
        #expect(windowState.lastSendError != nil)
    }

    @Test func `a text submitted in a room the user is not in stays in the composer with its file`() async throws {
        let (fixture, _) = try await ChatWindowStateTests.connectedRoomTab("room@conference.example.com", type: .groupchat)
        let windowState = fixture.windowState
        try #require(windowState.blocksRoomSend)
        windowState.addAttachment(url: URL(fileURLWithPath: "/nonexistent/notes.txt"))

        await windowState.submit("Hello").value

        #expect(windowState.draftText == "Hello")
        #expect(windowState.pendingAttachments.count == 1)
    }

    @Test func `a text submitted with a file comes back to the composer when the room puts the user out during the upload`() async throws {
        let (fixture, session) = try await ChatWindowStateTests.joinedRoomTab()
        let windowState = fixture.windowState
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).txt")
        try Data("notes".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        windowState.addAttachment(url: file)
        let room = try #require(BareJID.parse("room@conference.example.com"))
        let me = RoomOccupant(nickname: "nick", affiliation: .none, role: .none)

        // Both run on the main actor in this order. The first gives way once the file is on its way.
        let submission = windowState.submit("Hello")
        let leaving = Task { @MainActor in
            #expect(windowState.pendingAttachments.isEmpty)
            await fixture.environment.chatService.handleEvent(
                .roomOccupantLeft(room: room, occupant: me, reason: .kicked(actor: nil, reason: nil), isSelf: true), accountID: fixture.accountID
            )
        }
        await leaving.value
        await submission.value

        #expect(windowState.draftText == "Hello")
        #expect(windowState.pendingAttachments.count == 1)
        #expect(await !session.transport.sentBytes.contains { String(decoding: $0, as: UTF8.self).contains("<body>") })
    }

    // MARK: - Saving

    @Test(arguments: ["Mine", "  Mine \n"])
    func `saving unchanged text closes the edit without a correction`(text: String) async throws {
        let (fixture, transport) = try await Self.connectedChat()
        await fixture.windowState.startEdit(of: ChatWindowStateTests.ownMessage("Mine", stanzaID: "m1", in: fixture))
        fixture.windowState.editText = text

        await fixture.windowState.saveEdit()

        #expect(fixture.windowState.editingMessage == nil)
        #expect(await Self.corrections(on: transport).isEmpty)
    }

    @Test func `blank text sends nothing, and a save while one is under way sends nothing more`() async throws {
        let (fixture, transport) = try await Self.connectedChat()
        let windowState = fixture.windowState
        await windowState.startEdit(of: ChatWindowStateTests.ownMessage("Mine", stanzaID: "m1", in: fixture))
        windowState.editText = " \n"
        await windowState.saveEdit()
        #expect(await Self.corrections(on: transport).isEmpty)
        #expect(windowState.editingMessage != nil)

        windowState.editText = "Fixed"
        await transport.blockSends { $0.contains("<replace") }
        let first = Task { await windowState.saveEdit() }
        await transport.waitForBlockedSend()
        await windowState.saveEdit()
        await transport.releaseBlockedSends()
        await first.value

        #expect(await Self.corrections(on: transport).count == 1)
    }

    /// The room's account is connected and the user has not joined it.
    @Test func `an edit in a room the user is not in sends nothing and keeps its text`() async throws {
        let (fixture, session) = try await ChatWindowStateTests.connectedRoomTab("room@conference.example.com", type: .groupchat)
        let windowState = fixture.windowState
        await windowState.startEdit(of: ChatWindowStateTests.ownMessage(in: fixture))
        windowState.editText = "Fixed"

        await windowState.saveEdit()

        #expect(!windowState.canSaveEdit)
        let sent = await session.transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
        #expect(!sent.contains { $0.hasPrefix("<message") })
        #expect(windowState.editText == "Fixed")
        #expect(windowState.editingMessage != nil)
    }

    @Test func `text typed again during a save counts as a change, so the next save sends it`() async throws {
        let (fixture, transport) = try await Self.connectedChat()
        let windowState = fixture.windowState
        await windowState.startEdit(of: ChatWindowStateTests.ownMessage("Mine", stanzaID: "m1", in: fixture))
        windowState.editText = "Changed"
        await transport.blockSends { $0.contains("<replace") }
        let save = Task { await windowState.saveEdit() }
        await transport.waitForBlockedSend()
        windowState.editText = "Mine"
        await transport.releaseBlockedSends()
        await save.value
        #expect(windowState.editBaseline == "Changed")

        await windowState.saveEdit()

        let corrections = await Self.corrections(on: transport)
        #expect(corrections.count == 2)
        #expect(corrections.last?.contains("<body>Mine</body>") == true)
        #expect(windowState.editingMessage == nil)
    }

    @Test func `a save that finishes after another message's edit started leaves that edit as it is`() async throws {
        let (fixture, transport) = try await Self.connectedChat()
        let windowState = fixture.windowState
        let other = await ChatWindowStateTests.ownMessage("Other", stanzaID: "m2", in: fixture)
        await windowState.startEdit(of: ChatWindowStateTests.ownMessage("Mine", stanzaID: "m1", in: fixture))
        windowState.editText = "Fixed"
        await transport.blockSends { $0.contains("<replace") }
        let save = Task { await windowState.saveEdit() }
        await transport.waitForBlockedSend()

        windowState.startEdit(of: other)
        // The save under way is another message's, so it does not hold this edit's save back.
        #expect(windowState.canSaveEdit)
        await transport.releaseBlockedSends()
        await save.value

        #expect(windowState.editingMessage?.id == other.id)
        #expect(windowState.editText == "Other")
        #expect(windowState.editBaseline == "Other")
    }

    @Test func `a message whose correction is still being sent cannot be saved again, though another message's save finished`() async throws {
        let (fixture, transport) = try await Self.connectedChat()
        let windowState = fixture.windowState
        let first = await ChatWindowStateTests.ownMessage("First", stanzaID: "m1", in: fixture)
        let second = await ChatWindowStateTests.ownMessage("Second", stanzaID: "m2", in: fixture)
        await transport.blockSends { $0.contains("<replace") && $0.contains("id=\"m1\"") }
        windowState.startEdit(of: first)
        windowState.editText = "First fixed"
        let firstSave = Task { await windowState.saveEdit() }
        await transport.waitForBlockedSend()

        windowState.startEdit(of: second)
        windowState.editText = "Second fixed"
        await windowState.saveEdit()
        windowState.startEdit(of: first)
        windowState.editText = "First fixed again"

        // Return and ✓ both go through this check before anything is sent.
        #expect(!windowState.canSaveEdit)
        await transport.releaseBlockedSends()
        await firstSave.value
        #expect(windowState.canSaveEdit)
        #expect(await Self.corrections(on: transport).count == 2)
    }

    @Test func `a chat closed and opened again while a correction is being sent cannot save another one of that message`() async throws {
        let (fixture, transport) = try await Self.connectedChat()
        let message = await ChatWindowStateTests.ownMessage("Mine", stanzaID: "m1", in: fixture)
        fixture.windowState.startEdit(of: message)
        fixture.windowState.editText = "Fixed"
        await transport.blockSends { $0.contains("<replace") }
        let save = Task { await fixture.windowState.saveEdit() }
        await transport.waitForBlockedSend()

        let reopened = ChatWindowState(jidString: ChatWindowFixture.jidString, accountID: fixture.accountID, environment: fixture.environment, reactionSuggestions: ReactionSuggestions(defaults: fixture.preferences.defaults))
        await reopened.load()
        reopened.startEdit(of: message)
        reopened.editText = "Fixed again"

        #expect(!reopened.canSaveEdit)
        await transport.releaseBlockedSends()
        await save.value
        #expect(reopened.canSaveEdit)
    }

    @Test(arguments: [false, true])
    func `a save that finishes after the edit was cancelled leaves it closed`(fails: Bool) async throws {
        let (fixture, transport) = try await Self.connectedChat()
        let windowState = fixture.windowState
        await windowState.startEdit(of: ChatWindowStateTests.ownMessage("Mine", stanzaID: "m1", in: fixture))
        windowState.editText = "Fixed"
        await transport.blockSends { $0.contains("<replace") }
        let save = Task { await windowState.saveEdit() }
        await transport.waitForBlockedSend()

        windowState.cancelEdit()
        if fails {
            await transport.failBlockedSends(with: XMPPClientError.sendFailed("The connection was closed"))
        } else {
            await transport.releaseBlockedSends()
        }
        await save.value

        #expect(windowState.editingMessage == nil)
        #expect(windowState.editError == nil)
    }

    @Test func `a failed save says why under the bubble and leaves the composer's send state alone`() async throws {
        let (fixture, transport) = try await Self.connectedChat()
        let windowState = fixture.windowState
        let failure = XMPPClientError.sendFailed("The connection was closed")
        await transport.failNextSend(matching: "<replace", error: failure)
        windowState.draftText = "draft"
        windowState.lastSendError = "Earlier failure"
        windowState.blockedSendBody = "Blocked earlier"
        await windowState.startEdit(of: ChatWindowStateTests.ownMessage("Mine", stanzaID: "m1", in: fixture))
        windowState.editText = "Fixed"

        await windowState.saveEdit()

        #expect(windowState.editError == failure.localizedDescription)
        #expect(windowState.editText == "Fixed")
        #expect(windowState.lastSendError == "Earlier failure")
        #expect(windowState.blockedSendBody == "Blocked earlier")
        #expect(windowState.plaintextRequest == nil)
        #expect(windowState.draftText == "draft")
    }

    @Test func `typing clears the reason a save failed, and a save that goes through clears it too`() async throws {
        let (fixture, transport) = try await Self.connectedChat()
        let windowState = fixture.windowState
        let failure = XMPPClientError.sendFailed("The connection was closed")
        await windowState.startEdit(of: ChatWindowStateTests.ownMessage("Mine", stanzaID: "m1", in: fixture))
        windowState.editText = "Fixed"
        await transport.failNextSend(matching: "<replace", error: failure)
        await windowState.saveEdit()
        try #require(windowState.editError != nil)

        windowState.editText = "Fixed!"
        #expect(windowState.editError == nil)

        await transport.failNextSend(matching: "<replace", error: failure)
        await windowState.saveEdit()
        try #require(windowState.editError != nil)
        await windowState.saveEdit()

        #expect(windowState.editError == nil)
        #expect(windowState.editingMessage == nil)
    }

    @Test func `an edit blocked by a request for unencrypted messages leaves a blocked reply's Send Unencrypted to send that reply`() async throws {
        let (fixture, session) = try await ChatWindowStateTests.tabBlockedByPlaintextRequest()
        let windowState = fixture.windowState
        windowState.startReply(to: ChatWindowStateTests.contactMessage("a", in: fixture))
        await windowState.sendMessage("Hello", replyingTo: windowState.replyingTo)
        try #require(windowState.offersSendUnencrypted)
        await windowState.startEdit(of: ChatWindowStateTests.ownMessage(in: fixture))
        windowState.editText = "Fixed"

        await windowState.saveEdit()
        #expect(windowState.editError != nil)
        #expect(windowState.offersSendUnencrypted)
        #expect(windowState.blockedSendBody == "Hello")
        await windowState.confirmPlaintextAndSend()

        let sent = try await session.next("<reply")
        #expect(sent.contains("<reply xmlns=\"urn:xmpp:reply:0\" id=\"a\"") && sent.contains("Hello"))
    }

    // MARK: - Composer

    @Test func `what is typed while a message is sent stays in the composer`() async throws {
        let (fixture, transport) = try await Self.connectedChat()
        let windowState = fixture.windowState
        await transport.blockSends { $0.contains("<body>First</body>") }
        let send = Task { await windowState.sendMessage("First", replyingTo: windowState.replyingTo) }
        await transport.waitForBlockedSend()

        windowState.draftText = "Second"
        await transport.releaseBlockedSends()
        await send.value

        #expect(windowState.draftText == "Second")
        #expect(windowState.lastSendError == nil)
    }

    @Test(arguments: [nil, Data("not an image".utf8)])
    func `a pasted image that cannot be read or saved shows as a send error`(data: Data?) async throws {
        let fixture = try await ChatWindowFixture.make()

        fixture.windowState.addPastedContent(data.map { .image($0, name: "Image") } ?? .unreadableImage)

        try await eventually { fixture.windowState.lastSendError != nil }
        #expect(fixture.windowState.pendingAttachments.isEmpty)
    }
}
