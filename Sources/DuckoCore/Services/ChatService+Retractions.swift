import DuckoXMPP
import Foundation
import Logging

private let log = Logger(label: "im.ducko.core.chat")

/// Retracting the user's own messages (XEP-0424) in a 1:1 chat or a room. A retraction to a contact is a content
/// message, so it carries `<active/>` where chat states go (XEP-0085).
extension ChatService {
    /// Retracts the user's own `original`, sent as `stanzaID`, to the contact of the 1:1 `conversation`.
    func retractMessage(_ original: ChatMessage, stanzaID: String, toContactIn conversation: Conversation, accountID: UUID) async throws {
        guard let client = accountService?.connectedClient(for: accountID), let chatModule = await client.module(ofType: ChatModule.self) else {
            throw ChatServiceError.notConnected(accountID)
        }
        let jid = conversation.jid

        let attachesChatState = sendsChatStates(to: .contact(jid), accountID: accountID)
        if let trustedDeviceIDs = try await trustedDeviceIDsForSend(.change, to: jid, in: conversation, accountID: accountID)?.deviceIDs {
            let retractElement = DuckoXMPP.XMLElement(name: "retract", namespace: XMPPNamespaces.messageRetract, attributes: ["id": stanzaID])
            try await sendEncrypted(
                Self.envelopeContent(
                    body: retractionFallbackBody, [retractElement, FallbackIndication(for: XMPPNamespaces.messageRetract).element],
                    carriesChatState: attachesChatState
                ),
                to: (jid, trustedDeviceIDs), id: client.generateID(), over: chatModule, accountID: accountID
            )
        } else {
            try await chatModule.sendRetraction(
                to: recipientJID(for: jid, accountID: accountID), originalID: stanzaID, includeChatState: attachesChatState
            )
        }
        didSendContentMessage(to: .contact(jid), carryingChatState: attachesChatState, accountID: accountID)
        try await recordLocalRetraction(of: original, stanzaID: stanzaID, in: conversation.id)
    }

    /// Retracts the user's own `original`, sent as `stanzaID`, in the room `conversation`. A room message is retracted
    /// by the stanza-id the room assigned to it (XEP-0424 §5.1), so only once the room has echoed it.
    func retractGroupMessage(_ original: ChatMessage, stanzaID: String, inRoom conversation: Conversation, accountID: UUID) async throws {
        guard let serverID = original.serverID else { throw ChatServiceError.unconfirmedRoomMessage }
        guard let client = accountService?.connectedClient(for: accountID), let mucModule = await client.module(ofType: MUCModule.self) else {
            throw ChatServiceError.notConnected(accountID)
        }

        let retractElement = DuckoXMPP.XMLElement(name: "retract", namespace: XMPPNamespaces.messageRetract, attributes: ["id": serverID])
        let fallbackElement = FallbackIndication(for: XMPPNamespaces.messageRetract).element
        let room = conversation.jid
        let prepared = try await prepareGroupMessage(
            .change, room: room, body: retractionFallbackBody, conversation: conversation, additionalElements: [retractElement, fallbackElement]
        )
        // The room may have put the user out while the retraction was prepared.
        try requireJoined(room, accountID: accountID)
        try await sendPreparedGroupMessage(prepared, room: room, stanzaID: client.generateID(), mucModule: mucModule)
        try await recordLocalRetraction(of: original, stanzaID: stanzaID, in: conversation.id)
    }

    /// Stores `message`, sent as `stanzaID`, as retracted. A message whose send failed is retracted this way alone, so
    /// it does not stay in the chat although it never reached the server.
    func recordLocalRetraction(of message: ChatMessage, stanzaID: String, in conversationID: UUID) async throws {
        try await transcripts.appendAmendment(
            TranscriptAmendment(action: .retract, targetMessageID: message.id, targetStanzaID: stanzaID, timestamp: Date()),
            conversationID: conversationID
        )
        await messagesChanged(in: conversationID)
    }

    /// Stores that a moderator removed a message at `timestamp` (XEP-0425), in one operation of the room's queue. The message
    /// is the one the room `conversation` assigned the stanza-id `serverID` to.
    @discardableResult
    func recordModeration(
        of serverID: String, in conversation: Conversation, accountID: UUID, timestamp: Date = Date(), publishesCount: Bool = true
    ) async throws -> AmendmentOutcome {
        let operation = enqueueOperation(in: conversation.id, accountID: accountID) { [self] () -> AmendmentOutcome in
            guard let original = try await transcripts.findMessage(serverID: serverID, conversationID: conversation.id) else {
                return .messageNotFound
            }
            let isStored = try await storeRetraction(
                TranscriptAmendment(action: .retract, targetMessageID: original.id, targetServerID: serverID, timestamp: timestamp),
                of: original, in: conversation.id, accountID: accountID, publishesCount: publishesCount
            )
            return isStored ? .applied(original.id) : .ignored
        }
        do {
            return try await operation.value ?? .ignored
        } catch {
            log.warning("Could not apply a moderation")
            log.debug("Could not apply the moderation of message \(serverID): \(error)")
            throw error
        }
    }
}
