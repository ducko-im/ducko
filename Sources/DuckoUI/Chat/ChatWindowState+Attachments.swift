import DuckoCore
import Foundation

/// Sending the files queued in the composer.
extension ChatWindowState {
    /// Returns what refused the files that wait for a decision about a device, which are queued again by then.
    @discardableResult
    func sendAttachments() async -> (any Error)? {
        guard let accountID = resolvedAccountID, let conversation else { return nil }

        let directly = sendsAttachmentsDirectly
        // An uploaded file goes out as a message, which the contact's unanswered request for unencrypted messages
        // blocks. The files stay queued instead of being uploaded for nothing.
        if !directly, let request = liveConversation?.unansweredPlaintextRequest {
            showPlaintextRequestBlockingFiles(requester: request.requester, reason: request.reason)
            return nil
        }

        let attachmentsToSend = pendingAttachments
        answerNewMessages()
        clearAttachments()
        lastSendError = nil

        guard directly else { return await upload(attachmentsToSend, in: conversation, accountID: accountID) }
        await sendDirectly(attachmentsToSend, in: conversation, accountID: accountID)
        return nil
    }

    /// Only a chat with one contact sends directly, so no room can refuse the files.
    private func sendDirectly(_ attachments: [DraftAttachment], in conversation: Conversation, accountID: UUID) async {
        for attachment in attachments {
            do {
                // Returns once the file has its row in the chat, which reports how the transfer goes from there.
                try await environment.fileTransferService.startDirectTransfer(url: attachment.url, in: conversation, accountID: accountID)
            } catch {
                lastSendError = error.localizedDescription
            }
        }
    }

    /// Every file gets its bubble at once, in the order chosen, and then they upload one after another. A file that
    /// cannot be read gets no bubble and shows as a send error. A failure stays in its file's bubble. What refuses the
    /// rest puts the file and the ones still waiting back in the queue instead: the room putting the user out, the
    /// contact's request for unencrypted messages, or a device the user has to decide about. Returns the error only for
    /// such a device.
    private func upload(_ attachments: [DraftAttachment], in conversation: Conversation, accountID: UUID) async -> (any Error)? {
        let service = environment.fileTransferService
        var queued: [(attachment: DraftAttachment, id: UUID)] = []
        for attachment in attachments {
            do {
                try queued.append((attachment, service.queueUpload(url: attachment.url, in: conversation, accountID: accountID)))
            } catch {
                lastSendError = error.localizedDescription
            }
        }
        // The file at `index`, unless the user stopped or removed it, and the files after it still waiting their turn go back
        // in the queue without bubbles.
        func putBack(from index: Int) {
            let returned = queued[index...].enumerated().filter { offset, entry in
                offset == 0 ? wantsUpload(id: entry.id) : service.isUploadWaiting(id: entry.id)
            }.map(\.element)
            for entry in returned {
                service.removeUpload(id: entry.id)
            }
            requeue(returned.map(\.attachment))
        }
        for (index, entry) in queued.enumerated() {
            // One the user stopped, retried or removed meanwhile is left as it is.
            guard service.isUploadWaiting(id: entry.id) else { continue }
            // The room may put the user out while the files upload.
            guard !blocksRoomSend else {
                putBack(from: index)
                return nil
            }
            do {
                try await service.runUpload(id: entry.id)
                leftOutReview?.noteMessageSent()
            } catch let ChatService.ChatServiceError.plaintextRequested(requester, reason) {
                putBack(from: index)
                showPlaintextRequestBlockingFiles(requester: requester, reason: reason)
                return nil
            } catch {
                // Being put out of the room fails the file as not in the room, or in other ways, such as a member list
                // the room no longer gives out.
                let isNotInRoom = if case ChatService.ChatServiceError.notInRoom = error { true } else { false }
                if isNotInRoom || blocksRoomSend {
                    putBack(from: index)
                    return nil
                }
                if devicesToDecide(refusedBy: error) != nil {
                    putBack(from: index)
                    return error
                }
            }
        }
        return nil
    }

    /// Puts files back in the queue, ahead of any added meanwhile.
    private func requeue(_ attachments: [DraftAttachment]) {
        pendingAttachments = attachments + pendingAttachments
    }

    /// Send Unencrypted resends only text, so the banner does not offer it for files.
    private func showPlaintextRequestBlockingFiles(requester: String, reason: String?) {
        clearSendError()
        plaintextRequest = (requester, reason)
    }
}
