import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// An upload's row, from the moment its file is picked: it waits its turn, can be stopped, retried and removed, and its
/// message goes to the conversation it was picked in.
@MainActor
struct FileTransferServiceUploadTests {
    private static let contact = BareJID(localPart: "contact", domainPart: "example.com")!

    private static func conversation(accountID: UUID, encryptionEnabled: Bool = false, plaintextRequest: PlaintextRequest? = nil) -> Conversation {
        Conversation(
            id: UUID(), accountID: accountID, jid: contact, type: .chat, isMuted: false, unreadCount: 0,
            encryptionEnabled: encryptionEnabled, plaintextRequest: plaintextRequest, createdAt: Date()
        )
    }

    private static func withFile(_ body: (URL) async throws -> Void) async throws {
        try await withTemporaryDirectory { directory in
            let fileURL = directory.appendingPathComponent("photo.png")
            try Data("png".utf8).write(to: fileURL)
            try await body(fileURL)
        }
    }

    private static func state(of id: UUID, in service: FileTransferService) -> FileTransferService.TransferState? {
        service.activeTransfers.first { $0.id == id }?.state
    }

    private static func failure(of id: UUID, in service: FileTransferService) -> String? {
        guard case let .failed(reason) = state(of: id, in: service) else { return nil }
        return reason
    }

    @Test func `a queued file gets a waiting row that carries what its bubble shows`() async throws {
        let service = FileTransferService()
        let accountID = UUID()
        let conversation = Self.conversation(accountID: accountID)
        try await Self.withFile { fileURL in
            let before = Date()
            let id = try service.queueUpload(url: fileURL, in: conversation, accountID: accountID)

            let row = try #require(service.activeTransfers.first { $0.id == id })
            guard case .requestingSlot = row.state else {
                Issue.record("Expected a waiting row, got \(row.state)")
                return
            }
            #expect(row.isUpload)
            #expect(row.conversationID == conversation.id)
            #expect(row.fileURL == fileURL)
            #expect(row.mimeType == "image/png")
            #expect(row.startedAt >= before)
            #expect(!service.isTransferRunning(id: id))
        }
    }

    @Test func `a folder is refused before it gets a row`() {
        let service = FileTransferService()
        let accountID = UUID()

        #expect(throws: FileTransferService.FileTransferError.self) {
            try service.queueUpload(url: FileManager.default.temporaryDirectory, in: Self.conversation(accountID: accountID), accountID: accountID)
        }
        #expect(service.activeTransfers.isEmpty)
    }

    @Test func `a queued upload that is stopped reads so, and no longer runs`() async throws {
        let service = FileTransferService()
        let accountID = UUID()
        try await Self.withFile { fileURL in
            let id = try service.queueUpload(url: fileURL, in: Self.conversation(accountID: accountID), accountID: accountID)

            #expect(await service.cancelTransfer(id: id))

            #expect(Self.failure(of: id, in: service) == FileTransferService.stoppedUploadText)
            await #expect(throws: FileTransferService.FileTransferError.self) {
                try await service.runUpload(id: id)
            }
            #expect(await !(service.cancelTransfer(id: id)))
        }
    }

    @Test func `an upload that fails keeps the reason in its row, and Retry runs it again in that row`() async throws {
        let service = FileTransferService()
        let accountID = UUID()
        try await Self.withFile { fileURL in
            let id = try service.queueUpload(url: fileURL, in: Self.conversation(accountID: accountID), accountID: accountID)
            let notConnected = FileTransferService.FileTransferError.noClient.localizedDescription

            await #expect(throws: FileTransferService.FileTransferError.self) {
                try await service.runUpload(id: id)
            }
            #expect(Self.failure(of: id, in: service) == notConnected)
            let firstAttempt = service.activeTransfers.first { $0.id == id }?.messageID

            await service.retryUpload(id: id)

            #expect(service.activeTransfers.count(where: { $0.id == id }) == 1)
            #expect(Self.failure(of: id, in: service) == notConnected)
            #expect(service.activeTransfers.first { $0.id == id }?.messageID != firstAttempt)
            #expect(!service.isTransferRunning(id: id))
        }
    }

    @Test func `a retry that the contact's request for unencrypted messages would refuse uploads nothing and says why`() async throws {
        let store = MockPersistenceStore()
        let environment = AppEnvironment(store: store, transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
        let accountID = UUID()
        let conversation = Self.conversation(
            accountID: accountID, encryptionEnabled: true,
            plaintextRequest: PlaintextRequest(requester: Self.contact.description, reason: nil, isConfirmed: false)
        )
        await store.addConversation(conversation)
        try await environment.chatService.loadConversations(for: accountID)
        let service = environment.fileTransferService
        try await Self.withFile { fileURL in
            let id = try service.queueUpload(url: fileURL, in: conversation, accountID: accountID)
            #expect(await service.cancelTransfer(id: id))

            await service.retryUpload(id: id)

            let refusal = ChatService.ChatServiceError.plaintextRequested(requester: Self.contact.description, reason: nil)
            #expect(Self.failure(of: id, in: service) == refusal.localizedDescription)
        }
    }

    /// The upload and the retry ask for no slot, and the retry hands its reason to the caller.
    @Test func `a file is not uploaded while its message would wait for a decision about a device`() async throws {
        let bob = UndecidedSendHarness.bob
        let harness = try await UndecidedSendHarness.connect(devices: [bob: [1, 2]], levels: [bob: [1: .trusted]])
        await harness.server.transport.grantUploads(to: "https://upload.example.com/photo.png")
        let service = harness.environment.fileTransferService
        try await Self.withFile { fileURL in
            let id = try service.queueUpload(url: fileURL, in: harness.chat(), accountID: harness.accountID)

            let error = await #expect(throws: ChatService.ChatServiceError.self) { try await service.runUpload(id: id) }
            #expect(try harness.refusal(#require(error)) == "decide about bob/2")
            #expect(Self.failure(of: id, in: service) == error?.localizedDescription)

            let retryError = try #require(await service.retryUpload(id: id))
            #expect(try harness.refusal(retryError) == "decide about bob/2")
            #expect(Self.failure(of: id, in: service) == error?.localizedDescription)
        }
        #expect(await harness.slotRequests() == 0)
        #expect(await harness.sentMessages().isEmpty)
        await harness.close()
    }

    @Test func `a device that appears during an upload holds the file's message, and Retry sends the file once it is decided`() async throws {
        let bob = UndecidedSendHarness.bob
        let web = try #require(LoopbackHTTPServer(responses: [.init(status: 201, body: [])]))
        defer { web.stop() }
        let harness = try await UndecidedSendHarness.connect(devices: [bob: [1]], levels: [bob: [1: .trusted]])
        await harness.server.transport.grantUploads(to: web.url(path: "photo.png").absoluteString)
        let service = harness.environment.fileTransferService
        let module = try #require(await harness.environment.accountService.connectedClient(for: harness.accountID)?.module(ofType: OMEMOModule.self))
        try await Self.withFile { fileURL in
            let id = try service.queueUpload(url: fileURL, in: harness.chat(), accountID: harness.accountID)
            web.hold()
            let upload = Task { try await service.runUpload(id: id) }
            try await eventually { !web.requests.isEmpty }
            try harness.server.setDevices([1, 2], of: bob.description)
            _ = try await module.fetchListedDevices(of: bob, forceRefresh: true)
            web.release()

            let error = await #expect(throws: ChatService.ChatServiceError.self) { try await upload.value }
            #expect(try harness.refusal(#require(error)) == "decide about bob/2")
            #expect(Self.failure(of: id, in: service) == error?.localizedDescription)
            #expect(await harness.sentMessages().isEmpty)

            try await harness.environment.omemoService.untrustDevice(accountID: harness.accountID, peerJID: bob.description, deviceID: 2)
            let retryError = await service.retryUpload(id: id)
            #expect(retryError == nil)
        }
        #expect(await harness.sentMessages().count == 1)
        #expect(harness.reports.all.map(\.leftOut.people.count) == [0])
        await harness.close()
    }

    @Test func `Remove takes a failed or waiting upload away`() async throws {
        let service = FileTransferService()
        let accountID = UUID()
        try await Self.withFile { fileURL in
            let waiting = try service.queueUpload(url: fileURL, in: Self.conversation(accountID: accountID), accountID: accountID)
            let stopped = try service.queueUpload(url: fileURL, in: Self.conversation(accountID: accountID), accountID: accountID)
            await service.cancelTransfer(id: stopped)

            service.removeUpload(id: waiting)
            service.removeUpload(id: stopped)

            #expect(service.activeTransfers.isEmpty)
        }
    }

    /// Both the message and the retry read the file from where the user picked it, here a session folder as after a paste.
    @Test func `a whole upload stores the link and the file it came from, and a failed send leaves the file for Retry`() async throws {
        let server = try #require(LoopbackHTTPServer(responses: [.init(status: 201, body: [])]))
        defer { server.stop() }
        let link = server.url(path: "photo.png").absoluteString
        let transport = MockTransport()
        await transport.grantUploads(to: link)
        let store = MockPersistenceStore()
        let accountService = makeAccountService(
            store: store, clientFactory: MockXMPPClientFactory(transport: transport, modules: [ChatModule(), HTTPUploadModule()])
        )
        try await withTemporaryDirectory { directory in
            let transcripts = FileTranscriptStore(baseDirectory: directory.appending(path: "Transcripts"))
            let chatService = ChatService(store: store, transcripts: transcripts, filterPipeline: MessageFilterPipeline())
            chatService.setAccountService(accountService)
            let service = FileTransferService()
            service.setAccountService(accountService)
            service.setChatService(chatService)
            let connectTask = Task { @MainActor in
                try await accountService.createAndConnect(jidString: testJIDString, password: "secret", host: "example.com", port: 5222)
            }
            await simulateNoTLSConnect(transport)
            let accountID = try await connectedAccountID(from: connectTask, on: accountService)
            let conversation = Self.conversation(accountID: accountID)
            await store.addConversation(conversation)
            let file = try SessionFiles(root: directory).makeFolder().appending(path: "photo.png")
            try Data("png".utf8).write(to: file)
            await transport.failNextSend(matching: "jabber:x:oob", error: XMPPClientError.notConnected)

            let id = try service.queueUpload(url: file, in: conversation, accountID: accountID)
            await #expect(throws: (any Error).self) { try await service.runUpload(id: id) }
            #expect(try await transcripts.fetchMessages(for: conversation.id, before: nil, limit: 10).allSatisfy(\.isRetracted))
            await service.retryUpload(id: id)

            let sent = try #require(try await transcripts.fetchMessages(for: conversation.id, before: nil, limit: 10).first { !$0.isRetracted })
            let attachment = try #require(sent.attachments.first)
            // The picture drawn for the upload is kept by its id, and the file can have changed before the retry.
            #expect(attachment.id != id)
            #expect(attachment.url == link && sent.body == link)
            #expect(attachment.sentFile?.path.contains(sent.id.uuidString) == true)
            #expect(try attachment.sentFile.map { try Data(contentsOf: $0.url) } == Data("png".utf8))
            #expect(sent.directlySentFileURL == nil)
            let stanza = try await sentStanza(on: transport, containing: "jabber:x:oob")
            #expect(stanza.contains("<url>\(link)</url>"))
            #expect(!stanza.contains("file:") && !stanza.contains(directory.lastPathComponent))
        }
        await accountService.disconnectAll()
    }

    @Test func `an upload in a room's private chat goes to the occupant and is stored in that private chat`() async throws {
        let store = MockPersistenceStore()
        let transcripts = MockTranscriptStore()
        let transport = MockTransport()
        let factory = MockXMPPClientFactory(transport: transport, modules: [MUCModule()])
        let accountService = makeAccountService(store: store, clientFactory: factory)
        let chatService = ChatService(store: store, transcripts: transcripts, filterPipeline: MessageFilterPipeline())
        chatService.setAccountService(accountService)
        let connectTask = Task { @MainActor in
            try await accountService.createAndConnect(jidString: testJIDString, password: "secret", host: "example.com", port: 5222)
        }
        await simulateNoTLSConnect(transport)
        let accountID = try await connectedAccountID(from: connectTask, on: accountService)
        let privateChat = try await chatService.openMUCPMConversation(
            roomJIDString: "room@conference.example.com", nickname: "bob", accountID: accountID
        )
        let link = "https://upload.example.com/photo.png"
        let attachment = Attachment(id: UUID(), url: link, mimeType: "image/png", fileName: "photo.png", fileSize: 3)
        let messageID = UUID()

        try await chatService.sendUploadedFile(attachment, inConversation: privateChat.id, messageID: messageID, accountID: accountID)

        let stored = try #require(await transcripts.messages.last)
        #expect(stored.id == messageID)
        #expect(stored.conversationID == privateChat.id)
        #expect(stored.attachments.map(\.url) == [link])
        let sent = await String(decoding: transport.sentBytes.last ?? [], as: UTF8.self)
        #expect(sent.contains("to=\"room@conference.example.com/bob\""))
        #expect(sent.contains("<x xmlns=\"jabber:x:oob\"><url>\(link)</url></x>"))
        await accountService.disconnect(accountID: accountID)
    }
}
