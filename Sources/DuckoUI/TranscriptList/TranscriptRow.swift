import DuckoCore
import Foundation

/// One row of a transcript list, as a value. A hosted row takes what decides its height from it. Two equal rows are
/// therefore equally tall at one width, which is what lets a measured height be kept for as long as the row's value
/// does not change.
struct TranscriptRow: Identifiable, Equatable {
    struct Message: Equatable {
        let message: ChatMessage
        let position: MessagePosition
        let isGroupchat: Bool
        /// Whether the day's date is drawn above the row.
        let startsDay: Bool
        /// Whether the line that tells new messages from seen ones is drawn above the row, with the day's date in it when
        /// the row starts one.
        var startsNewMessages = false
        let replyQuote: ReplyQuote?
        var reactions: [Reaction] = []
        /// Whether all reactions are listed, as "+N" opens them, which keeps the row's height when the last one goes.
        var listsAllReactions = false
        let linkPreview: LinkPreview?
        /// The files the user uploaded with the message that stand for their links, by attachment id. A picture is drawn
        /// from its file at another height than from its link.
        var sentFiles: [UUID: SentFile] = [:]
        let transferStatus: TransferStatus?
        let sendState: ChatMessage.SendState?
        /// Who a `/me` line names.
        let actionSenderName: String
        let loadsIncomingImagesOnSight: Bool
        /// Set on a row a search found.
        let searchMatch: SearchMatch?
        /// The text being typed into the message's bubble while the user edits it, and nil otherwise. The row grows
        /// with it.
        let editText: String?
        /// Whether the row offers to send its file directly again, after its transfer failed.
        var canRetry = false
        /// Where the row stands in a run of files drawn as one bubble, or nil outside one.
        var fileGroup: MessagePosition?
        /// Whether the row shows the time of its run of files, which one of the run's messages shows for all of them.
        var showsRunTime = false
        /// What the call the message stands for is doing, or nil once it is over.
        var callStatus: CallStatus?
        /// What the row tells about the user's camera or screen in that call.
        var callNotice: CallNotice?
    }

    struct SearchMatch: Equatable {
        /// The text searched for, whose occurrences the row highlights.
        let query: String
        let isCurrent: Bool
    }

    struct ReplyQuote: Equatable {
        let senderName: String
        let previewText: String
    }

    /// One emoji on a message, with everyone who has it there.
    struct Reaction: Equatable, Identifiable {
        /// What all spellings of the emoji share.
        let id: String
        let emoji: String
        /// The people's names, the user's own "You" first.
        let people: [String]
        /// Whether the user is among the people.
        let isOwn: Bool
    }

    /// A file the contact is sending right now. The row's id is the transfer's.
    struct ReceivingFile: Equatable {
        let fileName: String
        let fileSize: Int64
        let status: TransferStatus
        /// Whether the row offers to stop the transfer. Only a file sent directly can be stopped, not one downloaded from a link.
        let canStop: Bool
    }

    /// A file being uploaded, which stands in for its message until the message is stored. The row's id is the
    /// transfer's.
    struct SendingFile: Equatable {
        let fileName: String
        let fileSize: Int64
        let fileURL: URL?
        let mimeType: String?
        let startedAt: Date
        let status: TransferStatus?
        let canStop: Bool
        let canRetry: Bool
        let canRemove: Bool
        /// Whether the row starts a group of the user's messages, as its stored message will once it takes the row's
        /// place.
        var startsGroup = true
        var fileGroup: MessagePosition?

        /// The file as the bubble shows it: the local file, which previews it as the uploaded one will.
        func attachment(id: UUID) -> Attachment {
            var attachment = fileURL.map { Attachment.locallySaved(id: id, fileURL: $0, mimeType: mimeType, fileSize: fileSize) }
                ?? Attachment(id: id, url: "", mimeType: mimeType, fileName: fileName, fileSize: fileSize)
            attachment.fileName = fileName
            return attachment
        }
    }

    /// Consecutive images in a run of files, drawn as one grid in one bubble. Each tile stays its own message or
    /// upload. The row's id is its first tile's.
    struct ImageGrid: Equatable {
        enum Tile: Equatable {
            case message(Message)
            /// `id` is the transfer's.
            case sendingFile(id: UUID, SendingFile)

            var id: UUID {
                switch self {
                case let .message(message): message.message.id
                case let .sendingFile(id, _): id
                }
            }

            var attachmentID: UUID {
                switch self {
                case let .message(message): message.message.attachments[0].id
                case let .sendingFile(id, _): id
                }
            }

            var fileGroup: MessagePosition? {
                switch self {
                case let .message(message): message.fileGroup
                case let .sendingFile(_, file): file.fileGroup
                }
            }
        }

        let tiles: [Tile]

        /// The first tile's message, which the day's date goes by, or nil for an upload.
        var firstMessage: Message? {
            guard case let .message(message) = tiles.first else { return nil }
            return message
        }

        /// Whether the grid starts a group of its sender's messages, as its first tile does.
        var startsGroup: Bool {
            switch tiles.first {
            case let .message(message): message.position.isFirstInGroup
            case let .sendingFile(_, file): file.startsGroup
            case nil: true
            }
        }

        /// Where the grid stands in its run of files.
        var fileGroup: MessagePosition {
            MessagePosition(
                isFirstInGroup: tiles.first?.fileGroup?.isFirstInGroup ?? true,
                isLastInGroup: tiles.last?.fileGroup?.isLastInGroup ?? true
            )
        }
    }

    enum Kind: Equatable {
        case message(Message)
        /// `startsDay` says whether the day's date is drawn above the row.
        case note(TimelineNote, contactName: String, startsDay: Bool)
        case sendingFile(SendingFile)
        case imageGrid(ImageGrid)
        case receivingFile(ReceivingFile)
        /// Stands above the oldest loaded message while there is history left to load.
        case topSlot(isLoading: Bool)
    }

    static let topSlotID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))

    let id: UUID
    let kind: Kind

    /// Whether the line that tells new messages from seen ones is drawn above the row.
    var startsNewMessages: Bool {
        switch kind {
        case let .message(message): message.startsNewMessages
        case let .imageGrid(grid): grid.firstMessage?.startsNewMessages == true
        case .note, .sendingFile, .receivingFile, .topSlot: false
        }
    }

    /// Whether the row is the one with `id`, or holds it as a tile.
    func holds(_ id: UUID) -> Bool {
        guard id != self.id else { return true }
        guard case let .imageGrid(grid) = kind else { return false }
        return grid.tiles.contains { $0.id == id }
    }
}
