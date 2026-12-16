import DuckoCore
import SwiftUI

/// Consecutive images in a run of files, as a grid of square tiles in one bubble, two to a line. With an odd count, the
/// first spans its line. Each tile is still its own message, with its own menu, or its own upload, and carries its
/// transfer's state and buttons while that is under way or failed. A grid that ends its run carries the run's time over
/// its last tile.
struct ImageGridRow: View {
    let grid: TranscriptRow.ImageGrid
    let windowState: ChatWindowState

    private var lastMessage: TranscriptRow.Message? {
        guard case let .message(message) = grid.tiles.last else { return nil }
        return message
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
                Spacer(minLength: 60)
            } else if let lastMessage, lastMessage.position.isLastInGroup {
                SenderAvatarView(windowState: windowState, nickname: lastMessage.message.fromJID)
            } else {
                Color.clear
                    .frame(width: AvatarView.defaultSize, height: AvatarView.defaultSize)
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
                .clipShape(.rect(cornerRadius: 8))
                .overlay(alignment: .bottomTrailing) {
                    if grid.fileGroup.isLastInGroup, let lastMessage, TransferStatus.isSettled(lastMessage.transferStatus) {
                        ImageTimeStrip(message: lastMessage.message)
                    }
                }
                .modifier(BubbleChrome(isOutgoing: isOutgoing, groupPosition: grid.fileGroup))
            }
            // The grid takes the width it is offered before the spacer takes the rest.
            .layoutPriority(1)

            if !isOutgoing { Spacer(minLength: 60) }
        }
        .opacity(windowState.showsEditedMessage ? 0.45 : 1)
    }
}

/// One image of a grid: its message's own element and menu, or an upload's element.
private struct ImageGridTile: View {
    let tile: TranscriptRow.ImageGrid.Tile
    let windowState: ChatWindowState

    var body: some View {
        switch tile {
        case let .message(row):
            let message = row.message
            AttachmentView(
                attachment: message.attachments[0], isOutgoing: message.isOutgoing,
                loadsIncomingImageOnSight: row.loadsIncomingImagesOnSight, isInEncryptedMessage: message.isEncrypted,
                fillsFrame: true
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
                    Rectangle()
                        .strokeBorder(Color.yellow.opacity(searchMatch.isCurrent ? 0.9 : 0.5), lineWidth: 3)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("message-bubble-\(message.id)")
            .contextMenu {
                MessageContextMenu(message: message, windowState: windowState)
            }
        case let .sendingFile(id, file):
            AttachmentView(
                attachment: file.attachment(id: id), isOutgoing: true, loadsIncomingImageOnSight: false,
                isInEncryptedMessage: false, fillsFrame: true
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
