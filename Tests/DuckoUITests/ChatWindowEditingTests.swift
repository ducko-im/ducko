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
        try await eventually { fixture.environment.accountService.connectedClient(for: fixture.accountID) != nil }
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

        let reopened = ChatWindowState(jidString: ChatWindowFixture.jidString, accountID: fixture.accountID, environment: fixture.environment)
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
        windowState.lastFailedSendBody = "Blocked earlier"
        await windowState.startEdit(of: ChatWindowStateTests.ownMessage("Mine", stanzaID: "m1", in: fixture))
        windowState.editText = "Fixed"

        await windowState.saveEdit()

        #expect(windowState.editError == failure.localizedDescription)
        #expect(windowState.editText == "Fixed")
        #expect(windowState.lastSendError == "Earlier failure")
        #expect(windowState.lastFailedSendBody == "Blocked earlier")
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
        await windowState.sendMessage("Hello")
        try #require(windowState.offersSendUnencrypted)
        await windowState.startEdit(of: ChatWindowStateTests.ownMessage(in: fixture))
        windowState.editText = "Fixed"

        await windowState.saveEdit()
        #expect(windowState.editError != nil)
        #expect(windowState.offersSendUnencrypted)
        #expect(windowState.lastFailedSendBody == "Hello")
        await windowState.confirmPlaintextAndSend()

        let sent = try await session.next("<reply")
        #expect(sent.contains("<reply xmlns=\"urn:xmpp:reply:0\" id=\"a\"") && sent.contains("Hello"))
    }

    // MARK: - Composer

    @Test func `what is typed while a message is sent stays in the composer`() async throws {
        let (fixture, transport) = try await Self.connectedChat()
        let windowState = fixture.windowState
        await transport.blockSends { $0.contains("<body>First</body>") }
        let send = Task { await windowState.sendMessage("First") }
        await transport.waitForBlockedSend()

        windowState.draftText = "Second"
        await transport.releaseBlockedSends()
        await send.value

        #expect(windowState.draftText == "Second")
        #expect(windowState.lastSendError == nil)
    }

    @Test(arguments: [ComposerPasteboard.Attachment.unreadableImage, .image(Data("not an image".utf8))])
    func `a pasted image that cannot be read or saved shows as a send error`(attachment: ComposerPasteboard.Attachment) async throws {
        let fixture = try await ChatWindowFixture.make()

        fixture.windowState.addPastedContent(attachment)

        try await eventually { fixture.windowState.lastSendError != nil }
        #expect(fixture.windowState.pendingAttachments.isEmpty)
    }
}
