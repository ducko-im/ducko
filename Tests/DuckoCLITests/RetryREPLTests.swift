import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCLI

/// `/retry` sends again a file this account sent directly in a one-to-one chat once its failure is stored.
@MainActor
struct RetryREPLTests {
    private let store = MockPersistenceStore()
    private let transcripts = MockTranscriptStore()
    private let context: REPLContext

    init() throws {
        let environment = AppEnvironment(store: store, transcripts: transcripts, credentialStore: NullCredentialStore())
        self.context = try REPLContext(formatter: JSONFormatter(), environment: environment, accountID: UUID(), accountJID: #require(BareJID.parse("alice@example.com")))
    }

    private func chat(with jid: String, type: Conversation.ConversationType = .chat) async throws -> Conversation {
        let conversation = try Conversation(
            id: UUID(), accountID: context.accountID, jid: #require(BareJID.parse(jid)), type: type, isMuted: false, unreadCount: 0, createdAt: Date()
        )
        await store.addConversation(conversation)
        return conversation
    }

    /// A file sent directly in `conversation`, whose failure is stored unless `failed` is false.
    @discardableResult
    private func send(
        _ fileName: String, in conversation: Conversation, at offset: TimeInterval, failed: Bool = true, folder: String = "/tmp"
    ) async throws -> ChatMessage {
        let message = ChatMessage(
            id: UUID(), conversationID: conversation.id, fromJID: "alice@example.com", body: "",
            timestamp: Date(timeIntervalSince1970: 1_700_000_000 + offset), isOutgoing: true, isDelivered: false,
            isEdited: false, type: conversation.type.rawValue, errorText: failed ? "Bob declined the file." : nil,
            attachments: [.locallySaved(id: UUID(), fileURL: URL(filePath: "\(folder)/\(fileName)"))]
        )
        try await transcripts.appendMessages([message])
        return message
    }

    private func retry(_ arguments: String = "") async throws -> [String: String] {
        let line = await retryREPLLine(arguments, context: context)
        return try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: String])
    }

    private var retriedIDs: [UUID] {
        context.environment.fileTransferService.activeTransfers.map(\.id)
    }

    @Test func `a bare retry sends the newest failed file again`() async throws {
        let bob = try await chat(with: "bob@example.com")
        let carol = try await chat(with: "carol@example.com")
        try await send("a.txt", in: bob, at: 0)
        let newest = try await send("b.txt", in: bob, at: 2)
        try await send("c.txt", in: carol, at: 1)

        let record = try await retry()

        #expect(record["action"] == "retry_transfer")
        #expect(record["file_name"] == "b.txt")
        #expect(record["jid"] == "bob@example.com")
        #expect(retriedIDs == [newest.id])
        let offerID = try #require(record["offer_id"])
        #expect(context.environment.fileTransferService.activeTransfers.first?.offerID == offerID)
    }

    /// The transcript keeps a second's messages in the order they were written, the later one being the newer.
    @Test func `of two files failed within a second, a bare retry takes the one written later`() async throws {
        let bob = try await chat(with: "bob@example.com")
        try await send("a.txt", in: bob, at: 1)
        let later = try await send("b.txt", in: bob, at: 1)

        let record = try await retry()

        #expect(record["file_name"] == "b.txt")
        #expect(retriedIDs == [later.id])
    }

    @Test(arguments: [(argument: "bob@example.com", fileName: "a.txt"), (argument: "c.txt", fileName: "c.txt")])
    func `an argument takes the file whose contact or name it is`(argument: String, fileName: String) async throws {
        let bob = try await chat(with: "bob@example.com")
        let carol = try await chat(with: "carol@example.com")
        let toBob = try await send("a.txt", in: bob, at: 0)
        try await send("b.txt", in: carol, at: 1)
        let toCarol = try await send("c.txt", in: carol, at: 2)

        let record = try await retry(argument)

        #expect(record["file_name"] == fileName)
        #expect(retriedIDs == [fileName == "a.txt" ? toBob.id : toCarol.id])
    }

    @Test func `two different files matching the argument are named and neither is sent`() async throws {
        let bob = try await chat(with: "bob@example.com")
        try await send("a.txt", in: bob, at: 0)
        try await send("b.txt", in: bob, at: 1)

        let record = try await retry("bob@example.com")

        #expect(record == ["type": "error", "message": "Several failed files match. Name one of them: b.txt (bob@example.com), a.txt (bob@example.com)"])
        #expect(retriedIDs.isEmpty)
    }

    /// Their names would read the same, so naming them would leave nothing to choose between.
    @Test func `the same file failed twice to one contact is sent again from its newest attempt`() async throws {
        let bob = try await chat(with: "bob@example.com")
        try await send("a.txt", in: bob, at: 0)
        let newest = try await send("a.txt", in: bob, at: 1)

        let record = try await retry("a.txt")

        #expect(record["file_name"] == "a.txt")
        #expect(retriedIDs == [newest.id])
    }

    /// Each pasted image is saved under one name in a folder of its own, so two failed files to one contact can share a
    /// name and differ in path.
    @Test func `the same file name failed twice to one contact from two folders is sent again from its newest attempt`() async throws {
        let bob = try await chat(with: "bob@example.com")
        try await send("a.txt", in: bob, at: 0, folder: "/tmp/first")
        let newest = try await send("a.txt", in: bob, at: 1, folder: "/tmp/second")

        let record = try await retry("a.txt")

        #expect(record["file_name"] == "a.txt")
        #expect(retriedIDs == [newest.id])
    }

    @Test func `the same file failed to two contacts is named for each and neither is sent`() async throws {
        let bob = try await chat(with: "bob@example.com")
        let carol = try await chat(with: "carol@example.com")
        try await send("a.txt", in: bob, at: 0)
        try await send("a.txt", in: carol, at: 1)

        let record = try await retry("a.txt")

        #expect(record == ["type": "error", "message": "Several failed files match. Name one of them: a.txt (carol@example.com), a.txt (bob@example.com)"])
        #expect(retriedIDs.isEmpty)
    }

    /// A newer file in a room, and a newer file to bob whose failure is not stored, are skipped for an older failure.
    @Test func `a file in a room or without a stored failure is no candidate`() async throws {
        let bob = try await chat(with: "bob@example.com")
        let room = try await chat(with: "room@conference.example.com", type: .groupchat)
        let failed = try await send("a.txt", in: bob, at: 0)
        try await send("b.txt", in: bob, at: 1, failed: false)
        try await send("c.txt", in: room, at: 2)

        let record = try await retry()

        #expect(record["file_name"] == "a.txt")
        #expect(retriedIDs == [failed.id])
        #expect(try await retry("c.txt") == ["type": "error", "message": "No failed direct file transfer to retry."])
    }
}
