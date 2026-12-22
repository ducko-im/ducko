import DuckoXMPP
import Foundation
import Logging

private let log = Logger(label: "im.ducko.core.chat")

/// A message on its way to the server, over a session that reports what the server received (XEP-0198).
struct OutstandingSend {
    let messageID: UUID
    let conversationID: UUID
    let isInRoom: Bool
    let sentAt: Date
}

/// Follows what the user sends until the server acknowledges it, in sessions with stream management (XEP-0198). There, a
/// message is stored as awaiting its acknowledgement, and only proof that it arrived settles that. So nothing has to be
/// written to the message when a session is lost. What is kept here tells one still on its way from one that may be lost.
public extension ChatService {
    /// How far a message this run of the app sent is, ahead of what its transcript says.
    enum LiveSendState: Sendable {
        case sending, sent
    }

    /// Whether the message is on its way or was acknowledged since the app started. Nil says nothing about it, so the
    /// stored message decides.
    func liveSendState(messageID: UUID) -> LiveSendState? {
        liveSendStates[messageID]
    }
}

extension ChatService {
    // MARK: - Sending

    /// Stores `message` in `conversation`, then sends it with `send`, which must use `client`. It is stored first so the
    /// server's carbon copy of it is recognized as a copy. Throws `notConnected`, with nothing stored, when `client` is no
    /// longer the account's session. A message that fails to be stored or sent is retracted here. One whose write failed
    /// can still reach the server, since stream management sends it again when the session is resumed.
    func storeAndSend(
        _ message: ChatMessage, in conversation: Conversation, over client: XMPPClient, accountID: UUID, send: () async throws -> Void
    ) async throws {
        let message = try beginSend(of: message, over: client, accountID: accountID)
        do {
            try await persistMessage(message, in: conversation, accountID: accountID)
            try await send()
        } catch {
            if let stanzaID = message.stanzaID {
                try? await recordLocalRetraction(of: message, stanzaID: stanzaID, in: conversation.id)
            }
            abandonSend(of: message, accountID: accountID)
            throw error
        }
    }

    /// Notes `message` as on its way when the account's session, which must still be `client`'s, reports what the server
    /// received, and returns it as it is to be stored. Without a suspension, so no disconnect falls between the check
    /// and the note.
    private func beginSend(of message: ChatMessage, over client: XMPPClient, accountID: UUID) throws -> ChatMessage {
        guard let accountService, accountService.connectedClient(for: accountID) === client else {
            throw ChatServiceError.notConnected(accountID)
        }
        guard let stanzaID = message.stanzaID, accountService.connectedStreamManagement(for: accountID)?.isEnabled == true else { return message }
        var message = message
        message.awaitsAcknowledgement = true
        outstandingSends[accountID, default: [:]][stanzaID] = OutstandingSend(
            messageID: message.id, conversationID: message.conversationID, isInRoom: message.type == "groupchat", sentAt: message.timestamp
        )
        liveSendStates[message.id] = .sending
        return message
    }

    private func abandonSend(of message: ChatMessage, accountID: UUID) {
        guard let stanzaID = message.stanzaID, let send = outstandingSends[accountID]?.removeValue(forKey: stanzaID) else { return }
        liveSendStates[send.messageID] = nil
    }

    // MARK: - Outcomes

    /// Takes in what an event says about the account's outstanding sends. Called in event order, ahead of the event's
    /// own task, so a new session finds exactly the messages of the ones before it.
    func receiveSendOutcome(_ event: XMPPEvent, accountID: UUID) {
        if case let .messageAcknowledged(messageID) = event {
            // A correction is acknowledged too, and has no message of its own.
            guard let send = outstandingSends[accountID]?.removeValue(forKey: messageID) else { return }
            settle(acknowledged: [send], lost: [], accountID: accountID)
        } else if case .connected = event {
            // A send needs a connected session, so all of these are from one that has ended and was not resumed.
            settle(acknowledged: [], lost: removeOutstandingSends(accountID: accountID), accountID: accountID)
        }
    }

    /// Takes the account's outstanding sends when the user ends its session, and returns what settles exactly these once
    /// the session has closed, given the ids of the messages the server acknowledged in it. That also waits for what
    /// earlier acknowledgements still have to write.
    func closeSends(accountID: UUID) -> @MainActor (Set<String>) async -> Void {
        let sends = outstandingSends[accountID] ?? [:]
        removeOutstandingSends(accountID: accountID)
        return { acknowledgedIDs in
            self.settle(
                acknowledged: sends.filter { acknowledgedIDs.contains($0.key) }.map(\.value),
                lost: sends.filter { !acknowledgedIDs.contains($0.key) }.map(\.value),
                accountID: accountID
            )
            for settlement in (self.sendSettlements[accountID] ?? [:]).values {
                await settlement.value
            }
        }
    }

    /// Removes the account's outstanding sends and returns them. None is proven to have arrived, so the next catch-up
    /// starts early enough to find them.
    @discardableResult
    func removeOutstandingSends(accountID: UUID) -> [OutstandingSend] {
        let sends = Array((outstandingSends.removeValue(forKey: accountID) ?? [:]).values)
        for send in sends {
            liveSendStates[send.messageID] = nil
        }
        moveCatchUpStart(before: sends, accountID: accountID)
        return sends
    }

    /// The tasks still recording how sends ended.
    var pendingSendSettlements: [Task<Void, Never>] {
        sendSettlements.values.flatMap(\.values)
    }

    /// Shows the `acknowledged` sends, which are no longer outstanding, as sent, then stores that in a task of its own
    /// and reports the `lost` ones that may not have been sent.
    private func settle(acknowledged: [OutstandingSend], lost: [OutstandingSend], accountID: UUID) {
        guard !acknowledged.isEmpty || !lost.isEmpty else { return }
        for send in acknowledged {
            liveSendStates[send.messageID] = .sent
        }
        let taskID = UUID()
        sendSettlements[accountID, default: [:]][taskID] = Task {
            for send in acknowledged {
                do {
                    try await recordAcknowledgement(ofMessage: send.messageID, in: send.conversationID)
                } catch {
                    log.warning("Could not record that the server has a message")
                    log.debug("Could not record that the server has message \(send.messageID): \(error)")
                }
            }
            for conversationID in Set(lost.map(\.conversationID)) {
                await messagesChanged(in: conversationID)
            }
            await reportUnconfirmed(lost, accountID: accountID)
            sendSettlements[accountID]?[taskID] = nil
        }
    }

    /// Records that the server has a message this device sent.
    func recordAcknowledgement(ofMessage messageID: UUID, in conversationID: UUID) async throws {
        try await transcripts.appendAmendment(
            TranscriptAmendment(action: .acknowledged, targetMessageID: messageID), conversationID: conversationID
        )
        await messagesChanged(in: conversationID)
    }

    /// Hands each of `sends` that is stored and may not have been sent to `onSendUnconfirmed`, oldest first.
    private func reportUnconfirmed(_ sends: [OutstandingSend], accountID: UUID) async {
        guard let onSendUnconfirmed, !sends.isEmpty, let conversations = try? await store.fetchConversations(for: accountID) else { return }
        for send in sends.sorted(by: { $0.sentAt < $1.sentAt }) {
            guard let conversation = conversations.first(where: { $0.id == send.conversationID }),
                  let message = try? await transcripts.findMessage(id: send.messageID, conversationID: send.conversationID),
                  message.sendState(live: liveSendState(messageID: message.id)) == .unconfirmed
            else { continue }
            await onSendUnconfirmed(message, conversation)
        }
    }
}
