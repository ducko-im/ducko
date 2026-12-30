import DuckoCore
import SwiftUI

/// Consecutive images in a run of files, as a grid of square tiles in one bubble, two to a line. With an odd count, the
/// first spans its line. Each tile is still its own message, with its own menu, or its own upload, and carries its
/// transfer's state and buttons while that is under way or failed. The tile whose message shows its run's time carries it
/// in its corner. One mark beside the grid says that at least one of its messages may not have been sent.
struct ImageGridRow: View {
    let grid: TranscriptRow.ImageGrid
    let windowState: ChatWindowState
    @State private var quickLookHosts = QuickLookHosts()

    private var lastMessage: TranscriptRow.Message? {
        guard case let .message(message) = grid.tiles.last else { return nil }
        return message
    }

    private var marksUnconfirmed: Bool {
        grid.tiles.contains { tile in
            guard case let .message(row) = tile else { return false }
            return row.sendState == .unconfirmed
        }
    }

    /// An upload is always the user's own.
    private var isOutgoing: Bool {
        guard case let .message(message) = grid.tiles.first else { return true }
        return message.message.isOutgoing
    }

    /// The sender a room's message is from, named above the first file of a run.
    private var senderName: String? {
        guard grid.fileGroup.isFirstInGroup, let message = grid.firstMessage?.message,
              message.type == "groupchat", !message.isOutgoing else { return nil }
        return message.fromJID
    }

    var body: some View {
        HStack(alignment: .bottom) {
            if isOutgoing {
                MessageRowSpacer()
            } else if let lastMessage, lastMessage.position.isLastInGroup {
                SenderAvatarView(windowState: windowState, nickname: lastMessage.message.fromJID)
            } else {
                Color.clear
                    .frame(width: AvatarView.defaultSize, height: AvatarView.defaultSize)
            }

            HStack(spacing: 6) {
                if marksUnconfirmed {
                    MessageProblemMark.unconfirmed
                }

                VStack(alignment: isOutgoing ? .trailing : .leading, spacing: 4) {
                    if let senderName {
                        SenderNameLabel(nickname: senderName)
                    }

                    ImageGridLayout {
                        ForEach(grid.tiles, id: \.id) { tile in
                            ImageGridTile(tile: tile, windowState: windowState)
                        }
                    }
                    .environment(\.quickLookGroup, QuickLookGroup(ids: grid.tiles.map(\.attachmentID), hosts: quickLookHosts))
                    .clipShape(.rect(cornerRadius: 8))
                    .containerShape(.rect(cornerRadius: 8))
                    .modifier(BubbleChrome(isOutgoing: isOutgoing, groupPosition: grid.fileGroup))
                }
            }
            // The grid takes the width it is offered before the spacer takes the rest.
            .layoutPriority(1)

            if !isOutgoing { MessageRowSpacer() }
        }
        .opacity(windowState.showsEditedMessage ? 0.45 : 1)
    }
}

/// One image of a grid: its message's own element and menu, or an upload's element.
private struct ImageGridTile: View {
    let tile: TranscriptRow.ImageGrid.Tile
    let windowState: ChatWindowState

    private static let searchMarkWidth: CGFloat = 3

    var body: some View {
        switch tile {
        case let .message(row):
            let message = row.message
            let reactionActions = windowState.reactionActions(for: row)
            AllReactionsPopover(
                reactions: row.reactions, actions: reactionActions, isPresented: windowState.listsAllReactions(on: message)
            ) { listAllReactions in
                AttachmentView(
                    attachment: message.attachments[0], isOutgoing: message.isOutgoing,
                    loadsIncomingImageOnSight: row.loadsIncomingImagesOnSight, isInEncryptedMessage: message.isEncrypted,
                    sentFile: row.sentFiles[message.attachments[0].id], fillsFrame: true
                )
                .overlay {
                    TransferSlotView(
                        status: row.transferStatus, metadata: nil, isOutgoing: message.isOutgoing,
                        stopTransfer: { Task { await windowState.cancelTransfer(id: message.id) } },
                        retryTransfer: row.canRetry ? { Task { await windowState.retryTransfer(id: message.id) } } : nil,
                        layout: .tile
                    )
                }
                .overlay {
                    if let searchMatch = row.searchMatch {
                        // Rounded only where the tile meets a corner of the grid.
                        ConcentricRectangle()
                            .stroke(Color.yellow.opacity(searchMatch.isCurrent ? 0.9 : 0.5), lineWidth: Self.searchMarkWidth)
                            .padding(Self.searchMarkWidth / 2)
                    }
                }
                .overlay(alignment: .bottom) {
                    ImageFooterLayout(hasTime: row.showsRunTime) {
                        if !row.reactions.isEmpty {
                            ReactionChips(reactions: row.reactions, actions: reactionActions, place: .image, listAll: listAllReactions)
                        }
                        if row.showsRunTime {
                            ImageTimeStrip(message: message, sendState: row.sendState)
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("message-bubble-\(message.id)")
            .modifier(MessageHoverArea(row: row, windowState: windowState, isTile: true))
        case let .sendingFile(id, file):
            AttachmentView(
                attachment: file.attachment(id: id), isOutgoing: true, loadsIncomingImageOnSight: false,
                isInEncryptedMessage: false, sentFile: nil, fillsFrame: true
            )
            .overlay {
                TransferSlotView(
                    status: file.status, metadata: nil, isOutgoing: true,
                    stopTransfer: file.canStop ? { Task { await windowState.cancelTransfer(id: id) } } : nil,
                    retryTransfer: file.canRetry ? { Task { await windowState.retryTransfer(id: id) } } : nil,
                    removeTransfer: file.canRemove ? { windowState.removeTransfer(id: id) } : nil,
                    layout: .tile
                )
            }
            .containerAccessibilityIdentifier("sending-file-row")
        }
    }
}
