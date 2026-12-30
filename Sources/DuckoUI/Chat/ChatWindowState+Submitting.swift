import DuckoCore

/// Sending what the composer holds.
extension ChatWindowState {
    /// Empties the draft and sends the queued files, then `body`. The reply is taken here, so a change of the reply bar while
    /// the files upload does not change what `body` answers.
    func submit(_ body: String) -> Task<Void, Never> {
        let replyTarget = replyingTo
        let hasAttachments = !pendingAttachments.isEmpty
        draftText = ""
        return Task {
            // A room can put the user out between the key press and the send. The draft and the files then stay.
            guard !blocksRoomSend else {
                keepUnsentRoomMessage(body)
                return
            }
            if hasAttachments {
                await sendAttachments()
            }
            // A text that then sends fine clears the send error, which would hide a file that failed just before it.
            let attachmentError = hasAttachments ? lastSendError : nil
            if blocksRoomSend {
                keepUnsentRoomMessage(body)
            } else if !body.isEmpty {
                await sendMessage(body, replyingTo: replyTarget)
            }
            if lastSendError == nil {
                lastSendError = attachmentError
            }
        }
    }

    /// Closes the reply to `replyTarget` when its send failed because that message is retracted, so the restored text goes out
    /// as a message of its own with the next Return.
    func closeReply(to replyTarget: ChatMessage?, refusedWith error: any Error) {
        guard case ChatService.ChatServiceError.messageRetracted = error else { return }
        closeReply(to: replyTarget)
    }
}
