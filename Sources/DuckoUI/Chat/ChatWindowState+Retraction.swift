import DuckoCore
import Logging

private let log = Logger(label: "im.ducko.ui.chatwindow")

/// Taking messages back: the user's own, and as a room's moderator those of others.
extension ChatWindowState {
    func retractMessage(_ message: ChatMessage) async {
        // Preflight skip when the bubble has no stanzaID — never reached
        // the server, so retraction is a no-op even with the service guard.
        guard let accountID = resolvedAccountID, let conversation,
              message.stanzaID != nil else { return }

        // An earlier error leaves the send error banner first.
        lastSendError = nil
        let action = beginEncryptedAction()
        do {
            try await environment.chatService.retractMessage(message, in: conversation, accountID: accountID)
            await refreshMessages()
        } catch {
            guard await !holdForDecisions(.retraction(of: message), refusedWith: error, startedAs: action) else { return }
            log.warning("Failed to retract message")
            log.debug("Failed to retract message: \(error)")
            lastSendError = error.localizedDescription
        }
    }

    func moderateMessage(_ message: ChatMessage, reason: String?) async {
        guard let accountID = resolvedAccountID, let conversation,
              let serverID = message.serverID else { return }

        do {
            try await environment.chatService.moderateMessage(serverID: serverID, in: conversation, reason: reason, accountID: accountID)
            await refreshMessages()
        } catch {
            log.warning("Failed to moderate message")
            log.debug("Failed to moderate message: \(error)")
        }
    }
}
