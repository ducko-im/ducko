import Foundation

/// The mark of a message from a device the user has not trusted for encryption. What is stored keeps it, and what is shown
/// follows the trust the device has by then.
extension ChatService {
    /// `messages`, as stored, without the mark on those whose every device is trusted now under the key it used. A mark
    /// stays when one of its devices is not known, and in a chat without an account, whose trust says nothing about it.
    func resolvingTrust(in messages: [ChatMessage]) async -> [ChatMessage] {
        let marked = messages.filter { $0.isFromUntrustedDevice && !$0.isMarkedWithoutDevice }
        guard !marked.isEmpty, let omemoService, let conversations = try? await store.fetchAllConversations() else { return messages }
        let accounts = Dictionary(conversations.map { ($0.id, $0.accountID) }, uniquingKeysWith: { first, _ in first })
        var devices: [UUID: Set<OMEMOSenderDevice>] = [:]
        for message in marked {
            guard let accountID = accounts[message.conversationID] ?? nil else { continue }
            devices[accountID, default: []].formUnion(message.untrustedDevices)
        }
        var trusted: [UUID: Set<OMEMOSenderDevice>] = [:]
        for (accountID, devices) in devices {
            trusted[accountID] = await omemoService.trustedSenders(among: devices, accountID: accountID)
        }
        return messages.map { message in
            guard message.isFromUntrustedDevice, !message.isMarkedWithoutDevice, let accountID = accounts[message.conversationID] ?? nil,
                  trusted[accountID]?.isSuperset(of: message.untrustedDevices) == true else { return message }
            var message = message
            message.removeUntrustedMark()
            return message
        }
    }

    /// Has each open chat of the account read its messages again, once a decision about a device was stored. A room can hold
    /// messages from anyone's device, so every chat does.
    func refreshTrustMarks(accountID: UUID) {
        for conversation in conversationsByAccount[accountID] ?? [] {
            bumpRevision(for: conversation.id)
        }
    }
}
