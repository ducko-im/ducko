import DuckoCore
import Foundation
import Logging

private let log = Logger(label: "im.ducko.ui.chatwindow")

/// Sending what the composer holds.
extension ChatWindowState {
    /// The draft as it is sent.
    var trimmedDraft: String {
        draftText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether Return and the Send button have something to send.
    var canSubmit: Bool {
        (!trimmedDraft.isEmpty || !pendingAttachments.isEmpty) && !isSubmitting && !blocksRoomSend
    }

    /// Empties the draft and sends the queued files, then `body`. The reply is taken here, so a change of the reply bar while
    /// the files upload does not change what `body` answers. When a file waits for a decision about a device, `body` waits
    /// with it.
    @discardableResult
    func submit(_ body: String) -> Task<Void, Never> {
        let action = beginEncryptedAction()
        isSubmitting = true
        let replyTarget = replyingTo
        let hasAttachments = !pendingAttachments.isEmpty
        draftText = ""
        return Task {
            defer { endSubmission() }
            // A room can put the user out between the key press and the send. The draft and the files then stay.
            guard !blocksRoomSend else {
                keepUnsentRoomMessage(body)
                return
            }
            let files = Set(pendingAttachments.map(\.id))
            if hasAttachments, let refusal = await sendAttachments() {
                restoreDraft(body)
                // Once the user stopped every refused file, a send without a text has nothing left. What they put in the
                // field meanwhile is not part of it.
                let isLeft = !body.isEmpty || pendingAttachments.contains { files.contains($0.id) }
                guard isLeft, await !holdForDecisions(.composer, refusedWith: refusal, startedAs: action) else { return }
                lastSendError = refusal.localizedDescription
                log.warning("Files were not sent")
                log.debug("Sending the files failed with: \(refusal)")
                return
            }
            // A text that then sends fine clears the send error, which would hide a file that failed just before it.
            let attachmentError = hasAttachments ? lastSendError : nil
            if blocksRoomSend {
                keepUnsentRoomMessage(body)
            } else if !body.isEmpty {
                await sendMessage(body, replyingTo: replyTarget, startedAs: action)
            }
            if lastSendError == nil {
                lastSendError = attachmentError
            }
        }
    }

    /// Puts a link's text into the message field, unless that holds text. Only the user may send it, so a message that waits for
    /// decisions about devices, which would take it along, is not held any longer. While a send is on its way, the text waits
    /// for its end, since a refused send goes back into the field and is held with all that is in there.
    func fillIn(_ linkText: RedactedText) {
        guard !isSubmitting else {
            waitingLinkText = waitingLinkText ?? linkText
            return
        }
        guard draftText.isEmpty else { return }
        if case .composer = deviceApproval?.action { endDeviceApproval() }
        draftText = linkText.text
    }

    private func endSubmission() {
        isSubmitting = false
        guard let linkText = waitingLinkText else { return }
        waitingLinkText = nil
        fillIn(linkText)
    }

    /// Closes the reply to `replyTarget` when its send failed because that message is retracted, so the restored text goes out
    /// as a message of its own with the next Return.
    func closeReply(to replyTarget: ChatMessage?, refusedWith error: any Error) {
        guard case ChatService.ChatServiceError.messageRetracted = error else { return }
        closeReply(to: replyTarget)
    }
}
