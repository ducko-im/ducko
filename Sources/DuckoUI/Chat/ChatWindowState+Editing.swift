import DuckoCore
import Foundation
import Logging

private let log = Logger(label: "im.ducko.ui.chatwindow")

/// Replying to a message, and editing a sent one inside its bubble. An edit is apart from the composer: starting,
/// saving or closing one leaves the draft, its cursor and the reply as they were.
extension ChatWindowState {
    // MARK: - Reply

    func startReply(to message: ChatMessage) {
        replyingTo = message
    }

    func cancelReply() {
        replyingTo = nil
    }

    /// Closes the reply when it still answers `message`, not one started since.
    func closeReply(to message: ChatMessage?) {
        if replyingTo?.id == message?.id {
            replyingTo = nil
        }
    }

    /// Keeps the reply in step with the loaded copy of the message it answers, and closes it once that is retracted. One
    /// whose message only left the window stays as it is.
    func reconcileReply() {
        guard let id = replyingTo?.id, let shown = messages.first(where: { $0.id == id }) else { return }
        replyingTo = shown.isRetracted ? nil : shown
    }

    // MARK: - Edit

    /// Whether the edited message is in the loaded window, where its bubble shows the edit.
    var showsEditedMessage: Bool {
        guard let id = editingMessage?.id else { return false }
        return messages.contains { $0.id == id }
    }

    /// Opens `message`'s bubble for editing, in place of any open edit. A reply is edited without its quote, which the
    /// correction re-sends as it was.
    func startEdit(of message: ChatMessage) {
        let text = message.hidingReplyFallback().body
        endEditSession()
        editingMessage = message
        editText = text
        editBaseline = text
        editError = nil
        pendsEditFocus = true
    }

    /// From an empty composer, starts editing the conversation's newest message when it is one the user can edit,
    /// brings it into view, and returns whether it did. An edit already shown is kept.
    func startEditingLastMessage() -> Bool {
        guard draftText.isEmpty, !showsEditedMessage, let message = messages.last, message.isEditable else { return false }
        startEdit(of: message)
        scroller.revealWhenShown(message.id)
        return true
    }

    /// Closes the edit and gives the composer the keyboard back.
    func cancelEdit() {
        closeEdit()
        composerFocusRequest += 1
    }

    /// What waits for decisions about devices goes with the edit it is for.
    private func endEditSession() {
        editSession = UUID()
        if case .edit? = deviceApproval?.action {
            endDeviceApproval()
        }
    }

    private func closeEdit() {
        endEditSession()
        editingMessage = nil
        editText = ""
        editError = nil
        pendsEditFocus = false
    }

    /// Whether ✓ and Return save the edit. A correction of the edited message that is still being sent holds them back.
    var canSaveEdit: Bool {
        let isSaving = editingMessage.map(environment.chatService.isCorrecting) ?? false
        return !editText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSaving && !blocksRoomSend
    }

    /// Sends the edited text as the message's correction. Text unchanged from the edit's baseline closes the edit
    /// without one. A save that goes through closes the edit, unless the user changed the text while it was sent: the
    /// edit then stays open, with the sent text as its baseline. A failed save keeps the edit open with its text and
    /// says why under the bubble, leaving the composer's send error alone. An edit the user closed, or moved to another
    /// message, while the correction was sent is left as it is.
    func saveEdit() async {
        guard let editing = editingMessage, let accountID = resolvedAccountID, let conversation, canSaveEdit else { return }
        let sent = editText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard sent != editBaseline.trimmingCharacters(in: .whitespacesAndNewlines) else {
            cancelEdit()
            return
        }
        let action = beginEncryptedAction()
        let session = editSession
        do {
            try await environment.chatService.sendCorrection(of: editing, newBody: sent, in: conversation, accountID: accountID)
            guard editingMessage?.id == editing.id else { return }
            editError = nil
            if editText.trimmingCharacters(in: .whitespacesAndNewlines) == sent {
                cancelEdit()
            } else {
                editBaseline = sent
            }
        } catch {
            if devicesToDecide(refusedBy: error) != nil {
                guard editSession == session else { return }
                editError = nil
                guard await !holdForDecisions(.edit(of: editing, session: session), refusedWith: error, startedAs: action) else { return }
            }
            log.warning("Correction failed")
            log.debug("The correction failed with: \(error)")
            guard editingMessage?.id == editing.id else { return }
            editError = error.localizedDescription
        }
    }

    /// Closes the edit once the loaded window shows its message can no longer be edited, as after a retraction. An
    /// edit whose message only left the window stays open, and its bubble does not take the keyboard when it is shown
    /// again.
    func reconcileEdit() {
        guard let id = editingMessage?.id else { return }
        guard let shown = messages.first(where: { $0.id == id }) else {
            pendsEditFocus = false
            return
        }
        if !shown.isEditable {
            closeEdit()
        }
    }
}
