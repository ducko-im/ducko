import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCore

private struct ClearingError: Error {}

/// A file sent directly whose transfer failed is sent again in its own row: its stored failure is cleared, and the new
/// attempt, under an offer of its own, stores its own outcome after that.
@MainActor
struct FileTransferServiceRetryTests {
    @MainActor
    private struct Fixture {
        let environment: AppEnvironment
        let transcripts: MockTranscriptStore
        let conversation: Conversation
        let message: ChatMessage
        let accountID: UUID

        var service: FileTransferService {
            environment.fileTransferService
        }
    }

    private static func fixture(fileURL: URL) async throws -> Fixture {
        let store = MockPersistenceStore()
        let transcripts = MockTranscriptStore()
        let environment = AppEnvironment(store: store, transcripts: transcripts, credentialStore: NullCredentialStore())
        let accountID = UUID()
        let conversation = try Conversation(
            id: UUID(), accountID: accountID, jid: #require(BareJID.parse("bob@example.com")), type: .chat,
            isMuted: false, unreadCount: 0, createdAt: Date()
        )
        await store.addConversation(conversation)
        let message = ChatMessage(
            id: UUID(), conversationID: conversation.id, fromJID: "bob@example.com", body: "", timestamp: Date(),
            isOutgoing: true, isDelivered: false, isEdited: false, type: "chat", errorText: "The contact declined the transfer",
            attachments: [.locallySaved(id: UUID(), fileURL: fileURL)]
        )
        await transcripts.addMessage(message)
        environment.fileTransferService.registerTransferForTesting(FileTransferService.ActiveTransfer(
            id: message.id, accountID: accountID, fileName: "notes.txt", fileSize: 5, state: .failed("The contact declined the transfer"),
            method: .jingle, direction: .outgoing, offerID: "first-offer"
        ))
        return Fixture(environment: environment, transcripts: transcripts, conversation: conversation, message: message, accountID: accountID)
    }

    private static func withFile(_ body: (URL) async throws -> Void) async throws {
        try await withTemporaryDirectory { directory in
            let fileURL = directory.appendingPathComponent("notes.txt")
            try "hello".write(to: fileURL, atomically: true, encoding: .utf8)
            try await body(fileURL)
        }
    }

    @Test func `a retry clears the stored failure first and runs under an offer of its own`() async throws {
        try await Self.withFile { fileURL in
            let fixture = try await Self.fixture(fileURL: fileURL)

            fixture.service.retryDirectTransfer(messageID: fixture.message.id, fileURL: fileURL, in: fixture.conversation, accountID: fixture.accountID)

            let row = try #require(fixture.service.activeTransfers.first { $0.id == fixture.message.id })
            #expect(row.offerID != nil && row.offerID != "first-offer")
            #expect(fixture.service.activeTransfers.count(where: { $0.id == fixture.message.id }) == 1)
            #expect(fixture.service.isTransferRunning(id: fixture.message.id))
            try await eventually { !fixture.service.isTransferRunning(id: fixture.message.id) }
            let errors = await fixture.transcripts.amendments.map(\.amendment).filter { $0.action == .error }.map(\.errorText)
            #expect(errors.first == .some(nil))
        }
    }

    /// Without a connection, the attempt ends at once as having stopped offline, and that outcome lands after the
    /// clearing.
    @Test func `a retry with no connection stores the offline outcome after the cleared failure`() async throws {
        try await Self.withFile { fileURL in
            let fixture = try await Self.fixture(fileURL: fileURL)

            fixture.service.retryDirectTransfer(messageID: fixture.message.id, fileURL: fileURL, in: fixture.conversation, accountID: fixture.accountID)
            try await eventually { !fixture.service.isTransferRunning(id: fixture.message.id) }
            try await eventually { await fixture.transcripts.amendments.count >= 2 }

            let errors = await fixture.transcripts.amendments.map(\.amendment).filter { $0.action == .error }.map(\.errorText)
            #expect(errors == [nil, FileTransferService.LocalEnd.wentOffline.text])
        }
    }

    @Test func `two retries in a row start one attempt`() async throws {
        try await Self.withFile { fileURL in
            let fixture = try await Self.fixture(fileURL: fileURL)

            fixture.service.retryDirectTransfer(messageID: fixture.message.id, fileURL: fileURL, in: fixture.conversation, accountID: fixture.accountID)
            let offerID = fixture.service.activeTransfers.first { $0.id == fixture.message.id }?.offerID
            fixture.service.retryDirectTransfer(messageID: fixture.message.id, fileURL: fileURL, in: fixture.conversation, accountID: fixture.accountID)

            #expect(fixture.service.activeTransfers.first { $0.id == fixture.message.id }?.offerID == offerID)
            try await eventually { !fixture.service.isTransferRunning(id: fixture.message.id) }
            try await eventually { await fixture.transcripts.amendments.count >= 2 }
            let clearings = await fixture.transcripts.amendments.filter { $0.amendment.action == .error && $0.amendment.errorText == nil }
            #expect(clearings.count == 1)
        }
    }

    @Test func `a stop during the clearing write stores the stop after it`() async throws {
        try await Self.withFile { fileURL in
            let fixture = try await Self.fixture(fileURL: fileURL)

            fixture.service.retryDirectTransfer(messageID: fixture.message.id, fileURL: fileURL, in: fixture.conversation, accountID: fixture.accountID)
            #expect(await fixture.service.cancelTransfer(id: fixture.message.id))
            try await eventually { !fixture.service.isTransferRunning(id: fixture.message.id) }
            try await eventually { await fixture.transcripts.amendments.count >= 2 }

            let errors = await fixture.transcripts.amendments.map(\.amendment).filter { $0.action == .error }.map(\.errorText)
            #expect(errors.last == FileTransferService.LocalEnd.canceled.text)
            #expect(errors.contains { $0 == nil })
        }
    }

    /// Once delivered, the file would still read as failed, so it is not sent.
    @Test func `a retry whose clearing write fails keeps the row failed and sends nothing`() async throws {
        try await Self.withFile { fileURL in
            let fixture = try await Self.fixture(fileURL: fileURL)
            let release = AsyncSemaphore()
            await fixture.transcripts.installFailingAmendmentGate(entered: AsyncSemaphore(), release: release, error: ClearingError())
            await release.signal()

            fixture.service.retryDirectTransfer(messageID: fixture.message.id, fileURL: fileURL, in: fixture.conversation, accountID: fixture.accountID)
            try await eventually { !fixture.service.isTransferRunning(id: fixture.message.id) }

            #expect(fixture.service.failureText(ofTransfer: fixture.message.id) == FileTransferService.failureDetail(of: ClearingError()))
            #expect(await fixture.transcripts.amendments.isEmpty)
        }
    }

    @Test func `a stop during a failing clearing write keeps the stop as the row's and the stored outcome`() async throws {
        try await Self.withFile { fileURL in
            let fixture = try await Self.fixture(fileURL: fileURL)
            let entered = AsyncSemaphore()
            let release = AsyncSemaphore()
            await fixture.transcripts.installFailingAmendmentGate(entered: entered, release: release, error: ClearingError())

            fixture.service.retryDirectTransfer(messageID: fixture.message.id, fileURL: fileURL, in: fixture.conversation, accountID: fixture.accountID)
            await entered.wait()
            #expect(await fixture.service.cancelTransfer(id: fixture.message.id))
            try await eventually { await !fixture.transcripts.amendments.isEmpty }
            await release.signal()
            try await eventually { !fixture.service.isTransferRunning(id: fixture.message.id) }

            let canceled = FileTransferService.LocalEnd.canceled.text
            #expect(fixture.service.failureText(ofTransfer: fixture.message.id) == canceled)
            let errors = await fixture.transcripts.amendments.map(\.amendment).filter { $0.action == .error }.map(\.errorText)
            #expect(errors.last == canceled)
            #expect(!errors.contains { $0 == nil })
        }
    }
}
