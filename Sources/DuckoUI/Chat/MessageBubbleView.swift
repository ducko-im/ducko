import DuckoCore
import SwiftUI

struct MessageBubbleView: View {
    /// Everything that decides the bubble's height. `windowState` is for the avatar, the reactions' buttons, an edited bubble's
    /// state and the dimming of the other bubbles while one is edited, none of which changes it.
    let row: TranscriptRow.Message
    let windowState: ChatWindowState

    private var message: ChatMessage {
        row.message
    }

    private var isGroupchatIncoming: Bool {
        message.type == "groupchat" && !message.isOutgoing
    }

    /// Whether the bubble is one accessibility element. A call's controls, attachments, link previews, code blocks, links,
    /// reactions and the mark beside a bubble keep theirs apart, since a combined element would hide their controls, links and
    /// reason from assistive tech.
    private var combinesAccessibility: Bool {
        guard row.callStatus?.hasControls != true, message.attachments.isEmpty, row.linkPreview == nil, row.reactions.isEmpty,
              message.errorText == nil, row.sendState != .unconfirmed else { return false }
        guard let shownBody = message.shownBody else { return true }
        return !shownBody.containsCodeBlock && !shownBody.containsLink
    }

    private var isEditing: Bool {
        row.editText != nil
    }

    var body: some View {
        let reactionActions = windowState.reactionActions(for: row)
        AllReactionsPopover(
            reactions: row.reactions, actions: reactionActions, isClosed: isEditing || message.isRetracted,
            isPresented: windowState.listsAllReactions(on: message)
        ) { listAllReactions in
            bubble(reactionActions: reactionActions, listAllReactions: listAllReactions)
        }
        .opacity(windowState.showsEditedMessage && !isEditing ? 0.45 : 1)
    }

    func bubble(reactionActions: ReactionActions?, listAllReactions: @escaping (CGRect) -> Void) -> some View {
        // An edited bubble holds an editor and its buttons, which assistive tech reaches one by one.
        let combinesAccessibility = !isEditing && combinesAccessibility
        // Without a container around it, the bubble's new identity below would also be that of what is put around this view,
        // so an open reaction picker would close.
        return VStack(spacing: 0) {
            HStack(alignment: .bottom) {
                if message.isOutgoing {
                    MessageRowSpacer()
                } else if row.position.isLastInGroup {
                    SenderAvatarView(windowState: windowState, nickname: message.fromJID)
                } else {
                    Color.clear
                        .frame(width: AvatarView.defaultSize, height: AvatarView.defaultSize)
                }

                if isEditing {
                    MessageEditBubble(windowState: windowState)
                } else if let call = message.call {
                    CallMessageBubble(message: message, record: call, status: row.callStatus, notice: row.callNotice)
                } else {
                    MessageContentView(
                        message: message,
                        isGroupchatIncoming: isGroupchatIncoming,
                        actionSenderName: row.actionSenderName,
                        loadsIncomingImagesOnSight: row.loadsIncomingImagesOnSight,
                        transferStatus: row.transferStatus,
                        sendState: row.sendState,
                        fileGroup: row.fileGroup,
                        showsRunTime: row.showsRunTime,
                        replyQuote: row.replyQuote,
                        linkPreview: row.linkPreview,
                        sentFiles: row.sentFiles,
                        stopTransfer: { Task { await windowState.cancelTransfer(id: message.id) } },
                        retryTransfer: row.canRetry ? { Task { await windowState.retryTransfer(id: message.id) } } : nil,
                        highlight: row.searchMatch?.query,
                        reactions: row.reactions,
                        reactionActions: reactionActions,
                        keepsReactionRoom: row.listsAllReactions,
                        listAllReactions: listAllReactions
                    )
                }

                if !message.isOutgoing { MessageRowSpacer() }
            }
            .accessibilityElement(children: combinesAccessibility ? .combine : .contain)
            // Selectable text is not static text to assistive tech, so the combined element says that it is.
            .accessibilityAddTraits(combinesAccessibility ? .isStaticText : [])
            .accessibilityIdentifier("message-bubble-\(message.id)")
            // When the mark beside a bubble or its last reaction goes, the bubble turns from a container into one combined element. The same view
            // would then keep its text apart as well, and VoiceOver would read it twice, so a new view takes its place.
            .id(combinesAccessibility)
        }
    }
}

/// The avatar beside an incoming row: the contact's in a one-to-one chat, the occupant's in a room.
struct SenderAvatarView: View {
    let windowState: ChatWindowState
    let nickname: String

    var body: some View {
        if windowState.conversation?.isDirectChat == true {
            // As in the chat's header, also for someone who is no contact.
            AvatarView(imageData: windowState.knownContact?.avatarData, name: windowState.displayName, address: windowState.jidString)
        } else {
            AvatarView(nickname: nickname)
        }
    }
}
