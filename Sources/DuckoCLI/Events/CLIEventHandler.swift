import DuckoCore
import DuckoXMPP
import Foundation

actor CLIEventHandler {
    private let formatter: any CLIFormatter
    private let isInteractive: Bool
    /// Whether a refused room join prints as an event. A command that awaits its own join reports the refusal itself.
    private let reportsRoomJoinRefusals: Bool

    init(formatter: any CLIFormatter, isInteractive: Bool = false, reportsRoomJoinRefusals: Bool = false) {
        self.formatter = formatter
        self.isInteractive = isInteractive
        self.reportsRoomJoinRefusals = reportsRoomJoinRefusals
    }

    func handleEvent(_ event: XMPPEvent, isFromUntrustedDevice: Bool, accountID: UUID) {
        var rings = false
        switch event {
        case let .messageReceived(message):
            if message.hasClassifiedEvent { return }
            rings = ringsBell(for: message)
        case let .roomMessageReceived(message, _), let .mucPrivateMessageReceived(message, _):
            // An encrypted one prints and rings once stored, with its text or its notice.
            if message.isEncrypted { return }
            rings = true
        case let .messageCarbonSent(forwarded), let .messageCarbonReceived(forwarded):
            // A retraction or reaction prints and rings nothing, and an encrypted one prints and rings once stored.
            if !printsFromEvent(carbon: forwarded.message) { return }
            rings = ringsBell(for: forwarded.message)
        case .roomInviteReceived,
             .jingleFileTransferReceived,
             .oobIQOfferReceived:
            rings = true
        case let .chatStateChanged(from, state, messageType):
            // A room's occupant is named by the nickname in its address, as its room lines are; a contact by its bare address.
            let typist: JID = messageType == .groupchat ? from : .bare(from.bareJID)
            handleChatState(from: typist, state: state)
            return
        case .omemoSetupChanged:
            guard isInteractive else { return }
        case .roomJoinRefused:
            guard reportsRoomJoinRefusals else { return }
        case .connected, .streamResumed, .disconnected, .authenticationFailed, .plainSignInRefused,
             .presenceReceived, .iqReceived,
             .rosterUpdated,
             .presenceUpdated, .presenceSubscriptionRequest,
             .presenceSubscriptionApproved, .presenceSubscriptionRevoked,
             .archivedMessagesLoaded,
             .messageAcknowledged, .deliveryReceiptReceived, .chatMarkerReceived,
             .messageCorrected, .messageRetracted, .messageReacted, .messageModerated, .messageError,
             .pepItemsPublished, .pepItemsRetracted,
             .vcardAvatarHashReceived,
             .roomJoined, .roomOccupantJoined, .roomOccupantUpdated, .roomOccupantLeft,
             .roomOccupantNickChanged, .roomSubjectChanged, .roomInviteBounced, .roomDestroyed,
             .mucSelfPingFailed,
             .jingleFileTransferProgress, .jingleFileTransferCompleted, .jingleFileTransferFailed,
             .jingleChecksumReceived, .callSessionChanged,
             .blockListLoaded, .contactBlocked, .contactUnblocked,
             .omemoDeviceListReceived, .omemoSessionEstablished, .omemoSessionAdvanced,
             // An encrypted message is presented once it is stored (`handleEncryptedMessage`), so a copy already
             // stored neither prints nor rings.
             .omemoEncryptedMessageReceived, .omemoRecipientsPartial:
            break
        }
        guard let output = formatter.formatEvent(event, isFromUntrustedDevice: isFromUntrustedDevice, accountID: accountID) else { return }
        // Only what prints rings. Chat states, receipts and the stanza a carbon comes in are messages too, without a line.
        if rings { ringBell() }
        print(output)
    }

    func handleEncryptedMessage(_ message: ChatMessage, in conversation: Conversation, accountID: UUID) {
        ringBell()
        print(formatter.formatEncryptedMessage(message, in: conversation, accountID: accountID))
    }

    func handleEncryptionNote(_ note: TimelineNote, in conversation: Conversation, accountID: UUID) {
        guard isInteractive else { return }
        print(formatter.formatLiveNote(note, in: conversation, accountID: accountID))
    }

    func handleUnconfirmedSend(_ message: ChatMessage, in conversation: Conversation, accountID: UUID) {
        print(formatter.formatUnconfirmedSend(message, in: conversation, accountID: accountID))
    }

    /// Prints nothing when `leftOut` names nobody.
    func handleDevicesLeftOut(_ leftOut: LeftOutDevices, in conversation: Conversation, accountID: UUID) {
        guard !leftOut.isEmpty else { return }
        // A session asks about each device of a contact that could receive the message, so the rest cannot be trusted now.
        let suggestsTrusting = !(isInteractive && conversation.isDirectChat)
        let line = formatter.formatDevicesLeftOut(leftOut, in: conversation, suggestsTrusting: suggestsTrusting, accountID: accountID)
        printWarning(line, formatter: formatter)
    }

    private func handleChatState(from: JID, state: ChatState) {
        guard isInteractive else { return }
        if let output = formatter.formatTypingIndicator(from: from, state: state) {
            print(output)
        }
    }

    /// A message about a call rings nothing, since the call itself does where it can be taken.
    private func ringsBell(for message: XMPPMessage) -> Bool {
        CallMessage(message) == nil
    }

    private func ringBell() {
        if isInteractive, !(formatter is JSONFormatter) {
            print("\u{07}", terminator: "")
        }
    }
}
