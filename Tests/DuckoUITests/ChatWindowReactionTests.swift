import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoUI

@MainActor
struct ChatWindowReactionTests {
    private let others = TranscriptRow.Reaction(id: "👍", emoji: "👍", people: ["Bob"], isOwn: false)
    private let own = TranscriptRow.Reaction(id: "🎉", emoji: "🎉", people: ["You"], isOwn: true)

    private func row(stanzaID: String?, type: String = "chat", isEncrypted: Bool = false) -> TranscriptRow.Message {
        var row = makeMessageRow(ChatMessage(
            id: UUID(), conversationID: UUID(), stanzaID: stanzaID, fromJID: "bob@example.com", body: "Hi", timestamp: Date(),
            isOutgoing: false, isDelivered: false, isEdited: false, type: type, isEncrypted: isEncrypted
        ))
        row.reactions = [others, own]
        return row
    }

    @Test func `a message without the id a reaction names takes no new reaction`() async throws {
        let windowState = try await ChatWindowFixture.make().windowState

        let named = try #require(windowState.reactionActions(for: row(stanzaID: "m1")))
        let unnamed = try #require(windowState.reactionActions(for: row(stanzaID: nil)))

        #expect(named.toggle(others) != nil)
        #expect(unnamed.toggle(others) == nil)
        #expect(unnamed.toggle(own) != nil)
    }

    @Test(arguments: ["room@conference.example.com", "room@conference.example.com/bob"])
    func `a room the user is not in, and a private chat within one, offer no change to a reaction`(jidString: String) async throws {
        let type: Conversation.ConversationType = jidString.contains("/") ? .chat : .groupchat
        let windowState = try await ChatWindowFixture.make(jidString: jidString, type: type).windowState

        #expect(windowState.reactionActions(for: row(stanzaID: "m1")) == nil)
    }

    @Test func `a reaction that fails says why over the composer`() async throws {
        let windowState = try await ChatWindowFixture.make().windowState

        await windowState.toggleReaction("👍", on: row(stanzaID: "m1").message, acceptsUnencrypted: false)

        #expect(windowState.lastSendError != nil)
    }

    @Test func `a reaction that goes out clears the error of one that did not`() async throws {
        let (fixture, _) = try await connectedChat()
        let windowState = fixture.windowState
        let message = try #require(windowState.messages.first)
        await windowState.toggleReaction("no emoji", on: message, acceptsUnencrypted: false)
        try #require(windowState.lastSendError != nil)

        await windowState.toggleReaction("👍", on: message, acceptsUnencrypted: false)

        #expect(windowState.lastSendError == nil)
    }

    @Test func `the open list keeps its actions when the last reaction goes, and only one list is open`() async throws {
        let windowState = try await ChatWindowFixture.make().windowState
        var row = row(stanzaID: "m1")
        row.reactions = []
        #expect(windowState.reactionActions(for: row) == nil)

        row.listsAllReactions = true
        #expect(windowState.reactionActions(for: row)?.toggle(others) != nil)

        windowState.listsAllReactions(on: row.message).wrappedValue = true
        let other = self.row(stanzaID: "m2").message
        windowState.listsAllReactions(on: other).wrappedValue = true
        #expect(!windowState.listsAllReactions(on: row.message).wrappedValue)
        // The list of a message that has gone from view closes late.
        windowState.listsAllReactions(on: row.message).wrappedValue = false
        #expect(windowState.listsAllReactions(on: other).wrappedValue)
    }

    // MARK: - Changing

    /// A connected chat with `count` stored messages of the contact, a second apart, all of which take reactions.
    private func connectedChat(messages count: Int = 1) async throws -> (fixture: ChatWindowFixture, transport: MockTransport) {
        let transport = MockTransport()
        let fixture = try await ChatWindowFixture.make(clientFactory: MockXMPPClientFactory(transport: transport, modules: [ChatModule()]), loads: false)
        try await fixture.transcripts.appendMessages((0 ..< count).map { index in
            ChatMessage(
                id: UUID(), conversationID: fixture.conversationID, stanzaID: "m\(index)", fromJID: "bob@example.com", body: "Hi",
                timestamp: Date(timeIntervalSince1970: 1_772_400_000 + TimeInterval(index)), isOutgoing: false, isDelivered: false, isEdited: false,
                type: "chat"
            )
        })
        await fixture.windowState.load()
        try await MockServerSession(transport: transport).connect(fixture.environment, accountID: fixture.accountID)
        return (fixture, transport)
    }

    @Test func `the user's reaction shows on a message older than a refresh reads, and goes when it is refused`() async throws {
        let (fixture, transport) = try await connectedChat(messages: MessageWindow.refreshDepth + 50)
        let windowState = fixture.windowState
        let list = StandInTranscriptList(attachedTo: windowState.scroller)
        list.arrive(at: .reading(id: UUID(), offset: 40))
        while windowState.messages.count <= MessageWindow.refreshDepth {
            await windowState.loadOlderMessages()
        }
        let oldest = try #require(windowState.messages.first)

        await windowState.toggleReaction("👍", on: oldest, acceptsUnencrypted: false)

        #expect(windowState.messages.first?.id == oldest.id)
        #expect(windowState.messages.first?.shownReactions.map(\.emoji) == ["👍"])

        let sent = try await awaitSent(on: transport) { $0.contains("<reactions") }
        let reactionID = try #require(extractIQID(from: sent))
        let bob = try #require(JID.parse("bob@example.com"))
        let error = XMPPStanzaError(errorType: .modify, condition: .notAcceptable)
        await fixture.environment.chatService.handleEvent(.messageError(messageID: reactionID, from: bob, error: error), accountID: fixture.accountID)
        await windowState.refreshMessages()

        #expect(windowState.messages.first?.id == oldest.id)
        #expect(windowState.messages.first?.shownReactions.isEmpty == true)
    }

    @Test func `only an emoji the user added counts for what the next picker offers`() async throws {
        let (fixture, _) = try await connectedChat(messages: 3)
        let windowState = fixture.windowState
        let suggestions = windowState.reactions.suggestions
        let messages = windowState.messages

        await windowState.toggleReaction("🦆", on: messages[0], acceptsUnencrypted: false)
        let afterAdding = suggestions.counts
        await windowState.toggleReaction("🦆", on: messages[0], acceptsUnencrypted: false)
        let afterRemoving = suggestions.counts
        let open = try #require(await windowState.reactionOffer(for: messages[0]))
        await windowState.toggleReaction("🦆", on: messages[1], acceptsUnencrypted: false)
        let next = try #require(await windowState.reactionOffer(for: messages[0]))
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
        let beforeFailing = suggestions.counts
        await windowState.toggleReaction("🎉", on: messages[2], acceptsUnencrypted: false)

        #expect(afterAdding == ["🦆": 1])
        #expect(afterRemoving == afterAdding)
        #expect(!open.emojis.contains("🦆"))
        #expect(next.emojis.contains("🦆"))
        #expect(suggestions.counts == beforeFailing)
    }

    // MARK: - New Messages

    /// A connected chat of five messages, which shows the line above the fourth. All of them fit in its list. With
    /// `reactsBefore`, the user reacted to the fourth before the line was drawn.
    private func chatWithNewMessages(reactsBefore: Bool = false) async throws -> (fixture: ChatWindowFixture, list: StandInTranscriptList) {
        let (fixture, _) = try await connectedChat(messages: 5)
        let windowState = fixture.windowState
        if reactsBefore {
            await windowState.toggleReaction("👍", on: windowState.messages[3], acceptsUnencrypted: false)
        }
        try await fixture.store.updateConversation(fixture.conversationID) { $0.unreadCount = 2 }
        try await fixture.environment.chatService.loadConversations(for: fixture.accountID)
        let list = StandInTranscriptList(attachedTo: windowState.scroller)
        windowState.isShown = true
        await windowState.showNewMessages()
        try #require(windowState.newMessagesStart == windowState.messages[3].id)
        list.arrive(at: .newest)
        return (fixture, list)
    }

    @Test(arguments: [(2, true), (3, false), (4, false)])
    func `only a reaction to a message below the line takes it away, and the view and the unread count stay as they are`(index: Int, staysDrawn: Bool) async throws {
        let (fixture, list) = try await chatWithNewMessages()
        let windowState = fixture.windowState
        let start = windowState.messages[3].id

        await windowState.toggleReaction("👍", on: windowState.messages[index], acceptsUnencrypted: false)
        await windowState.refreshMessages()

        #expect(windowState.messages[index].shownReactions.map(\.emoji) == ["👍"])
        #expect(windowState.newMessagesStart == (staysDrawn ? start : nil))
        #expect(list.takenRequests == [.showNewMessages(start)])
        #expect(windowState.scroller.positionToKeep == (staysDrawn ? .newMessages(from: start) : .newest))
        #expect(windowState.unreadCount == 2)
    }

    /// Storing the reaction asks for a refresh of its own, which can be under way when the send ends.
    @Test func `the line goes in one step with the reaction showing`() async throws {
        let (fixture, _) = try await chatWithNewMessages()
        let windowState = fixture.windowState
        let message = windowState.messages[4]
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        await fixture.transcripts.installFetchNotesGate(entered: entered, release: release)
        let refresh = Task { await windowState.refreshMessages() }
        try #require(try await boundedOutcome { await entered.wait() } != nil)

        // The refresh under way read the messages before the reaction was stored, so the reaction shows only once it goes
        // round again.
        await windowState.toggleReaction("👍", on: message, acceptsUnencrypted: false)
        #expect(windowState.messages[4].shownReactions.isEmpty)
        #expect(windowState.newMessagesStart != nil)
        await release.signal()
        await refresh.value

        #expect(!windowState.messages[4].shownReactions.isEmpty)
        #expect(windowState.newMessagesStart == nil)
    }

    @Test func `a message that arrives together with the reaction gets a line of its own`() async throws {
        let (fixture, _) = try await chatWithNewMessages()
        let windowState = fixture.windowState
        // The earlier ones were read, and this one was not when it came.
        let arrived = ChatMessage(
            id: UUID(), conversationID: fixture.conversationID, stanzaID: "m5", fromJID: "bob@example.com", body: "Hi",
            timestamp: Date(timeIntervalSince1970: 1_772_400_005), isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
        )
        try await fixture.transcripts.appendMessage(arrived)
        try await fixture.store.updateConversation(fixture.conversationID) { $0.unreadCount = 1 }
        try await fixture.environment.chatService.loadConversations(for: fixture.accountID)

        await windowState.toggleReaction("👍", on: windowState.messages[4], acceptsUnencrypted: false)

        #expect(!windowState.messages[4].shownReactions.isEmpty)
        #expect(windowState.newMessagesStart == arrived.id)
    }

    @Test func `the line goes as well when its message is no longer loaded`() async throws {
        let count = MessageWindow.restingCount + 20
        let (fixture, _) = try await connectedChat(messages: count)
        let windowState = fixture.windowState
        func setUnreadCount(_ unread: Int) async throws {
            try await fixture.store.updateConversation(fixture.conversationID) { $0.unreadCount = unread }
            try await fixture.environment.chatService.loadConversations(for: fixture.accountID)
        }
        try await setUnreadCount(count - 1)
        let list = StandInTranscriptList(attachedTo: windowState.scroller)
        windowState.isShown = true
        await windowState.showNewMessages()
        let start = try #require(windowState.newMessagesStart)
        // Read up to the newest one, where a refresh cuts the window back.
        list.arrive(at: .newest)
        try await setUnreadCount(0)
        await windowState.refreshMessages()
        try #require(!windowState.messages.contains { $0.id == start })

        let newest = try #require(windowState.messages.last)
        await windowState.toggleReaction("👍", on: newest, acceptsUnencrypted: false)

        #expect(windowState.newMessagesStart == nil)
    }

    @Test func `a reaction that fails or is taken back leaves the line`() async throws {
        let (fixture, _) = try await chatWithNewMessages(reactsBefore: true)
        let windowState = fixture.windowState
        let message = windowState.messages[3]
        try #require(message.shownReactions.map(\.emoji) == ["👍"])

        await windowState.toggleReaction("no emoji", on: message, acceptsUnencrypted: false)
        #expect(windowState.newMessagesStart == message.id)
        await windowState.toggleReaction("👍", on: message, acceptsUnencrypted: false)

        #expect(windowState.messages[3].shownReactions.isEmpty)
        #expect(windowState.newMessagesStart == message.id)
    }

    // MARK: - Encryption

    @Test func `reactions are said to go out in the clear only where the chat or the message is encrypted, and only in the chat asked about`() async throws {
        let fixture = try await ChatWindowFixture.make()
        let windowState = fixture.windowState
        let other = try await ChatWindowFixture.make().windowState
        await windowState.reactions.encryption.run(waitingAtMost: arrivalTimeout) { true }

        let (plain, encrypted) = (row(stanzaID: "m1"), row(stanzaID: "m1", isEncrypted: true))
        #expect(windowState.reactionActions(for: plain)?.goUnencrypted == false)
        #expect(windowState.reactionActions(for: encrypted)?.goUnencrypted == true)
        #expect(other.reactionActions(for: encrypted)?.goUnencrypted == false)

        try await fixture.environment.chatService.setEncryptionEnabled(true, for: fixture.conversationID, accountID: fixture.accountID)
        #expect(windowState.reactionActions(for: plain)?.goUnencrypted == true)
    }

    private static func trustingStore() async throws -> MockOMEMOStore {
        try await .trustingLegacyDevice(of: "bob@example.com", for: "alice@example.com")
    }

    /// A connected chat with one encrypted and one plain message of the contact, whose only device reads legacy OMEMO alone.
    private func legacyChat(omemoStore: MockOMEMOStore? = nil) async throws -> (fixture: ChatWindowFixture, transport: MockTransport) {
        let omemoStore = if let omemoStore { omemoStore } else { try await Self.trustingStore() }
        let transport = MockTransport()
        await replyWithLegacyOMEMODevice(of: "bob@example.com", on: transport)
        let pep = PEPModule()
        let fixture = try await ChatWindowFixture.make(
            clientFactory: MockXMPPClientFactory(transport: transport, modules: [ChatModule(), pep, OMEMOModule(pepModule: pep)]),
            omemoStore: omemoStore, loads: false
        )
        try await fixture.transcripts.appendMessages([true, false].map { isEncrypted in
            ChatMessage(
                id: UUID(), conversationID: fixture.conversationID, stanzaID: isEncrypted ? "secret" : "plain", fromJID: "bob@example.com", body: "Hi",
                timestamp: Date(timeIntervalSince1970: isEncrypted ? 1_772_400_000 : 1_772_400_001), isOutgoing: false, isDelivered: false,
                isEdited: false, type: "chat", isEncrypted: isEncrypted
            )
        })
        await fixture.windowState.load()
        try await MockServerSession(transport: transport).connect(fixture.environment, accountID: fixture.accountID)
        return (fixture, transport)
    }

    private func sentReactions(on transport: MockTransport) async -> Int {
        await transport.sentBytes.count { String(decoding: $0, as: UTF8.self).contains("<reactions") }
    }

    @Test func `a reaction the user does not know to go out in the clear is held back, and sent once they had the time to read why`() async throws {
        let (fixture, transport) = try await legacyChat()
        let windowState = fixture.windowState
        let message = try #require(windowState.messages.first)
        let notice = "Reactions here aren't encrypted. React again to send it anyway."

        await windowState.toggleReaction("👍", on: message, acceptsUnencrypted: false)
        #expect(windowState.lastSendError == notice)
        #expect(windowState.reactions.encryption.goUnencrypted)
        // As the second half of a double-click.
        await windowState.toggleReaction("👍", on: message, acceptsUnencrypted: true)
        #expect(windowState.lastSendError == notice)
        #expect(await sentReactions(on: transport) == 0)

        windowState.reactions.encryption.noteHeldBack(at: .now - .seconds(2))
        await windowState.toggleReaction("👍", on: message, acceptsUnencrypted: true)
        #expect(windowState.lastSendError == nil)
        #expect(await sentReactions(on: transport) == 1)
    }

    /// As when `ducko` switches it on beside the app, which hears nothing of it.
    @Test func `encryption switched on where the window does not see it holds a reaction back only once`() async throws {
        let (fixture, transport) = try await legacyChat()
        let windowState = fixture.windowState
        let plain = try #require(windowState.messages.last)
        try await fixture.store.updateConversation(fixture.conversationID) { $0.encryptionEnabled = true }
        #expect(windowState.liveConversation?.encryptionEnabled == false)

        await windowState.toggleReaction("👍", on: plain, acceptsUnencrypted: false)

        #expect(await sentReactions(on: transport) == 0)
        let offer = try #require(await windowState.reactionOffer(for: plain, waitingAtMost: arrivalTimeout))
        #expect(offer.saysUnencrypted(windowState.reactions.encryption))
    }

    /// After a reaction was held back, one click comes before the user has read the text, and one after. Looking up the
    /// contact's devices takes so long that the second click waits for the first.
    @Test func `clicks held back late neither ask for more time to read nor leave their text once the reaction went out`() async throws {
        let omemoStore = try await Self.trustingStore()
        let (fixture, transport) = try await legacyChat(omemoStore: omemoStore)
        let windowState = fixture.windowState
        let encryption = windowState.reactions.encryption
        let message = try #require(windowState.messages.first)
        await windowState.toggleReaction("👍", on: message, acceptsUnencrypted: false)
        encryption.noteHeldBack(at: .now - .seconds(2))
        let release = AsyncSemaphore()
        await omemoStore.setBeforeDeviceLoad(of: "bob@example.com") { await release.wait() }

        let early = Task { await windowState.toggleReaction("👍", on: message, acceptsUnencrypted: false) }
        try await eventually { windowState.lastSendError == nil }
        windowState.lastSendError = ChatService.ChatServiceError.reactionNotEncrypted.localizedDescription
        let late = Task { await windowState.toggleReaction("👍", on: message, acceptsUnencrypted: true) }
        try await eventually { windowState.lastSendError == nil }
        windowState.lastSendError = ChatService.ChatServiceError.reactionNotEncrypted.localizedDescription
        await release.signal()
        await early.value
        #expect(encryption.hasBeenRead())
        await late.value

        #expect(await sentReactions(on: transport) == 1)
        #expect(windowState.lastSendError == nil)
    }

    @Test func `how reactions go out is asked of the chat service, and only for a message where it matters`() async throws {
        let (fixture, transport) = try await legacyChat()
        let windowState = fixture.windowState
        let encryption = windowState.reactions.encryption
        let (secret, plain) = try (#require(windowState.messages.first), #require(windowState.messages.last))
        // Signing in asks for the account's own devices, which can still be under way.
        let requests = {
            await transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }.count { $0.contains("<items") && $0.contains("bob@example.com") }
        }
        let before = await requests()

        await windowState.refreshReactionEncryption(for: plain)
        #expect(await requests() == before)
        #expect(!encryption.goUnencrypted)

        let offer = try #require(await windowState.reactionOffer(for: secret, waitingAtMost: arrivalTimeout))
        #expect(offer.saysUnencrypted(encryption))
        #expect(await requests() > before)
    }

    @Test func `the picker says nothing of encryption once it is found out that nothing would go out`() async throws {
        let windowState = try await ChatWindowFixture.make().windowState
        await windowState.reactions.encryption.run(waitingAtMost: arrivalTimeout) { true }

        let offer = try #require(await windowState.reactionOffer(for: row(stanzaID: "m1", isEncrypted: true).message, waitingAtMost: arrivalTimeout))

        #expect(!offer.hasEncryptionLine)
    }

    /// After a reaction was held back, the user reacts again before the picker's own question is answered.
    @Test func `a choice in the picker counts as knowing once its line says so, also while it is asked anew`() async throws {
        let encryption = ReactionEncryptionCheck()
        let release = AsyncSemaphore()
        let question = Task { await encryption.run(waitingAtMost: arrivalTimeout) { await release.wait(); return false } }
        try await eventually { encryption.isRunning }
        let offer = { ReactionOffer(emojis: ["👍"], takesOthers: true, hasEncryptionLine: $0) }
        #expect(!offer(true).saysUnencrypted(encryption))

        encryption.noteHeldBack()
        let again = Task { await encryption.run(waitingAtMost: arrivalTimeout) { await release.wait(); return true } }
        try await eventually { encryption.isRunning }
        #expect(offer(true).saysUnencrypted(encryption))
        #expect(!offer(false).saysUnencrypted(encryption))
        await release.signal()
        await release.signal()
        await question.value
        await again.value
    }

    @Test func `the picker waits for how reactions go out before it opens, where that matters`() async throws {
        let windowState = try await ChatWindowFixture.make().windowState
        let encryption = windowState.reactions.encryption
        let release = AsyncSemaphore()
        let question = Task { await encryption.run(waitingAtMost: arrivalTimeout) { await release.wait(); return true } }
        try await eventually { encryption.isRunning }

        let unasked = try #require(await windowState.reactionOffer(for: row(stanzaID: "m1").message))
        #expect(encryption.isRunning)
        var hasOpened = false
        let asked = Task {
            let offer = await windowState.reactionOffer(for: row(stanzaID: "m1", isEncrypted: true).message, waitingAtMost: arrivalTimeout)
            hasOpened = true
            return offer
        }
        await leaveTimeForUnwantedWork()
        #expect(!hasOpened)
        await release.signal()

        #expect(!unasked.hasEncryptionLine)
        #expect(await asked.value?.hasEncryptionLine == true)
        #expect(encryption.goUnencrypted)
        await question.value
    }

    @Test func `a server that does not answer holds the picker back only shortly, and its line is kept free`() async throws {
        let windowState = try await ChatWindowFixture.make().windowState
        let encryption = windowState.reactions.encryption
        let release = AsyncSemaphore()
        let question = Task { await encryption.run(waitingAtMost: arrivalTimeout) { await release.wait(); return false } }
        try await eventually { encryption.isRunning }

        let opening = Task { await windowState.reactionOffer(for: row(stanzaID: "m1", isEncrypted: true).message) }
        let offer = try #require(try await boundedResult(of: opening, timeout: arrivalTimeout)).get()

        #expect(offer?.hasEncryptionLine == true)
        #expect(encryption.isRunning)
        await release.signal()
        await question.value
    }

    // MARK: - Emoji panel

    @Test func `what the panel inserts becomes the reaction, leaves the draft and gives the composer the keyboard`() async throws {
        let (fixture, transport) = try await connectedChat()
        let windowState = fixture.windowState
        let message = try #require(windowState.messages.first)
        windowState.draftText = "draft"
        let focusRequest = windowState.composerFocusRequest

        await windowState.react(with: "👀", chosenFor: EmojiPanelRequest(messageID: message.id, acceptsUnencrypted: false))

        #expect(windowState.messages.first?.shownReactions.map(\.emoji) == ["👀"])
        #expect(windowState.draftText == "draft")
        #expect(windowState.composerFocusRequest != focusRequest)
        #expect(await transport.sentBytes.count { String(decoding: $0, as: UTF8.self).contains("<reactions") } == 1)
    }

    @Test func `asking for another picker ends a wait for the panel and gives the composer the keyboard`() async throws {
        let windowState = try await ChatWindowFixture.make().windowState
        let focusRequest = windowState.composerFocusRequest

        windowState.leavePanel()
        #expect(windowState.composerFocusRequest == focusRequest)

        windowState.reactions.panelRequest = EmojiPanelRequest(messageID: UUID(), acceptsUnencrypted: false)
        windowState.leavePanel()
        #expect(windowState.reactions.panelRequest == nil)
        #expect(windowState.composerFocusRequest == focusRequest + 1)
    }

    @Test(arguments: ["→", "a", "👀👀", "👀 ", ""])
    func `what the panel inserts is no reaction unless it is one emoji`(text: String) async throws {
        let (fixture, transport) = try await connectedChat()
        let windowState = fixture.windowState

        let request = try EmojiPanelRequest(messageID: #require(windowState.messages.first).id, acceptsUnencrypted: false)
        await windowState.react(with: text, chosenFor: request)

        #expect(windowState.lastSendError == ChatService.ChatServiceError.notAnEmoji.localizedDescription)
        #expect(await !transport.sentBytes.contains { String(decoding: $0, as: UTF8.self).contains("<reactions") })
    }

    @Test func `the end of one wait for the panel leaves a newer one`() async throws {
        let windowState = try await ChatWindowFixture.make().windowState
        let first = EmojiPanelRequest(messageID: UUID(), acceptsUnencrypted: false)
        let second = EmojiPanelRequest(messageID: first.messageID, acceptsUnencrypted: false)
        windowState.reactions.panelRequest = second

        windowState.endPanelRequest(first)
        #expect(windowState.reactions.panelRequest?.id == second.id)
        windowState.endPanelRequest(second)
        #expect(windowState.reactions.panelRequest == nil)
    }

    // MARK: - Room limits

    /// A connected chat with a room that lists the emoji it takes.
    private func limitedRoom(allowed: [String]) async throws -> (fixture: ChatWindowFixture, transport: MockTransport) {
        let transport = MockTransport()
        let room = try #require(BareJID.parse("room@conference.example.com"))
        let fixture = try await ChatWindowFixture.make(
            jidString: room.description, type: .groupchat, clientFactory: MockXMPPClientFactory(transport: transport, modules: [MUCModule()]), loads: false
        )
        var source = FixedFeatureSource.archiving(roomFeatures: [XMPPNamespaces.occupantID])
        source.roomForms = [[
            DataFormField(variable: "FORM_TYPE", values: [XMPPNamespaces.reactionRestrictions]), DataFormField(variable: "allowlist", values: allowed)
        ]]
        fixture.environment.chatService.featureSource = source
        await fixture.transcripts.addMessage(ChatMessage(
            id: UUID(), conversationID: fixture.conversationID, stanzaID: "m1", serverID: "s1", fromJID: "bob", body: "Hi",
            timestamp: Date(timeIntervalSince1970: 1_772_400_000), isOutgoing: false, isDelivered: false, isEdited: false, type: "groupchat"
        ))
        await fixture.windowState.load()
        try await MockServerSession(transport: transport).connect(fixture.environment, accountID: fixture.accountID)
        let occupancy = RoomOccupancy(nickname: "me", occupants: [], subject: nil, ownOccupantID: "occupant-me")
        await fixture.environment.chatService.handleEvent(.roomJoined(room: room, occupancy: occupancy, isNewlyCreated: false), accountID: fixture.accountID)
        return (fixture, transport)
    }

    @Test func `a room's list limits what the picker offers and what the panel can add`() async throws {
        let (fixture, transport) = try await limitedRoom(allowed: ["👍", "👎"])
        let windowState = fixture.windowState
        let message = try #require(windowState.messages.first)

        let offer = try #require(await windowState.reactionOffer(for: message))
        await windowState.react(with: "👀", chosenFor: EmojiPanelRequest(messageID: message.id, acceptsUnencrypted: false))

        #expect(offer.emojis == ["👍", "👎"])
        #expect(!offer.takesOthers)
        var row = makeMessageRow(message)
        let ruledOut = TranscriptRow.Reaction(id: "👀", emoji: "👀", people: ["Bob"], isOwn: false)
        row.reactions = [others, ruledOut]
        #expect(windowState.reactionActions(for: row)?.toggle(others) != nil)
        #expect(windowState.reactionActions(for: row)?.toggle(ruledOut) == nil)
        #expect(windowState.lastSendError == ChatService.ChatServiceError.emojiNotAllowed("👀").localizedDescription)
        #expect(await !transport.sentBytes.contains { String(decoding: $0, as: UTF8.self).contains("<reactions") })
    }

    @Test func `the panel is offered where a room takes more emoji than the picker shows`() async throws {
        let (fixture, _) = try await limitedRoom(allowed: ["👍", "👎", "🎉", "🚀", "👀", "🦆", "🐸"])

        #expect(try await fixture.windowState.reactionOffer(for: #require(fixture.windowState.messages.first))?.takesOthers == true)
    }
}
