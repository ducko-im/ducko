import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoUI

/// Showing where a chat's new messages start.
@MainActor
struct ChatNewMessagesTests {
    @MainActor
    private struct Fixture {
        let chat: ChatWindowFixture
        let container: ChatContainerState
        let messages: [ChatMessage]

        var key: ConversationKey {
            ConversationKey(accountID: chat.accountID, jid: ChatWindowFixture.jidString)
        }

        var state: ChatWindowState {
            get throws { try #require(container.state(for: key)) }
        }

        var unreadCount: Int? {
            chat.environment.chatService.openConversations.first { $0.id == chat.conversationID }?.unreadCount
        }

        var isActive: Bool {
            chat.environment.chatService.activeConversationID == chat.conversationID
        }

        /// Stores a message as catch-up counts one: unread, also in the chat in view.
        func miss(_ message: ChatMessage) async throws {
            try await chat.transcripts.appendMessage(message)
            try await setUnreadCount((unreadCount ?? 0) + 1)
        }

        /// Without a read position, which would have to follow the count.
        func setUnreadCount(_ count: Int) async throws {
            try await chat.store.updateConversation(chat.conversationID) {
                $0.unreadCount = count
                $0.readPosition = nil
            }
            try await chat.environment.chatService.loadConversations(for: chat.accountID)
        }
    }

    /// A chat of `count` received messages, the last `unread` of them unread, in the tab of a focused chat window.
    private static func make(count: Int, unread: Int) async throws -> Fixture {
        let chat = try await ChatWindowFixture.make(callEngine: SilentCallEngine(), loads: false)
        let messages = (0 ..< count).map { message(in: chat, at: TimeInterval($0)) }
        for message in messages {
            try await chat.transcripts.appendMessage(message)
        }
        let container = ChatContainerState(environment: chat.environment, defaults: chat.preferences.defaults)
        let fixture = Fixture(chat: chat, container: container, messages: messages)
        try await fixture.setUnreadCount(unread)
        return fixture
    }

    private static func message(in chat: ChatWindowFixture, at offset: TimeInterval) -> ChatMessage {
        ChatMessage(
            id: UUID(), conversationID: chat.conversationID, stanzaID: UUID().uuidString, fromJID: ChatWindowFixture.jidString, body: "hello",
            timestamp: Date(timeIntervalSince1970: 1_700_000_000 + offset), isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
        )
    }

    /// Opens the chat's tab in the focused window, with a list to show it.
    private func open(_ fixture: Fixture) async throws -> StandInTranscriptList {
        fixture.container.open(ChatWindowFixture.jidString, accountID: fixture.chat.accountID)
        let state = try fixture.state
        let list = StandInTranscriptList(attachedTo: state.scroller)
        fixture.container.isWindowOpen = true
        fixture.container.isWindowFocused = true
        try await eventually { state.conversation != nil && !state.isLoading }
        return list
    }

    @Test func `a chat opened with unread messages shows their line before they count as read`() async throws {
        let fixture = try await Self.make(count: 5, unread: 2)
        let list = try await open(fixture)
        let state = try fixture.state

        try await eventually { state.newMessagesStart == fixture.messages[3].id }
        #expect(list.takenRequests.last == .showNewMessages(fixture.messages[3].id))
        await leaveTimeForUnwantedWork()
        #expect(!fixture.isActive)
        #expect(fixture.unreadCount == 2)

        list.arrive(at: .newest)
        try await eventually { fixture.isActive && fixture.unreadCount == 0 }
        #expect(state.newMessagesStart == fixture.messages[3].id)
    }

    @Test func `new messages that do not fit stay unread until the reader reaches the newest one`() async throws {
        let fixture = try await Self.make(count: 120, unread: 90)
        let list = try await open(fixture)
        let state = try fixture.state
        let start = fixture.messages[30]

        // The first of them is further back than a chat opens on.
        try await eventually { state.newMessagesStart == start.id }
        #expect(state.messages.contains { $0.id == start.id })
        #expect(state.messages.last?.id == fixture.messages.last?.id)
        list.arrive(at: .reading(id: start.id, offset: 0))
        await leaveTimeForUnwantedWork()
        #expect(fixture.unreadCount == 90)

        list.arrive(at: .newest)
        try await eventually { fixture.unreadCount == 0 }
    }

    @Test func `the view follows the newest message again once the new ones were read`() async throws {
        let fixture = try await Self.make(count: 5, unread: 2)
        let list = try await open(fixture)
        let state = try fixture.state
        try await eventually { state.newMessagesStart != nil }
        try #require(state.scroller.positionToKeep == .newMessages(from: fixture.messages[3].id))

        list.arrive(at: .newest)
        try await eventually { fixture.isActive && fixture.unreadCount == 0 }

        #expect(state.scroller.positionToKeep == .newest)
    }

    /// An encrypted message whose notice was read later counts twice.
    @Test func `a count higher than the messages the chat holds puts the line above all of them`() async throws {
        let fixture = try await Self.make(count: 3, unread: 4)
        _ = try await open(fixture)
        let state = try fixture.state

        try await eventually { state.newMessagesStart == fixture.messages[0].id }
        await leaveTimeForUnwantedWork()
        #expect(fixture.unreadCount == 4)
    }

    @Test func `messages missed while the chat is in view get the line, and the next ones move it`() async throws {
        let fixture = try await Self.make(count: 3, unread: 0)
        let list = try await open(fixture)
        let state = try fixture.state
        try await eventually { fixture.isActive }
        #expect(state.newMessagesStart == nil)

        for offset in [10.0, 20.0] {
            let missed = Self.message(in: fixture.chat, at: offset)
            try await fixture.miss(missed)
            fixture.container.unreadCountChanged()

            try await eventually { state.newMessagesStart == missed.id && !fixture.isActive }
            list.arrive(at: .newest)
            try await eventually { fixture.isActive && fixture.unreadCount == 0 }
        }
    }

    @Test func `messages that arrive while another app is in front get the line at once, together with it`() async throws {
        let fixture = try await Self.make(count: 3, unread: 0)
        _ = try await open(fixture)
        let state = try fixture.state
        try await eventually { fixture.isActive }
        fixture.container.isWindowFocused = false
        // So that only the refresh below runs.
        await state.showNewMessages()
        let missed = Self.message(in: fixture.chat, at: 10)
        var showedWithoutLine = false
        let watching = Task {
            for await (newest, start) in Observations({ (state.messages.last?.id, state.newMessagesStart) }) where newest == missed.id {
                showedWithoutLine = start == nil
                return
            }
        }
        await Task.yield()

        try await fixture.miss(missed)
        fixture.container.unreadCountChanged()

        try #require(try await boundedOutcome { await watching.value } != nil)
        #expect(!showedWithoutLine)
        #expect(state.newMessagesStart == missed.id)
        #expect(fixture.unreadCount == 1)
    }

    @Test func `new messages read on another device lose the line`() async throws {
        let fixture = try await Self.make(count: 40, unread: 30)
        let list = try await open(fixture)
        let state = try fixture.state
        try await eventually { state.newMessagesStart == fixture.messages[10].id }
        list.arrive(at: .newMessages(from: fixture.messages[10].id))

        // Read up to the 20th there, and then to the end.
        try await fixture.setUnreadCount(20)
        fixture.container.unreadCountChanged()
        try await eventually { state.newMessagesStart == fixture.messages[20].id }
        #expect(list.takenRequests.last == .showNewMessages(fixture.messages[20].id))
        list.arrive(at: .newMessages(from: fixture.messages[20].id))
        try await fixture.setUnreadCount(0)
        fixture.container.unreadCountChanged()

        #expect(state.newMessagesStart == nil)
        #expect(list.takenRequests.last == .newest)
    }

    /// The refresh looked the unread messages up before they were read.
    @Test func `a refresh under way when the messages are read on another device draws no line`() async throws {
        let fixture = try await Self.make(count: 5, unread: 0)
        _ = try await open(fixture)
        let state = try fixture.state
        try await eventually { fixture.isActive }
        fixture.container.isWindowFocused = false
        // So that only the refresh below runs.
        await state.showNewMessages()
        try await fixture.setUnreadCount(2)
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        await fixture.chat.transcripts.installFetchNotesGate(entered: entered, release: release)
        let refresh = Task { await state.refreshMessages() }
        try #require(try await boundedOutcome { await entered.wait() } != nil)

        try await fixture.setUnreadCount(0)
        fixture.container.unreadCountChanged()
        await release.signal()
        await refresh.value

        #expect(state.newMessagesStart == nil)
    }

    /// The refresh looked the unread messages up before the user left the chat, whose line went with that.
    @Test func `a refresh under way when the user leaves the chat and comes back draws no line for what was read elsewhere`() async throws {
        let fixture = try await Self.make(count: 5, unread: 2)
        _ = try await open(fixture)
        let state = try fixture.state
        try await eventually { state.newMessagesStart != nil }
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        await fixture.chat.transcripts.installFetchNotesGate(entered: entered, release: release)
        let refresh = Task { await state.refreshMessages() }
        try #require(try await boundedOutcome { await entered.wait() } != nil)

        fixture.container.open("carol@example.com", accountID: fixture.chat.accountID)
        #expect(state.newMessagesStart == nil)
        try await fixture.setUnreadCount(0)
        fixture.container.select(fixture.key)
        await release.signal()
        await refresh.value
        await state.showNewMessages()

        #expect(state.newMessagesStart == nil)
    }

    /// The chat counts as read right after, so the line has to be there.
    @Test func `showing the new messages waits for a refresh that is under way`() async throws {
        let fixture = try await Self.make(count: 5, unread: 0)
        _ = try await open(fixture)
        let state = try fixture.state
        try await eventually { fixture.isActive }
        fixture.container.isWindowFocused = false
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        await fixture.chat.transcripts.installFetchNotesGate(entered: entered, release: release)
        let refresh = Task { await state.refreshMessages() }
        try #require(try await boundedOutcome { await entered.wait() } != nil)
        try await fixture.setUnreadCount(2)
        var hasShown = false
        let showing = Task {
            await state.showNewMessages()
            hasShown = true
        }
        await leaveTimeForUnwantedWork()
        #expect(!hasShown)

        await release.signal()
        try #require(try await boundedOutcome { await showing.value } != nil)

        #expect(state.newMessagesStart == fixture.messages[3].id)
        await refresh.value
    }

    @Test func `the line stays while another app is in front, and goes when the user leaves the chat`() async throws {
        let fixture = try await Self.make(count: 3, unread: 1)
        let list = try await open(fixture)
        let state = try fixture.state
        try await eventually { state.newMessagesStart != nil }
        list.arrive(at: .newest)
        try await eventually { fixture.unreadCount == 0 }

        fixture.container.isWindowFocused = false
        fixture.container.isWindowFocused = true
        try await eventually { fixture.isActive }
        #expect(state.newMessagesStart == fixture.messages[2].id)

        fixture.container.open("carol@example.com", accountID: fixture.chat.accountID)
        #expect(state.newMessagesStart == nil)
        fixture.container.select(fixture.key)
        try await eventually { fixture.isActive }
        #expect(state.newMessagesStart == nil)
    }

    @Test func `closing the chat window takes the line away`() async throws {
        let fixture = try await Self.make(count: 3, unread: 1)
        _ = try await open(fixture)
        let state = try fixture.state
        try await eventually { state.newMessagesStart != nil }

        fixture.container.isWindowFocused = false
        fixture.container.isWindowOpen = false

        #expect(state.newMessagesStart == nil)
        await leaveTimeForUnwantedWork()
        #expect(state.newMessagesStart == nil)
    }

    /// A contact's message opens the window behind the one the user is in.
    @Test func `a chat window that opens behind another shows what came while it was closed`() async throws {
        let fixture = try await Self.make(count: 3, unread: 0)
        _ = try await open(fixture)
        let state = try fixture.state
        try await eventually { fixture.isActive }
        fixture.container.isWindowFocused = false
        fixture.container.isWindowOpen = false
        let missed = Self.message(in: fixture.chat, at: 10)
        try await fixture.miss(missed)

        fixture.container.isWindowOpen = true

        try await eventually { state.newMessagesStart == missed.id }
        #expect(state.messages.last?.id == missed.id)
        #expect(!fixture.isActive)
    }

    /// The call's row and its controls are at the newest message.
    @Test(arguments: [true, false])
    func `a call that is placed takes the line away and goes to the newest message, one that is refused does not`(isPlaced: Bool) async throws {
        let fixture = try await Self.make(count: 5, unread: 2)
        let list = try await open(fixture)
        let state = try fixture.state
        try await eventually { state.newMessagesStart != nil }
        fixture.chat.environment.callService.accounts = StrangerCallAccounts()

        await state.placeCall(allowsDirectConnection: isPlaced)

        #expect((state.newMessagesStart == nil) == isPlaced)
        #expect((list.takenRequests.last == .newest) == isPlaced)
    }

    private static func ownMessage(in chat: ChatWindowFixture, at offset: TimeInterval) -> ChatMessage {
        var message = message(in: chat, at: offset)
        message.isOutgoing = true
        return message
    }

    /// Has the phone send a message `offset` seconds into the chat, which reaches this device now.
    private static func answerElsewhere(_ fixture: Fixture, at offset: TimeInterval) async {
        let service = fixture.chat.environment.chatService
        guard let conversation = service.openConversations.first(where: { $0.id == fixture.chat.conversationID }) else { return }
        await service.receiveMessage(ownMessage(in: fixture.chat, at: offset), in: conversation, accountID: fixture.chat.accountID)
    }

    /// In the chat in view, the messages below the line count as read already, so no count changes.
    @Test func `answering on another device takes the line away in the chat in view`() async throws {
        let fixture = try await Self.make(count: 5, unread: 2)
        let list = try await open(fixture)
        let state = try fixture.state
        try await eventually { state.newMessagesStart == fixture.messages[3].id }
        list.arrive(at: .newest)
        try await eventually { fixture.isActive && fixture.unreadCount == 0 }
        await state.showNewMessages()
        try #require(state.newMessagesStart == fixture.messages[3].id)

        await Self.answerElsewhere(fixture, at: 10)
        await state.showNewMessages()

        #expect(state.messages.last?.isOutgoing == true)
        #expect(state.newMessagesStart == nil)
    }

    /// Both called at once, and the phone's call went on.
    @Test func `a call in the chat in view that turns into the user's takes the line away`() async throws {
        let fixture = try await Self.make(count: 5, unread: 2)
        let list = try await open(fixture)
        let state = try fixture.state
        try await eventually { state.newMessagesStart == fixture.messages[3].id }
        list.arrive(at: .newest)
        try await eventually { fixture.isActive && fixture.unreadCount == 0 }
        var call = Self.message(in: fixture.chat, at: 10)
        call.call = CallRecord(callID: "b")
        try await fixture.chat.transcripts.appendMessage(call)
        await state.showNewMessages()
        try #require(state.messages.last?.id == call.id)
        try #require(state.newMessagesStart == fixture.messages[3].id)

        try await fixture.chat.transcripts.appendAmendment(
            TranscriptAmendment(action: .callChanged, targetMessageID: call.id, call: CallRecord(callID: "a"), isOutgoing: true),
            conversationID: fixture.chat.conversationID
        )
        await state.showNewMessages()

        #expect(state.newMessagesStart == nil)
    }

    @Test(arguments: [true, false])
    func `answering on another device takes the line away behind another window, and goes on only from the line`(hasScrolled: Bool) async throws {
        let fixture = try await Self.make(count: 40, unread: 30)
        let list = try await open(fixture)
        let state = try fixture.state
        let start = fixture.messages[10].id
        try await eventually { state.newMessagesStart == start }
        list.arrive(at: .newMessages(from: start))
        if hasScrolled {
            state.scroller.releaseNewMessages()
            list.arrive(at: .reading(id: fixture.messages[5].id, offset: 0))
        }
        fixture.container.isWindowFocused = false

        await Self.answerElsewhere(fixture, at: 100)
        fixture.container.unreadCountChanged()
        await state.showNewMessages()

        #expect(fixture.unreadCount == 0)
        #expect(state.newMessagesStart == nil)
        #expect((list.takenRequests.last == .newest) == !hasScrolled)
    }

    /// As `ducko send` stores one, which reads nothing, and as an archive returns one sent before the new messages.
    @Test(arguments: [(10.0, 2), (1.5, 0)])
    func `the user's own message leaves the line while something above it is unread, and when it belongs above the line`(
        offset: TimeInterval, unread: Int
    ) async throws {
        let fixture = try await Self.make(count: 5, unread: 2)
        _ = try await open(fixture)
        let state = try fixture.state
        try await eventually { state.newMessagesStart == fixture.messages[3].id }
        fixture.container.isWindowFocused = false
        try await fixture.setUnreadCount(unread)
        try await fixture.chat.transcripts.appendMessage(Self.ownMessage(in: fixture.chat, at: offset))

        await state.showNewMessages()

        #expect(state.messages.count(where: \.isOutgoing) == 1)
        #expect(state.newMessagesStart == fixture.messages[3].id)

        // One that the window holds already answers nothing later on.
        try await fixture.setUnreadCount(0)
        await state.showNewMessages()

        #expect(state.newMessagesStart == fixture.messages[3].id)
    }

    @Test func `sending a message takes the line away`() async throws {
        let fixture = try await Self.make(count: 3, unread: 1)
        _ = try await open(fixture)
        let state = try fixture.state
        try await eventually { state.newMessagesStart != nil }

        await state.sendMessage("On my way", replyingTo: nil)
        await state.refreshMessages()

        #expect(state.newMessagesStart == nil)
    }

    /// Some were read on another device, and a refresh that found a later start was under way when the user answered.
    @Test func `no line comes back above a message the user answered`() async throws {
        let fixture = try await Self.make(count: 5, unread: 3)
        _ = try await open(fixture)
        let state = try fixture.state
        try await eventually { state.newMessagesStart == fixture.messages[2].id }
        // So that only the refresh below runs.
        await state.showNewMessages()
        try await fixture.setUnreadCount(1)
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        await fixture.chat.transcripts.installFetchNotesGate(entered: entered, release: release)
        let refresh = Task { await state.refreshMessages() }
        try #require(try await boundedOutcome { await entered.wait() } != nil)

        let sending = Task { await state.sendMessage("On my way", replyingTo: nil) }
        try await eventually { state.newMessagesStart == nil }
        await release.signal()
        await sending.value
        await refresh.value

        #expect(state.newMessagesStart == nil)
        // One that was missed before the answer, but shows only now, gets its line, as does a later one.
        let missed = Self.message(in: fixture.chat, at: 3.5)
        try await fixture.chat.transcripts.appendMessage(missed)
        try await fixture.setUnreadCount(2)
        await state.showNewMessages()
        #expect(state.newMessagesStart == missed.id)
        let next = Self.message(in: fixture.chat, at: 1_000_000_000)
        try await fixture.chat.transcripts.appendMessage(next)
        try await fixture.setUnreadCount(1)
        await state.showNewMessages()
        #expect(state.newMessagesStart == next.id)
    }
}

/// What the chat window does while an account catches up on what it missed.
@MainActor
struct ChatCatchUpTests {
    /// A chat with bob, whose account is connected to a server that holds back its archive's answer.
    @MainActor
    private struct Fixture {
        let chat: ChatWindowFixture
        let container: ChatContainerState
        let transport: MockTransport

        var chatService: ChatService {
            chat.environment.chatService
        }

        func state(of jid: String = ChatWindowFixture.jidString) throws -> ChatWindowState {
            try #require(container.state(for: ConversationKey(accountID: chat.accountID, jid: jid)))
        }

        /// Answers the archive's query number `index` with a message from bob, on its last page when `isComplete`.
        func answerArchive(_ index: Int, isComplete: Bool) async throws {
            try await eventually { await archiveQueries.count > index }
            let query = await archiveQueries[index]
            let (id, queryID) = try (#require(extractIQID(from: query)), #require(extractQueryID(from: query)))
            let stamp = Date().addingTimeInterval(60 + Double(index)).formatted(.iso8601)
            await transport.simulateReceive(
                "<message><result xmlns='urn:xmpp:mam:2' queryid='\(queryID)' id='A\(index)'><forwarded xmlns='urn:xmpp:forward:0'>"
                    + "<delay xmlns='urn:xmpp:delay' stamp='\(stamp)'/><message from='\(ChatWindowFixture.jidString)/phone' to='alice@example.com' "
                    + "type='chat' id='m\(index)'><body>missed \(index)</body></message></forwarded></result></message>"
            )
            await transport.simulateReceive(
                "<iq type='result' id='\(id)'><fin xmlns='urn:xmpp:mam:2'\(isComplete ? " complete='true'" : "")>"
                    + "<set xmlns='http://jabber.org/protocol/rsm'><last>A\(index)</last></set></fin></iq>"
            )
        }

        private var archiveQueries: [String] {
            get async { await transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }.filter { $0.contains("urn:xmpp:mam:2") } }
        }

        func close() async {
            await chat.environment.accountService.disconnect(accountID: chat.accountID)
        }
    }

    private static func make() async throws -> Fixture {
        let transport = MockTransport()
        await transport.autoReply { stanza in
            guard stanza.hasPrefix("<iq"), let id = extractIQID(from: stanza) else { return nil }
            if stanza.contains("disco#info") {
                return "<iq type='result' id='\(id)'><query xmlns='http://jabber.org/protocol/disco#info'><feature var='urn:xmpp:mam:2'/></query></iq>"
            }
            // The roster's answer starts catch-up.
            return stanza.contains("jabber:iq:roster") ? "<iq type='result' id='\(id)'><query xmlns='jabber:iq:roster' ver='empty'/></iq>" : nil
        }
        let chat = try await ChatWindowFixture.make(
            clientFactory: MockXMPPClientFactory(
                transport: transport, modules: [ServiceDiscoveryModule(), PresenceModule(), RosterModule(), MAMModule(), ChatModule()]
            ),
            requireTLS: false, loads: false
        )
        // So that catch-up reads on from there.
        try await chat.store.updateConversation(chat.conversationID) { $0.lastMessageDate = Date() }
        let accountService = chat.environment.accountService
        let connection = Task { try await accountService.connect(accountID: chat.accountID, password: "secret") }
        await signInWithoutTLS(on: transport)
        try await connection.value
        try await awaitConnected(chat.accountID, on: accountService)
        let container = ChatContainerState(environment: chat.environment, defaults: chat.preferences.defaults)
        container.isWindowOpen = true
        container.isWindowFocused = true
        return Fixture(chat: chat, container: container, transport: transport)
    }

    @Test func `a chat in view shows what it missed when catch-up ends, from the line on, and is read only after that`() async throws {
        let fixture = try await Self.make()
        fixture.container.open(ChatWindowFixture.jidString, accountID: fixture.chat.accountID)
        let state = try fixture.state()
        let list = StandInTranscriptList(attachedTo: state.scroller)
        try await eventually { state.conversation != nil && !state.isLoading }
        try await fixture.answerArchive(0, isComplete: false)
        try await eventually { await fixture.chat.transcripts.messages.count == 1 }

        // What a correction or another focus would do meanwhile.
        await state.refreshMessages()
        await leaveTimeForUnwantedWork()
        #expect(state.messages.isEmpty)
        #expect(state.newMessagesStart == nil)
        #expect(fixture.chatService.activeConversationID == nil)
        try await fixture.answerArchive(1, isComplete: true)

        try await eventually { state.newMessagesStart != nil }
        #expect(state.messages.map(\.body) == ["missed 0", "missed 1"])
        #expect(state.newMessagesStart == state.messages.first?.id)
        await leaveTimeForUnwantedWork()
        #expect(fixture.chatService.activeConversationID == nil)
        #expect(try await fixture.chat.store.fetchConversations(for: fixture.chat.accountID).first?.unreadCount == 2)

        list.arrive(at: .newest)
        try await eventually { fixture.chatService.activeConversationID == fixture.chat.conversationID }
        try await eventually { try await fixture.chat.store.fetchConversations(for: fixture.chat.accountID).first?.unreadCount == 0 }
        await fixture.close()
    }

    /// The new messages were looked up while the missed ones still waited, and catch-up ended before that was through.
    @Test func `a catch-up that ends while the new messages are looked up still gets its line before the chat is read`() async throws {
        let fixture = try await Self.make()
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        fixture.container.open(ChatWindowFixture.jidString, accountID: fixture.chat.accountID)
        let state = try fixture.state()
        _ = StandInTranscriptList(attachedTo: state.scroller)
        try await eventually { state.conversation != nil && !state.isLoading }
        fixture.container.isWindowFocused = false
        // So that only the look-up below runs.
        await leaveTimeForUnwantedWork()
        await fixture.chat.transcripts.installFetchNotesGate(entered: entered, release: release)
        fixture.container.isWindowFocused = true
        try #require(try await boundedOutcome { await entered.wait() } != nil)

        try await fixture.answerArchive(0, isComplete: true)
        let conversation = try #require(state.conversation)
        try await eventually { !fixture.chatService.isCatchingUp(on: conversation) }
        await release.signal()

        try await eventually { state.newMessagesStart != nil }
        await leaveTimeForUnwantedWork()
        #expect(fixture.chatService.activeConversationID == nil)
        await fixture.close()
    }

    /// Its messages would be read behind the other tab.
    @Test func `the chat shown before is no longer the active one while the tab that took over waits for catch-up`() async throws {
        let fixture = try await Self.make()
        fixture.container.open(ChatWindowFixture.jidString, accountID: fixture.chat.accountID)
        let before = try fixture.state()
        try await eventually { before.conversation != nil && !before.isLoading }
        // As after a reconnect, which leaves the chat in view active.
        await fixture.chatService.selectConversation(fixture.chat.conversationID, accountID: fixture.chat.accountID)

        fixture.container.open("carol@example.com", accountID: fixture.chat.accountID)
        let opened = try fixture.state(of: "carol@example.com")
        try await eventually { opened.conversation != nil && !opened.isLoading }
        fixture.container.select(ConversationKey(accountID: fixture.chat.accountID, jid: ChatWindowFixture.jidString))
        await fixture.chatService.selectConversation(fixture.chat.conversationID, accountID: fixture.chat.accountID)
        // Loaded already this time, so only catch-up is waited for.
        fixture.container.select(ConversationKey(accountID: fixture.chat.accountID, jid: "carol@example.com"))

        try await eventually { fixture.chatService.activeConversationID == nil }
        try await fixture.answerArchive(0, isComplete: true)
        try await eventually { fixture.chatService.activeConversationID == opened.conversation?.id }
        await fixture.close()
    }
}
