import DuckoCore
import SwiftUI

struct MessageBubbleView: View {
    /// Everything that decides the bubble's height. `windowState` is for the avatar, the menu, an edited bubble's
    /// state and the dimming of the other bubbles while one is edited, none of which changes it.
    let row: TranscriptRow.Message
    let isHovered: Bool
    let windowState: ChatWindowState

    private var message: ChatMessage {
        row.message
    }

    private var isGroupchatIncoming: Bool {
        message.type == "groupchat" && !message.isOutgoing
    }

    /// Whether the bubble is one accessibility element. Attachments, link previews, code blocks and links keep theirs
    /// apart, since a combined element would hide their controls and links from assistive tech.
    private var combinesAccessibility: Bool {
        guard message.attachments.isEmpty, row.linkPreview == nil else { return false }
        guard let shownBody = message.shownBody else { return true }
        return !shownBody.containsCodeBlock && !shownBody.containsLink
    }

    var body: some View {
        // An edited bubble holds an editor and its buttons, which assistive tech reaches one by one.
        let isEditing = row.editText != nil
        let combinesAccessibility = !isEditing && combinesAccessibility
        HStack(alignment: .bottom) {
            if message.isOutgoing {
                Spacer(minLength: 60)
            } else if row.position.isLastInGroup {
                SenderAvatarView(windowState: windowState, nickname: message.fromJID)
            } else {
                Color.clear
                    .frame(width: AvatarView.defaultSize, height: AvatarView.defaultSize)
            }

            if isEditing {
                MessageEditBubble(windowState: windowState)
            } else {
                MessageContentView(
                    message: message,
                    isGroupchatIncoming: isGroupchatIncoming,
                    isMetadataVisible: row.position.isLastInGroup || isHovered,
                    actionSenderName: row.actionSenderName,
                    loadsIncomingImagesOnSight: row.loadsIncomingImagesOnSight,
                    transferStatus: row.transferStatus,
                    stopTransfer: { Task { await windowState.cancelTransfer(id: message.id) } },
                    highlight: row.searchMatch?.query,
                    header: {
                        if let replyQuote = row.replyQuote {
                            ReplyQuoteView(senderName: replyQuote.senderName, bodyPreview: replyQuote.previewText)
                        }
                    },
                    footer: {
                        if let linkPreview = row.linkPreview {
                            LinkPreviewCard(preview: linkPreview)
                        }
                    }
                )
            }

            if !message.isOutgoing { Spacer(minLength: 60) }
        }
        .accessibilityElement(children: combinesAccessibility ? .combine : .contain)
        // Selectable text is not static text to assistive tech, so the combined element says that it is.
        .accessibilityAddTraits(combinesAccessibility ? .isStaticText : [])
        .accessibilityIdentifier("message-bubble-\(message.id)")
        // The editor's own menu, with Paste and spelling, takes the right-click of an edited bubble.
        .contextMenu {
            if !isEditing {
                MessageContextMenu(message: message, windowState: windowState)
            }
        }
        .opacity(windowState.showsEditedMessage && !isEditing ? 0.45 : 1)
    }
}

/// The avatar beside an incoming row: the contact's in a one-to-one chat, the occupant's in a room.
struct SenderAvatarView: View {
    let windowState: ChatWindowState
    let nickname: String

    var body: some View {
        if !windowState.isGroupchat, let contact = windowState.knownContact {
            AvatarView(contact: contact)
        } else {
            ParticipantAvatarView(nickname: nickname, size: AvatarView.defaultSize)
        }
    }
}
