import DuckoXMPP
import Foundation

/// A correction of one of the user's own messages (XEP-0308). It re-sends the whole message (§4): the new text, after
/// the quote of the message it replies to, and everything else the message carried.
struct OwnCorrection {
    /// The corrected message, as stored before the correction was prepared.
    let original: ChatMessage
    let reply: MessageReply?
    /// The new text, filtered.
    let content: MessageContent

    /// The corrected body, as sent and stored.
    var body: String {
        reply?.body(replying: content.body) ?? content.body
    }

    /// The reply reference the corrected message carried, with the marker of its quote.
    var replyElements: [DuckoXMPP.XMLElement] {
        reply?.elements ?? []
    }

    /// The attachments the corrected message carried.
    var attachmentElements: [DuckoXMPP.XMLElement] {
        original.attachments.map(ChatService.oobElement)
    }

    /// The edit the correction is stored as, with the files and the reply reference an encrypted one took along.
    func edit(isEncrypted: Bool) -> TranscriptAmendment {
        TranscriptAmendment(
            action: .edit, targetMessageID: original.id, targetStanzaID: original.stanzaID, timestamp: Date(), body: body,
            htmlBody: content.htmlBody, replyFallbackRange: reply?.fallbackRange,
            replyToID: isEncrypted ? reply?.id : nil, replyToJID: isEncrypted ? reply?.author.description : nil,
            attachments: isEncrypted ? original.attachments : nil, isEncrypted: isEncrypted ? true : nil
        )
    }
}

/// A correction of a room's message that was sent from here in the clear.
struct SentCorrection {
    /// The edit it is stored as. Nil once the room's echo changes nothing any more, since it came already or a later
    /// correction of the message was sent.
    var edit: TranscriptAmendment?
    /// Whether the end of the send stored the edit.
    var isStored = false
}

extension ChatService {
    /// Sends the correction of the user's own `original`, sent as `stanzaID`, to the contact of the 1:1 `conversation`.
    func sendCorrection(
        of original: ChatMessage, stanzaID: String, newBody: String, toContactIn conversation: Conversation, accountID: UUID
    ) async throws {
        guard let client = accountService?.connectedClient(for: accountID), let chatModule = await client.module(ofType: ChatModule.self) else {
            throw ChatServiceError.notConnected(accountID)
        }
        let jid = conversation.jid

        let attachesChatState = sendsChatStates(to: .contact(jid), accountID: accountID)
        let trustedDeviceIDs = try await trustedDeviceIDsForSend(.change, to: jid, in: conversation, accountID: accountID)?.deviceIDs
        let correction = await ownCorrection(of: original, newBody: newBody, in: conversation, accountID: accountID)
        try await requireCorrectable(original, in: conversation, accountID: accountID)

        // Each path re-sends the original's other payloads along with the new body (XEP-0308 §4).
        if let trustedDeviceIDs {
            let replaceElement = DuckoXMPP.XMLElement(name: "replace", namespace: XMPPNamespaces.messageCorrect, attributes: ["id": stanzaID])
            try await sendEncrypted(
                Self.envelopeContent(
                    body: correction.body, [replaceElement] + correction.replyElements + correction.attachmentElements,
                    requestsReceipt: true, isMarkable: true, carriesChatState: attachesChatState
                ),
                to: (jid, trustedDeviceIDs), id: client.generateID(), over: chatModule, accountID: accountID
            )
        } else {
            try await chatModule.sendCorrection(
                to: recipientJID(for: jid, accountID: accountID), body: correction.content.body, replacingID: stanzaID,
                reply: correction.reply, requestReceipt: true, markable: true, includeChatState: attachesChatState,
                additionalElements: correction.attachmentElements
            )
        }
        didSendContentMessage(to: .contact(jid), carryingChatState: attachesChatState, accountID: accountID)
        try await storeSent(correction.edit(isEncrypted: trustedDeviceIDs != nil), of: original, in: conversation, accountID: accountID)
    }

    /// Sends the correction of the user's own `original`, sent as `stanzaID`, to the room `conversation`.
    func sendGroupCorrection(
        of original: ChatMessage, stanzaID: String, newBody: String, inRoom conversation: Conversation, accountID: UUID
    ) async throws {
        guard let client = accountService?.connectedClient(for: accountID), let mucModule = await client.module(ofType: MUCModule.self) else {
            throw ChatServiceError.notConnected(accountID)
        }
        let room = conversation.jid

        let correction = await ownCorrection(of: original, newBody: newBody, in: conversation, accountID: accountID)

        let replaceElement = DuckoXMPP.XMLElement(name: "replace", namespace: XMPPNamespaces.messageCorrect, attributes: ["id": stanzaID])
        let prepared = try await prepareGroupMessage(
            .change, room: room, body: correction.body, conversation: conversation,
            additionalElements: [replaceElement] + correction.attachmentElements + correction.replyElements
        )
        // The message may have been retracted, or the room may have put the user out, while the correction was prepared.
        try await requireCorrectable(original, in: conversation, accountID: accountID)
        try requireJoined(room, accountID: accountID)
        let correctionID = client.generateID()
        let edit = correction.edit(isEncrypted: prepared.isEncrypted)
        if !prepared.isEncrypted {
            // Noted before the send, since the room's echo can arrive before the send ends, and kept when it fails, since a
            // resumed stream can still deliver it. This device cannot read the echo of an encrypted one.
            sentCorrections[accountID, default: [:]][original.id, default: [:]][correctionID] = SentCorrection(edit: edit)
        }
        try await sendPreparedGroupMessage(prepared, room: room, stanzaID: correctionID, mucModule: mucModule)
        didSendContentMessage(to: .room(room), carryingChatState: false, accountID: accountID)
        try await storeSent(edit, of: original, sentToRoomAs: correctionID, in: conversation, accountID: accountID)
    }

    /// The correction of `original` to `newBody` in `conversation`.
    func ownCorrection(of original: ChatMessage, newBody: String, in conversation: Conversation, accountID: UUID) async -> OwnCorrection {
        let content = await filterBody(newBody, direction: .outgoing, accountID: accountID, fallback: conversation.jid, allowBodyMutation: true)
        return OwnCorrection(original: original, reply: original.messageReply, content: content)
    }

    /// Checks right before a send that the correction of `original` can still go out as it was prepared, after what arrived
    /// before. Throws when the message was retracted, as `requireNotRetracted` does. Also throws when the correction would go
    /// out in the clear although another device's has encrypted the message. Never called from an operation of a queue.
    func requireCorrectable(_ original: ChatMessage, in conversation: Conversation, accountID: UUID) async throws {
        let stored = try await requireNotRetracted(original, in: conversation, accountID: accountID)
        guard !stored.isEncrypted || conversation.encryptionEnabled else { throw Self.encryptedMeanwhile(in: conversation) }
    }

    /// The refusal of a correction in the clear once another device's encrypted the message. A room's private chat takes no
    /// encrypted one either, so trying again would not help there.
    private static func encryptedMeanwhile(in conversation: Conversation) -> ChatServiceError {
        conversation.occupantNickname == nil ? .messageEncryptedMeanwhile : .encryptionFailed(privateChatsUnencrypted)
    }

    /// Stores `edit`, a correction of the user's own `original` that was sent, in one operation of the conversation's queue.
    /// `correctionID` is the stanza id of one that went to a room. When the room's echo came before the send ended, it stored the
    /// edit already, and what came after the echo is newer.
    ///
    /// Throws when the message was retracted during the send. Also when another device's correction encrypted it and `edit` went
    /// out in the clear, so text the server could read never shows as encrypted.
    func storeSent(
        _ edit: TranscriptAmendment, of original: ChatMessage, sentToRoomAs correctionID: String? = nil, in conversation: Conversation, accountID: UUID
    ) async throws {
        let operation = enqueueOperation(in: conversation.id, accountID: accountID) { [self] in
            let sent = correctionID.flatMap { sentCorrections[accountID]?[original.id]?[$0] }
            for id in (sentCorrections[accountID]?[original.id] ?? [:]).keys where id != correctionID {
                sentCorrections[accountID]?[original.id]?[id]?.edit = nil
            }
            if let sent, sent.edit == nil { return }
            let stored = try await transcripts.findMessage(id: original.id, conversationID: conversation.id) ?? original
            guard !stored.isEncrypted || edit.isEncrypted == true else { throw Self.encryptedMeanwhile(in: conversation) }
            guard try await storeAsNewest(edit, of: stored, at: Date()) else { throw ChatServiceError.messageRetracted }
            if let correctionID { sentCorrections[accountID]?[original.id]?[correctionID]?.isStored = true }
        }
        _ = try await operation.value
    }

    /// Stores `edit`, a correction sent from here, as the newest of `message`, unless that is retracted, and returns whether it
    /// did. `time` is when the send ended or its echo arrived, so another device's correction that came during the send is
    /// older. Called within the conversation's queue.
    func storeAsNewest(_ edit: TranscriptAmendment, of message: ChatMessage, at time: Date) async throws -> Bool {
        var edit = edit
        edit.timestamp = time
        return try await storeCorrection(edit, of: message, arrivedJustNow: true, in: message.conversationID)
    }
}
