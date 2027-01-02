import DuckoXMPP
import Foundation
import Synchronization

extension FileTransferService {
    /// What a stopped upload's row reads.
    static let stoppedUploadText = "You stopped the upload"

    /// Gives a file to upload in `conversation` its row, waiting its turn. A folder or a file that cannot be read is
    /// refused before it has one.
    public func queueUpload(url: URL, in conversation: Conversation, accountID: UUID) throws -> UUID {
        let file = try FileInfo(readingAttributesAt: url)
        let id = UUID()
        activeTransfers.append(ActiveTransfer(
            id: id, accountID: accountID, fileName: file.name, fileSize: file.size, state: .requestingSlot,
            method: .httpUpload, direction: .outgoing, conversationID: conversation.id, mimeType: file.mimeType, fileURL: file.url
        ))
        return id
    }

    /// Whether the upload `id` waits its turn: queued, with no attempt running.
    public func isUploadWaiting(id: UUID) -> Bool {
        guard let row = activeTransfers.first(where: { $0.id == id }), case .requestingSlot = row.state else { return false }
        return uploadTasks[id] == nil
    }

    public func wasUploadStopped(id: UUID) -> Bool {
        guard case let .failed(reason)? = activeTransfers.first(where: { $0.id == id })?.state else { return false }
        return reason == Self.stoppedUploadText
    }

    /// Uploads the file of the waiting row `id` and sends its link as a message in the row's conversation. Returns the
    /// link. The row reports the attempt's progress and how it ends, and keeps a failure for Retry and Remove.
    @discardableResult
    public func runUpload(id: UUID, onProgress: (@MainActor @Sendable (Double) -> Void)? = nil) async throws -> String {
        guard isUploadWaiting(id: id), let row = activeTransfers.first(where: { $0.id == id }) else {
            throw FileTransferError.uploadNotWaiting
        }
        let messageID = UUID()
        updateRow(id) { $0.messageID = messageID }
        let attempt = Task { [weak self] () throws -> String in
            defer { self?.uploadTasks[id] = nil }
            guard let self else { throw CancellationError() }
            do {
                let downloadURL = try await upload(row, messageID: messageID, onProgress: onProgress)
                updateTransferState(id: id, state: .completed(downloadURL: downloadURL))
                return downloadURL
            } catch {
                failUpload(id, reason: Self.uploadFailureText(of: error))
                throw error
            }
        }
        uploadTasks[id] = attempt
        return try await attempt.value
    }

    private func upload(_ row: ActiveTransfer, messageID: UUID, onProgress: (@MainActor @Sendable (Double) -> Void)?) async throws -> String {
        guard let fileURL = row.fileURL, let conversationID = row.conversationID else { throw FileTransferError.uploadNotWaiting }
        let file = try FileInfo(readingAttributesAt: fileURL)
        try await chatService?.requireDecidedDevices(inConversation: conversationID, accountID: row.accountID)
        let slot = try await requestUploadSlot(fileName: file.name, fileSize: file.size, mimeType: file.mimeType, accountID: row.accountID)
        let downloadURL = try await performUpload(fileURL: file.url, slot: slot, mimeType: file.mimeType, transferID: row.id, onProgress: onProgress)
        // A stop that landed while the last bytes went out still holds: the message is not sent.
        try Task.checkCancellation()
        guard let chatService else {
            throw FileTransferError.uploadFailed("The chat service is not available")
        }
        updateRow(row.id) { $0.isSendingMessage = true }
        // Not the upload's id: pictures are kept by attachment id, and a retry can send a file that was changed since it was drawn.
        let attachment = Attachment.uploaded(id: UUID(), url: downloadURL, file: file)
        try await chatService.sendUploadedFile(attachment, inConversation: conversationID, messageID: messageID, accountID: row.accountID)
        return downloadURL
    }

    /// What a failed upload's row reads: that it was stopped, for a cancelled attempt, or else the reason it failed. An
    /// `uploadFailed` reason leaves out its summary label, since the row already reads as a file that failed, as a
    /// direct transfer's does.
    private static func uploadFailureText(of error: any Error) -> String {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return stoppedUploadText }
        if case let .uploadFailed(reason)? = error as? FileTransferError { return reason }
        return error.localizedDescription
    }

    /// Fails the upload's row, unless it failed already: a stop's reason outlasts the error the stopped attempt reports.
    private func failUpload(_ id: UUID, reason: String) {
        guard let index = activeTransfers.firstIndex(where: { $0.id == id }) else { return }
        if case .failed = activeTransfers[index].state { return }
        setTransferState(.failed(reason), at: index)
    }

    /// Stops the upload at `index`, which reads that the user stopped it. Refused once its message is on its way, and
    /// once it ended.
    func stopUpload(at index: Int) -> Bool {
        let row = activeTransfers[index]
        guard !row.isSendingMessage else { return false }
        switch row.state {
        case .requestingSlot, .uploading: break
        case .completed, .failed, .negotiating, .connectingTransport, .transferring, .awaitingAcceptance, .completedTransfer, .received:
            return false
        }
        setTransferState(.failed(Self.stoppedUploadText), at: index)
        uploadTasks[row.id]?.cancel()
        return true
    }

    /// Uploads a failed upload's file again, in the same row. When its message would be refused now, as in a room the
    /// user is not in, the row reads why instead, and nothing is uploaded. Returns why the attempt failed, if it did.
    @discardableResult
    public func retryUpload(id: UUID) async -> (any Error)? {
        guard let index = activeTransfers.firstIndex(where: { $0.id == id }), activeTransfers[index].isUpload,
              case .failed = activeTransfers[index].state, uploadTasks[id] == nil else { return nil }
        if let blocker = uploadBlocker(for: activeTransfers[index]) {
            setTransferState(.failed(blocker.localizedDescription), at: index)
            return blocker
        }
        // Replaced rather than moved on, since a failed row takes no other state.
        var retried = activeTransfers[index]
        retried.state = .requestingSlot
        retried.rate = nil
        retried.isSendingMessage = false
        activeTransfers[index] = retried
        do {
            try await runUpload(id: id)
            return nil
        } catch {
            return error
        }
    }

    /// Takes a failed upload, or one still waiting its turn, out of its chat.
    public func removeUpload(id: UUID) {
        guard uploadTasks[id] == nil, let row = activeTransfers.first(where: { $0.id == id }), row.isUpload else { return }
        switch row.state {
        case .requestingSlot, .failed: activeTransfers.removeAll { $0.id == id }
        case .uploading, .completed, .negotiating, .connectingTransport, .transferring, .awaitingAcceptance, .completedTransfer, .received: break
        }
    }

    /// What refuses the message of an upload in its conversation as the app holds it now: the contact's unanswered
    /// request for unencrypted messages, or a room the user is not in.
    private func uploadBlocker(for row: ActiveTransfer) -> ChatService.ChatServiceError? {
        guard let chatService, let conversation = chatService.openConversations.first(where: { $0.id == row.conversationID }) else { return nil }
        if let request = conversation.unansweredPlaintextRequest {
            return .plaintextRequested(requester: request.requester, reason: request.reason)
        }
        if conversation.type == .groupchat,
           let membership = chatService.roomMembership(forRoomJIDString: conversation.jid.description, accountID: row.accountID),
           membership != .joined {
            return .notInRoom(conversation.jid)
        }
        return nil
    }

    private func updateRow(_ id: UUID, _ change: (inout ActiveTransfer) -> Void) {
        guard let index = activeTransfers.firstIndex(where: { $0.id == id }) else { return }
        change(&activeTransfers[index])
    }

    // MARK: - HTTP Upload

    private func requestUploadSlot(
        fileName: String,
        fileSize: Int64,
        mimeType: String,
        accountID: UUID
    ) async throws -> HTTPUploadModule.UploadSlot {
        guard let client = accountService?.connectedClient(for: accountID) else {
            throw FileTransferError.noClient
        }
        guard let uploadModule = await client.module(ofType: HTTPUploadModule.self) else {
            throw FileTransferError.noUploadModule
        }
        return try await uploadModule.requestSlot(filename: fileName, size: fileSize, contentType: mimeType)
    }

    private func performUpload(
        fileURL: URL,
        slot: HTTPUploadModule.UploadSlot,
        mimeType: String,
        transferID: UUID,
        onProgress: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> String {
        recordUploadProgress(TransferProgressMeter.Emission(bytesTransferred: 0, totalBytes: 0, bytesPerSecond: nil), transferID: transferID)

        guard let putURL = URL(string: slot.putURL) else {
            throw FileTransferError.uploadFailed("The server provided an invalid upload address")
        }

        var request = URLRequest(url: putURL)
        request.httpMethod = "PUT"
        request.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        for (name, value) in slot.putHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }

        let delegate = UploadProgressDelegate { [weak self] emission in
            Task { @MainActor [weak self] in
                self?.recordUploadProgress(emission, transferID: transferID)
                onProgress?(emission.fraction)
            }
        }
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let (_, response) = try await session.upload(for: request, fromFile: fileURL)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw FileTransferError.uploadFailed("The server sent an invalid response")
        }
        guard (200 ... 299).contains(httpResponse.statusCode) else {
            throw FileTransferError.uploadFailed(Self.uploadStatusText(httpResponse.statusCode))
        }
        return slot.getURL
    }

    /// Moves an upload's row to an emission's fraction and rate while the row waits or uploads, so an emission that
    /// reaches the main actor late never takes a stopped, failed or completed row back.
    private func recordUploadProgress(_ emission: TransferProgressMeter.Emission, transferID: UUID) {
        guard let index = activeTransfers.firstIndex(where: { $0.id == transferID }) else { return }
        switch activeTransfers[index].state {
        case .requestingSlot, .uploading: break
        case .completed, .failed, .negotiating, .connectingTransport, .transferring, .awaitingAcceptance, .completedTransfer, .received:
            return
        }
        activeTransfers[index].state = .uploading(progress: emission.fraction)
        activeTransfers[index].rate = TransferRate(
            bytesPerSecond: emission.bytesPerSecond, bytesTransferred: emission.bytesTransferred, totalBytes: emission.totalBytes
        )
    }

    /// The readable phrase for a failed upload's HTTP status, capitalized like the other upload failure details.
    nonisolated static func uploadStatusText(_ statusCode: Int) -> String {
        let phrase = HTTPURLResponse.localizedString(forStatusCode: statusCode)
        return phrase.prefix(1).uppercased() + phrase.dropFirst()
    }
}

// MARK: - Upload Progress Delegate

private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let meter = Mutex(TransferProgressMeter(startedAt: .now))
    private let onEmission: @Sendable (TransferProgressMeter.Emission) -> Void

    init(onEmission: @escaping @Sendable (TransferProgressMeter.Emission) -> Void) {
        self.onEmission = onEmission
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64
    ) {
        guard totalBytesExpectedToSend > 0 else { return }
        let now = ContinuousClock.now
        let emission = meter.withLock { $0.record(bytesTransferred: totalBytesSent, totalBytes: totalBytesExpectedToSend, at: now) }
        if let emission {
            onEmission(emission)
        }
    }
}
