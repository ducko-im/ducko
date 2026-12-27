import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// A device whose calls are kept in the chats of a real `ChatService`, over transcript files in `folder`. Another one with
/// the same `store` and `folder` is another process on the same Mac.
@MainActor
final class CallRecordHarness {
    static let accountID = UUID()
    static let bob = "bob@example.com/phone"
    static let alice = "alice@example.com"

    let device: CallDevice
    let chat: ChatService
    let store: MockPersistenceStore
    let transcripts: FileTranscriptStore
    let recorder: CallRecorder
    private let accounts: AccountService
    /// The bodies of the messages that drew attention.
    private(set) var announced: [String] = []

    init(
        in folder: URL, store: MockPersistenceStore = MockPersistenceStore(), hasEngine: Bool = true, clock: ManualClock = ManualClock(isHeld: true),
        accountCreatedAt: Date = CallDevice.startDate - 86400
    ) async throws {
        self.store = store
        self.transcripts = FileTranscriptStore(baseDirectory: folder)
        if try await store.fetchAccounts().isEmpty {
            try await store.addAccount(Account(
                id: Self.accountID, jid: #require(BareJID.parse(Self.alice)), isEnabled: true, connectOnLaunch: false, createdAt: accountCreatedAt
            ))
        }
        self.accounts = makeAccountService(store: store)
        try await accounts.loadAccounts()
        self.chat = ChatService(store: store, transcripts: transcripts, filterPipeline: MessageFilterPipeline())
        chat.setAccountService(accounts)
        self.device = try CallDevice("\(Self.alice)/mac", accountID: Self.accountID, hasEngine: hasEngine, clock: clock)
        self.recorder = CallRecorder(calls: device.service, chat: chat)
        let noting = device.service.onCallChanged
        recorder.wire()
        let recording = device.service.onCallChanged
        device.service.onCallChanged = { call, change in
            noting?(call, change)
            recording?(call, change)
        }
        chat.onIncomingMessage = { [weak self] message, _ in self?.announced.append(message.body) }
    }

    // MARK: - What a Test Looks at

    /// Waits until everything known of the calls is stored. On a host without an engine, that has to be due by now.
    func finishWriting() async {
        await device.settle()
        await recorder.finishWriting(accountID: Self.accountID)
    }

    var conversation: Conversation? {
        get async {
            await (try? store.fetchConversations(for: Self.accountID))?.first { $0.jid.description == "bob@example.com" }
        }
    }

    /// The messages of the chat with bob, oldest first, as another start of the app reads them.
    func rows() async throws -> [ChatMessage] {
        guard let id = await conversation?.id else { return [] }
        return try await transcripts.fetchMessages(for: id, before: nil, limit: 100).reversed()
    }

    /// The one message that stands for a call.
    func callRow(sourceLocation: SourceLocation = #_sourceLocation) async throws -> ChatMessage {
        let calls = try await rows().filter { $0.call != nil }
        try #require(calls.count == 1, sourceLocation: sourceLocation)
        return calls[0]
    }

    func outcome(sourceLocation: SourceLocation = #_sourceLocation) async throws -> CallOutcome? {
        try await callRow(sourceLocation: sourceLocation).call?.outcome
    }

    var unreadCount: Int? {
        get async { await conversation?.unreadCount }
    }

    // MARK: - What Happens

    /// Has bob write a message now, and returns its id.
    @discardableResult
    func receiveText(_ body: String) async throws -> UUID {
        let bob = try #require(BareJID.parse("bob@example.com"))
        let conversation = try await chat.findOrCreateDirectConversation(for: bob, accountID: Self.accountID)
        let message = ChatMessage(
            id: UUID(), conversationID: conversation.id, stanzaID: UUID().uuidString, fromJID: bob.description, body: body, timestamp: device.date,
            isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
        )
        await chat.receiveMessage(message, in: conversation, accountID: Self.accountID)
        announced.removeAll { $0 == body }
        return message.id
    }

    /// Looks at the chat with bob and leaves it again.
    func readChat() async throws {
        await chat.selectConversation(conversation?.id, accountID: Self.accountID)
        await chat.finishQueuedOperations()
        await chat.selectConversation(nil)
    }

    /// Ends the catch-up of a session with `archived`, oldest first.
    func catchUp(with archived: [ArchivedMessage], coverage: CallService.ArchiveCoverage = .complete) async {
        await recorder.settleCatchUp(archived, coverage: coverage, accountID: Self.accountID)
        await device.settle()
    }

    func fromBob(_ action: CallMessage.Action, _ callID: String = "in", age: Duration) -> ArchivedMessage {
        device.archived(action, callID, from: Self.bob, to: Self.alice, age: age)
    }

    func fromPhone(_ action: CallMessage.Action, _ callID: String = "in", age: Duration) -> ArchivedMessage {
        device.archived(action, callID, from: "\(Self.alice)/phone", to: "bob@example.com", age: age)
    }
}
