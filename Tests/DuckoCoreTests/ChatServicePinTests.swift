import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

@MainActor
struct ChatServicePinTests {
    private let store = MockPersistenceStore()
    private let service: ChatService
    private let accountA = UUID()
    private let accountB = UUID()

    init() {
        self.service = ChatService(store: store, transcripts: MockTranscriptStore(), filterPipeline: MessageFilterPipeline())
    }

    private func conversation(
        _ jid: String, accountID: UUID, type: Conversation.ConversationType = .chat, pinPosition: Int? = nil, isListed: Bool = true
    ) async throws -> Conversation {
        let conversation = try Conversation(
            id: UUID(), accountID: accountID, jid: #require(BareJID.parse(jid)), type: type,
            pinPosition: pinPosition, isMuted: false, unreadCount: 0, isListed: isListed, createdAt: Date()
        )
        await store.addConversation(conversation)
        return conversation
    }

    private func pinnedIDs() async throws -> [UUID] {
        try await service.pinnedConversations().map(\.id)
    }

    // MARK: - setPinned / setMuted

    @Test func `a new pin goes below every account's pins, loaded or not`() async throws {
        _ = try await conversation("a1@example.com", accountID: accountA, pinPosition: 0)
        _ = try await conversation("a2@example.com", accountID: accountA, pinPosition: 1)
        let chat = try await conversation("b@example.com", accountID: accountB)

        try await service.setPinned(true, conversationID: chat.id, accountID: accountB)

        #expect(await store.conversations.first { $0.id == chat.id }?.pinPosition == 2)
        #expect(service.openConversations.first { $0.id == chat.id }?.isPinned == true)
    }

    @Test func `pinning again keeps the place, and unpinning clears it`() async throws {
        _ = try await conversation("first@example.com", accountID: accountA, pinPosition: 0)
        let chat = try await conversation("b@example.com", accountID: accountA, pinPosition: 4)

        try await service.setPinned(true, conversationID: chat.id, accountID: accountA)
        #expect(await store.conversations.first { $0.id == chat.id }?.pinPosition == 4)

        try await service.setPinned(false, conversationID: chat.id, accountID: accountA)
        #expect(await store.conversations.first { $0.id == chat.id }?.pinPosition == nil)
    }

    @Test func `setMuted sets and clears`() async throws {
        let chat = try await conversation("b@example.com", accountID: accountA)

        try await service.setMuted(true, conversationID: chat.id, accountID: accountA)
        #expect(service.isMuted(jidString: "b@example.com", accountID: accountA))

        try await service.setMuted(false, conversationID: chat.id, accountID: accountA)
        #expect(!service.isMuted(jidString: "b@example.com", accountID: accountA))
    }

    // MARK: - reorderPinned

    private struct ThreePins {
        let a: UUID
        let room: UUID
        let b: UUID
    }

    /// Pins A, an unlisted room R and another account's B, in that order.
    private func pinThree() async throws -> ThreePins {
        let a = try await conversation("a@example.com", accountID: accountA)
        let room = try await conversation("room@conference.example.com", accountID: accountA, type: .groupchat, isListed: false)
        let b = try await conversation("b@example.com", accountID: accountB)
        try await service.setPinned(true, conversationID: a.id, accountID: accountA)
        try await service.setPinned(true, conversationID: room.id, accountID: accountA)
        try await service.setPinned(true, conversationID: b.id, accountID: accountB)
        return ThreePins(a: a.id, room: room.id, b: b.id)
    }

    @Test func `a reorder moves only the pins it names, around the ones it does not show`() async throws {
        let pins = try await pinThree()
        #expect(try await pinnedIDs() == [pins.a, pins.room, pins.b])

        try await service.reorderPinned(visibleOrder: [pins.b, pins.a])

        #expect(try await pinnedIDs() == [pins.b, pins.room, pins.a])
    }

    @Test func `a reorder that keeps the order writes nothing, not even to close gaps`() async throws {
        let a = try await conversation("a@example.com", accountID: accountA, pinPosition: 0)
        let b = try await conversation("b@example.com", accountID: accountA, pinPosition: 5)
        let c = try await conversation("c@example.com", accountID: accountB, pinPosition: 9)

        try await service.reorderPinned(visibleOrder: [a.id, b.id, c.id])

        #expect(await store.conversations.map(\.pinPosition) == [0, 5, 9])
    }

    @Test func `a chat unpinned while a reorder writes stays unpinned, and the account shows the new order`() async throws {
        let a = try await conversation("a@example.com", accountID: accountA, pinPosition: 0)
        let b = try await conversation("b@example.com", accountID: accountA, pinPosition: 1)
        let c = try await conversation("c@example.com", accountID: accountA, pinPosition: 2)
        try await service.loadConversations(for: accountA)
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await store.installConversationWriteGate(entered: entered, release: release)

        // The reorder writes c first, which the gate holds.
        let reordering = Task { try await service.reorderPinned(visibleOrder: [c.id, a.id, b.id]) }
        let held = try await boundedOutcome { await entered.wait() }
        try #require(held != nil)
        try await service.setPinned(false, conversationID: a.id, accountID: accountA)
        await release.signal()
        try await reordering.value

        #expect(try await pinnedIDs() == [c.id, b.id])
        let shown = service.openConversations.compactMap { conversation in conversation.pinSlot.map { (conversation.id, $0) } }
        #expect(shown.sorted { $0.1 < $1.1 }.map(\.0) == [c.id, b.id])
    }

    @Test func `a reorder ignores ids that are not pinned or repeat`() async throws {
        let pins = try await pinThree()
        let unpinned = try await conversation("x@example.com", accountID: accountA)

        try await service.reorderPinned(visibleOrder: [pins.b, unpinned.id, pins.a, pins.b])

        #expect(try await pinnedIDs() == [pins.b, pins.room, pins.a])
    }

    @Test func `a room removed from the list keeps its pin's place for when it is listed again`() async throws {
        let pins = try await pinThree()
        let roomJID = try #require(BareJID.parse("room@conference.example.com"))
        try await service.loadConversations(for: accountA)

        try await service.reorderPinned(visibleOrder: [pins.b, pins.a])
        try await service.setRoomListed(true, jid: roomJID, accountID: accountA)

        #expect(try await pinnedIDs() == [pins.b, pins.room, pins.a])
        let listed = service.openConversations.first { $0.id == pins.room }
        #expect(listed?.isListed == true)
        #expect(listed?.isPinned == true)
    }

    // MARK: - openDirectConversation

    @Test func `the direct chat with a contact is never a room at the same address`() async throws {
        let room = try await conversation("bob@example.com", accountID: accountA, type: .groupchat, pinPosition: 0)

        let chat = try await service.openDirectConversation(jidString: "bob@example.com", accountID: accountA)
        try await service.setPinned(true, conversationID: chat.id, accountID: accountA)

        #expect(chat.id != room.id)
        #expect(chat.isDirectChat)
        #expect(try await pinnedIDs() == [room.id, chat.id])
        #expect(try await service.openDirectConversation(jidString: "bob@example.com", accountID: accountA).id == chat.id)
    }

    // MARK: - Mute while a message is stored

    @Test func `a mute that completes while a message is stored keeps that message quiet`() async throws {
        let chat = try await conversation("b@example.com", accountID: accountA)
        try await service.loadConversations(for: accountA)
        var notifiedMuted: Bool?
        service.onIncomingMessage = { _, conversation in notifiedMuted = conversation.isMuted }
        let message = ChatMessage(
            id: UUID(), conversationID: chat.id, fromJID: "b@example.com", body: "Hi", timestamp: Date(),
            isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
        )
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await store.installConversationWriteGate(entered: entered, release: release)

        let storing = Task { await service.persistAndNotify(message, in: chat, accountID: accountA) }
        let held = try await boundedOutcome { await entered.wait() }
        try #require(held != nil)
        try await service.setMuted(true, conversationID: chat.id, accountID: accountA)
        await release.signal()
        await storing.value

        #expect(notifiedMuted == true)
    }
}
