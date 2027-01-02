import DuckoCore
import Foundation
import Logging
import SwiftUI

private let log = Logger(label: "im.ducko.ui.chatwindow")

/// The user's reactions to messages.
extension ChatWindowState {
    /// Where the user can change their reactions, or nil where a change could only fail: in a room, or a private chat
    /// within one, while the user is not in the room. A room's features and limits are known once the user is in it, so
    /// what depends on them is drawn again then.
    private var reactionPlace: (conversation: Conversation, accountID: UUID)? {
        guard let accountID = resolvedAccountID, let conversation,
              conversation.isDirectChat
              || environment.chatService.roomMembership(forRoomJIDString: conversation.jid.description, accountID: accountID) == .joined else { return nil }
        return (conversation, accountID)
    }

    func canReact(to message: ChatMessage) -> Bool {
        guard let (conversation, accountID) = reactionPlace else { return false }
        return environment.chatService.canReact(to: message, in: conversation, accountID: accountID)
    }

    func listsAllReactions(on message: ChatMessage) -> Binding<Bool> {
        Bindable(reactions)[dynamicMember: \.[listsAllOn: message.id]]
    }

    /// What the user can do with the reactions the row shows, or its open list, or nil where they can change none.
    func reactionActions(for row: TranscriptRow.Message) -> ReactionActions? {
        guard !row.reactions.isEmpty || row.listsAllReactions, let (conversation, accountID) = reactionPlace else { return nil }
        let takesReactions = canReact(to: row.message)
        let limits = environment.chatService.reactionLimits(in: conversation, accountID: accountID)
        return ReactionActions(
            canAdd: { takesReactions && limits.allows($0) },
            goUnencrypted: countsAsEncrypted(row.message) && reactions.encryption.goUnencrypted,
            toggle: { [self] emoji, acceptsUnencrypted in
                Task { await toggleReaction(emoji, on: row.message, acceptsUnencrypted: acceptsUnencrypted) }
            },
            refreshEncryption: { [self] in Task { await refreshReactionEncryption(for: row.message) } }
        )
    }

    /// Everything the user can do with `message`, as its menu lists it.
    func actions(on message: ChatMessage) -> [MessageAction] {
        MessageAction.applying(
            to: message, sentFiles: transcriptAttachments.sentFiles, canReact: canReact(to: message), isGroupchat: isGroupchat,
            isModerator: myRoomRole == .moderator
        )
    }

    /// What the bar at `message` holds, or nil for no bar: nothing can be done with the message, or one is being edited.
    /// During an edit, the bar still shows while the user picks a reaction, which the right-click menu can start.
    func barContent(for message: ChatMessage, at place: MessageBarContent.Place, isPickingReaction: Bool) -> MessageBarContent? {
        guard isPickingReaction || !showsEditedMessage else { return nil }
        return MessageBarContent(actions: actions(on: message), place: place)
    }

    // MARK: - Encryption

    /// Whether a reaction to `message` would have to be encrypted, as in an encrypted chat.
    func countsAsEncrypted(_ message: ChatMessage) -> Bool {
        liveConversation?.encryptionEnabled == true || message.isEncrypted
    }

    /// Asks again how reactions go out before the user can click one on `message`, unless the last answer is recent.
    func refreshReactionEncryption(for message: ChatMessage, at now: ContinuousClock.Instant = .now) async {
        guard countsAsEncrypted(message), let question = encryptionQuestion else { return }
        await reactions.encryption.refresh(at: now, question)
    }

    private var encryptionQuestion: ReactionEncryptionCheck.Question? {
        guard let (conversation, accountID) = reactionPlace else { return nil }
        let chatService = environment.chatService
        return { await chatService.reactionsGoUnencrypted(in: conversation, accountID: accountID) }
    }

    // MARK: - Choosing

    /// How long a slow server can hold the picker back.
    static let encryptionWait: Duration = .milliseconds(500)

    /// What the picker for `message` offers. It opens knowing how reactions go out, unless finding out takes longer than
    /// `limit` or fails.
    func reactionOffer(for message: ChatMessage, waitingAtMost limit: Duration = encryptionWait) async -> ReactionOffer? {
        guard let (conversation, accountID) = reactionPlace else { return nil }
        let isEncrypted = countsAsEncrypted(message)
        if isEncrypted, let question = encryptionQuestion {
            await reactions.encryption.run(waitingAtMost: limit, question)
        }
        let allowed = environment.chatService.reactionLimits(in: conversation, accountID: accountID).allowed
        let emojis = reactions.suggestions.suggestions(allowed: allowed)
        let offered = Set(emojis.map(ReactionEmoji.key(of:)))
        return ReactionOffer(
            emojis: emojis,
            takesOthers: allowed?.contains { ReactionEmoji.isEmoji($0) && !offered.contains(ReactionEmoji.key(of: $0)) } ?? true,
            hasEncryptionLine: isEncrypted && (reactions.encryption.isRunning || reactions.encryption.goUnencrypted)
        )
    }

    /// Reacts to the message of `request` with what the user chose in the macOS emoji panel, which also has characters that
    /// are no emoji, and gives the composer the keyboard back.
    func react(with text: String, chosenFor request: EmojiPanelRequest) async {
        composerFocusRequest += 1
        guard let message = messages.first(where: { $0.id == request.messageID }) else { return }
        await toggleReaction(text, on: message, acceptsUnencrypted: request.acceptsUnencrypted)
    }

    /// Stops waiting for the panel, unless it was opened anew since.
    func endPanelRequest(_ request: EmojiPanelRequest) {
        if reactions.panelRequest?.id == request.id {
            reactions.panelRequest = nil
        }
    }

    /// Ends the wait for a panel that the user closed without a choice before they ask for another picker. The composer takes
    /// the keyboard, which then returns there once that picker closes.
    func leavePanel() {
        guard reactions.panelRequest != nil else { return }
        reactions.panelRequest = nil
        composerFocusRequest += 1
    }

    /// Adds `emoji` to the user's reactions on `message`, or removes it when they have it there. One that would go out in
    /// the clear although the chat or the message is encrypted is held back without `acceptsUnencrypted`. The send error
    /// banner and the reactions then say so. Right after one was held back, the next such one is held back even with
    /// `acceptsUnencrypted`, since the user has not had the time to read that.
    func toggleReaction(_ emoji: String, on message: ChatMessage, acceptsUnencrypted: Bool) async {
        guard let accountID = resolvedAccountID, let conversation else { return }
        // An earlier error leaves the send error banner first.
        lastSendError = nil
        let action = beginEncryptedAction()
        let heldAction = DeviceApproval.Action.reaction(emoji, on: message, acceptsUnencrypted: acceptsUnencrypted)
        let acceptsUnencrypted = acceptsUnencrypted && reactions.encryption.hasBeenRead()
        let heldBackText = ChatService.ChatServiceError.reactionNotEncrypted.localizedDescription
        reactions.changedMessages.insert(message.id)
        do {
            let toggle = try await environment.chatService.toggleReaction(
                emoji, on: message, in: conversation, acceptsUnencrypted: acceptsUnencrypted, accountID: accountID
            )
            if toggle.isOn {
                reactions.suggestions.countUse(of: emoji)
            }
            // A click before this one can have been held back while this one waited for it.
            if toggle.encryption == .missing, lastSendError == heldBackText {
                lastSendError = nil
            }
            await refreshMessages()
        } catch ChatService.ChatServiceError.reactionNotEncrypted {
            reactions.encryption.noteHeldBack(isTextShown: lastSendError == heldBackText)
            lastSendError = heldBackText
            // The send goes by the chat as it is stored. `ducko` can have switched its encryption on since it was loaded.
            try? await environment.chatService.loadConversations(for: accountID)
        } catch {
            guard await !holdForDecisions(heldAction, refusedWith: error, startedAs: action) else { return }
            log.warning("Reaction failed")
            log.debug("The reaction failed with: \(error)")
            lastSendError = error.localizedDescription
        }
    }

    /// The stored copies of the loaded messages older than `reloaded` whose reactions the user changed, by id. A refresh
    /// reads only the newest messages again.
    func readOlderReactedTo(than reloaded: [ChatMessage], in conversationID: UUID) async -> [UUID: ChatMessage] {
        let changed = reactions.changedMessages.subtracting(reloaded.map(\.id))
        let older = messages.map(\.id).filter(changed.contains)
        return await environment.chatService.fetchMessages(withIDs: older, in: conversationID)
    }
}
