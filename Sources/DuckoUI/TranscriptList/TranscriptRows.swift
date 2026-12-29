import DuckoCore
import Foundation

/// Builds a transcript's rows from what its owner holds. Pure, so equal inputs give equal rows.
enum TranscriptRows {
    /// What the rows say about the conversation as a whole.
    struct Details {
        var isGroupchat = false
        /// The chat's name, which a note and a file waiting to be accepted name the contact by.
        var displayName = ""
        /// The contact's name in the contact list, for a chat with someone who is in it.
        var contactName: String?
        /// What your own `/me` lines call you.
        var ownName = ""
        var searchResults: Set<UUID> = []
        /// The text the search results were found for.
        var searchQuery = ""
        var currentSearchResult: UUID?
        /// Whether there is history left to load, once the first load has finished.
        var showsTopSlot = false
        var isLoadingOlder = false
        /// The message above which the line that tells new messages from seen ones is drawn.
        var newMessagesStart: UUID?
        /// The message the user edits, and the text typed into its bubble.
        var editing: (id: UUID, text: String)?
        /// The message whose reactions are all listed.
        var listedMessageID: UUID?
        /// What the open calls are doing, by the ids of the messages that stand for them.
        var callStatuses: [UUID: CallStatus] = [:]
        /// What there is to tell about the user's camera or screen in them, unless the video window tells it.
        var callNotices: [UUID: CallNotice] = [:]
        /// How the call that ended last went, by its message's id. Its row tells that at once, before the message does.
        var lastEndedCall: (id: UUID, record: CallRecord)?
    }

    /// What a chat's rows draw from its transfers.
    struct Transfers {
        /// Every transfer, among which a file sent directly finds its own by its message's id.
        var all: [FileTransferService.ActiveTransfer] = []
        /// The chat's uploads.
        var sending: [FileTransferService.ActiveTransfer] = []
        /// The files the chat's contact is sending right now.
        var receiving: [FileTransferService.ActiveTransfer] = []
        /// Whether an attempt to send a file runs, by its row's id.
        var isRunning: (UUID) -> Bool = { _ in false }
    }

    /// The top slot, one row per timeline item, then the files being uploaded, then the files being received.
    /// Consecutive images in a run of files share one row.
    static func chat(
        items: [TimelineItem],
        details chat: Details,
        transfers: Transfers,
        liveSendState: (UUID) -> ChatService.LiveSendState?,
        linkPreview: (ChatMessage) -> LinkPreview?,
        sentFiles: [UUID: SentFile] = [:]
    ) -> [TranscriptRow] {
        let (sending, replacedIDs) = shownUploads(transfers.sending, loadedIn: items)
        let items = items.filter { item in
            guard case let .message(message) = item else { return true }
            return !replacedIDs.contains(message.id)
        }
        let positions = computeMessagePositions(items, newMessagesStart: chat.newMessagesStart)
        let fileGroups = fileGroupPositions(items, sending: sending, details: chat)
        let messagesByReference = messagesByReference(in: items)
        let transfersByID = Dictionary(transfers.all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // In a one-to-one chat with someone in your contact list, their photos load on sight. Anyone else's wait for a
        // click, so a stranger's image is not fetched merely by being shown.
        let loadsIncomingImagesOnSight = !chat.isGroupchat && chat.contactName != nil

        var rows: [TranscriptRow] = []
        if chat.showsTopSlot {
            rows.append(TranscriptRow(id: TranscriptRow.topSlotID, kind: .topSlot(isLoading: chat.isLoadingOlder)))
        }
        for (index, item) in items.enumerated() {
            let isFirstOfDay = startsDay(at: index, in: items)
            switch item {
            case let .message(message):
                let replied = message.replyToID.flatMap { messagesByReference[$0] }?.last { $0.isQuoted(by: message) }
                rows.append(TranscriptRow(id: message.id, kind: .message(TranscriptRow.Message(
                    message: shown(message, isReplyFound: replied != nil, chat: chat),
                    position: positions[message.id] ?? MessagePosition(isFirstInGroup: true, isLastInGroup: true),
                    isGroupchat: chat.isGroupchat,
                    startsDay: isFirstOfDay,
                    startsNewMessages: message.id == chat.newMessagesStart,
                    replyQuote: replied.map { replyQuote(of: $0, contactName: chat.contactName) },
                    reactions: reactions(on: message, contactName: chat.contactName),
                    listsAllReactions: message.id == chat.listedMessageID,
                    linkPreview: linkPreview(message),
                    sentFiles: message.sentFiles(among: sentFiles),
                    transferStatus: .resolve(for: message, transfer: transfersByID[message.id], recipientName: chat.displayName),
                    sendState: message.sendState(live: liveSendState(message.id)),
                    actionSenderName: actionSenderName(of: message, chat: chat),
                    loadsIncomingImagesOnSight: loadsIncomingImagesOnSight,
                    searchMatch: searchMatch(of: message, details: chat),
                    editText: chat.editing.flatMap { $0.id == message.id ? $0.text : nil },
                    canRetry: canRetry(message, transfer: transfersByID[message.id], isRunning: transfers.isRunning(message.id)),
                    fileGroup: fileGroups[message.id],
                    callStatus: chat.callStatuses[message.id],
                    callNotice: chat.callNotices[message.id]
                ))))
            case let .note(note):
                rows.append(TranscriptRow(id: note.id, kind: .note(note, contactName: chat.displayName, startsDay: isFirstOfDay)))
            }
        }
        let startingGroups = uploadsStartingGroups(sending, after: items.last)
        rows += sending.map {
            sendingRow($0, isRunning: transfers.isRunning($0.id), startsGroup: startingGroups.contains($0.id), fileGroup: fileGroups[$0.id])
        }
        return gridImages(in: markingRunTimes(in: rows)) + transfers.receiving.map(receivingRow)
    }

    /// The message as its row draws it.
    private static func shown(_ message: ChatMessage, isReplyFound: Bool, chat: Details) -> ChatMessage {
        // A reply's body keeps its quote only when the answered message is not found to draw as `replyQuote`.
        var shown = isReplyFound ? message.hidingReplyFallback() : message.showingReplyFallback()
        if let ended = chat.lastEndedCall, ended.id == message.id, message.call?.isOpen == true {
            shown.call = ended.record
        }
        return shown
    }

    /// Marks the message that shows each run's time: the run's last one that has settled, unless a file after it is still
    /// under way. A failed file is passed over, since its slot shows the failure in place of a time.
    private static func markingRunTimes(in rows: [TranscriptRow]) -> [TranscriptRow] {
        var rows = rows
        var seeksCarrier = false
        for index in rows.indices.reversed() {
            let fileGroup: MessagePosition?
            let status: TransferStatus?
            switch rows[index].kind {
            case let .message(message):
                fileGroup = message.fileGroup
                status = message.transferStatus
            case let .sendingFile(file):
                fileGroup = file.fileGroup
                status = file.status
            case .note, .imageGrid, .receivingFile, .topSlot:
                continue
            }
            guard let fileGroup else { continue }
            if fileGroup.isLastInGroup { seeksCarrier = true }
            guard seeksCarrier else { continue }
            if case .failed = status { continue }
            seeksCarrier = false
            if case var .message(message) = rows[index].kind, TransferStatus.isSettled(status) {
                message.showsRunTime = true
                rows[index] = TranscriptRow(id: rows[index].id, kind: .message(message))
            }
        }
        return rows
    }

    /// Draws two or more consecutive images of one run of files as a grid row.
    private static func gridImages(in rows: [TranscriptRow]) -> [TranscriptRow] {
        var result: [TranscriptRow] = []
        var tiles: [TranscriptRow.ImageGrid.Tile] = []
        var tileRows: [TranscriptRow] = []
        func flush() {
            if tiles.count > 1 {
                result.append(TranscriptRow(id: tiles[0].id, kind: .imageGrid(TranscriptRow.ImageGrid(tiles: tiles))))
            } else {
                result += tileRows
            }
            tiles = []
            tileRows = []
        }
        for row in rows {
            guard let tile = gridTile(row) else {
                flush()
                result.append(row)
                continue
            }
            // A tile that starts a run starts a grid.
            if tile.fileGroup?.isFirstInGroup == true {
                flush()
            }
            tiles.append(tile)
            tileRows.append(row)
        }
        flush()
        return result
    }

    /// The row as a grid's tile: a lone image in a run of files, with nothing to report beside it that a tile could not
    /// show over itself. One that may not have been sent still becomes a tile, since the grid carries that mark.
    private static func gridTile(_ row: TranscriptRow) -> TranscriptRow.ImageGrid.Tile? {
        switch row.kind {
        case let .message(message):
            guard message.fileGroup != nil, message.message.isSingleImage else { return nil }
            // A tile has no room beside it for the mark of a failed send.
            if TransferStatus.marksFailureBeside(message.message, status: message.transferStatus) { return nil }
            return .message(message)
        case let .sendingFile(file):
            guard file.fileGroup != nil, file.attachment(id: row.id).isImage else { return nil }
            return .sendingFile(id: row.id, file)
        case .note, .imageGrid, .receivingFile, .topSlot:
            return nil
        }
    }

    private static func sendingRow(
        _ transfer: FileTransferService.ActiveTransfer, isRunning: Bool, startsGroup: Bool, fileGroup: MessagePosition?
    ) -> TranscriptRow {
        let hasFailed = if case .failed = transfer.state { true } else { false }
        return TranscriptRow(id: transfer.id, kind: .sendingFile(TranscriptRow.SendingFile(
            fileName: transfer.fileName,
            fileSize: transfer.fileSize,
            fileURL: transfer.fileURL,
            mimeType: transfer.mimeType,
            startedAt: transfer.startedAt,
            status: .sending(transfer, isRunning: isRunning),
            canStop: !hasFailed && !transfer.isSendingMessage,
            canRetry: hasFailed && !isRunning,
            canRemove: hasFailed && !isRunning,
            startsGroup: startsGroup,
            fileGroup: fileGroup
        )))
    }

    private static func receivingRow(_ transfer: FileTransferService.ActiveTransfer) -> TranscriptRow {
        TranscriptRow(id: transfer.id, kind: .receivingFile(TranscriptRow.ReceivingFile(
            fileName: transfer.fileName,
            fileSize: transfer.fileSize,
            status: .receiving(transfer),
            canStop: transfer.isUnderwayDirectTransfer
        )))
    }

    /// Runs of files drawn as one bubble, the uploads after the timeline.
    private static func fileGroupPositions(
        _ items: [TimelineItem], sending: [FileTransferService.ActiveTransfer], details: Details
    ) -> [UUID: MessagePosition] {
        computeFileGroupPositions(items.map { item in
            switch item {
            case let .message(message): .message(message)
            case .note: .note
            }
        } + sending.map { .sendingFile(id: $0.id, startedAt: $0.startedAt) }, newMessagesStart: details.newMessagesStart, listedMessageID: details.listedMessageID)
    }

    /// The loaded messages by the id a reply names them by.
    private static func messagesByReference(in items: [TimelineItem]) -> [String: [ChatMessage]] {
        var messagesByReference: [String: [ChatMessage]] = [:]
        for case let .message(message) in items {
            if let reference = message.replyReference {
                messagesByReference[reference, default: []].append(message)
            }
        }
        return messagesByReference
    }

    /// One row per timeline item of a day in the History window, which shows no reply quotes and no link previews.
    static func history(
        items: [TimelineItem],
        positions: [UUID: MessagePosition],
        details: Details,
        transfers: [FileTransferService.ActiveTransfer],
        liveSendState: (UUID) -> ChatService.LiveSendState?,
        sentFiles: [UUID: SentFile] = [:]
    ) -> [TranscriptRow] {
        let transfersByID = Dictionary(transfers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return items.map { item in
            switch item {
            case let .message(message):
                TranscriptRow(id: message.id, kind: .message(TranscriptRow.Message(
                    message: message.showingReplyFallback(),
                    position: positions[message.id] ?? MessagePosition(isFirstInGroup: true, isLastInGroup: true),
                    isGroupchat: details.isGroupchat,
                    startsDay: false,
                    replyQuote: nil,
                    reactions: reactions(on: message, contactName: details.contactName),
                    linkPreview: nil,
                    sentFiles: message.sentFiles(among: sentFiles),
                    transferStatus: .resolve(for: message, transfer: transfersByID[message.id], recipientName: details.displayName),
                    sendState: message.sendState(live: liveSendState(message.id)),
                    actionSenderName: actionSenderName(of: message, chat: details),
                    loadsIncomingImagesOnSight: false,
                    searchMatch: searchMatch(of: message, details: details),
                    editText: nil
                )))
            case let .note(note):
                TranscriptRow(id: note.id, kind: .note(note, contactName: details.displayName, startsDay: false))
            }
        }
    }

    /// The uploads that show as rows of their own, and the ids of the loaded messages their rows stand in for: a
    /// running upload shows until its stored message is loaded, a completed one never, and a failed one always, in place
    /// of the message its attempt stored and took back.
    private static func shownUploads(
        _ transfers: [FileTransferService.ActiveTransfer], loadedIn items: [TimelineItem]
    ) -> (shown: [FileTransferService.ActiveTransfer], replacedIDs: Set<UUID>) {
        var loadedIDs: Set<UUID> = []
        for case let .message(message) in items {
            loadedIDs.insert(message.id)
        }
        var shown: [FileTransferService.ActiveTransfer] = []
        var replacedIDs: Set<UUID> = []
        for transfer in transfers {
            switch transfer.state {
            case .requestingSlot, .uploading:
                if transfer.messageID.map({ !loadedIDs.contains($0) }) ?? true {
                    shown.append(transfer)
                }
            case .failed:
                shown.append(transfer)
                if let messageID = transfer.messageID {
                    replacedIDs.insert(messageID)
                }
            case .completed, .negotiating, .connectingTransport, .transferring, .awaitingAcceptance, .completedTransfer, .received:
                break
            }
        }
        return (shown, replacedIDs)
    }

    /// A file this account sent directly can be sent again while no attempt for it runs: once its failure is stored and
    /// no transfer is under way, or once its transfer failed, since a retried message's loaded copy may no longer carry
    /// the failure.
    private static func canRetry(_ message: ChatMessage, transfer: FileTransferService.ActiveTransfer?, isRunning: Bool) -> Bool {
        guard !isRunning, message.directlySentFileURL != nil else { return false }
        if case .failed = transfer?.state { return true }
        return message.errorText != nil && transfer?.isUnderwayDirectTransfer != true
    }

    /// Only a row a search found carries the query, so a new keyword leaves every other row's value as it was.
    private static func searchMatch(of message: ChatMessage, details: Details) -> TranscriptRow.SearchMatch? {
        guard details.searchResults.contains(message.id) else { return nil }
        return TranscriptRow.SearchMatch(query: details.searchQuery, isCurrent: message.id == details.currentSearchResult)
    }

    private static func replyQuote(of message: ChatMessage, contactName: String?) -> TranscriptRow.ReplyQuote {
        TranscriptRow.ReplyQuote(
            senderName: message.isOutgoing ? "You" : message.incomingSenderName(contactName: contactName),
            previewText: message.isRetracted ? ChatMessage.retractedNotice : message.hidingReplyFallback().previewText
        )
    }

    private static func reactions(on message: ChatMessage, contactName: String?) -> [TranscriptRow.Reaction] {
        message.shownReactions.map { shown in
            let others = shown.people.filter { !$0.isOwn }.map { message.reactorName($0, contactName: contactName) }
            return TranscriptRow.Reaction(id: shown.id, emoji: shown.emoji, people: (shown.isOwn ? ["You"] : []) + others, isOwn: shown.isOwn)
        }
    }

    private static func startsDay(at index: Int, in items: [TimelineItem]) -> Bool {
        guard index > 0 else { return true }
        return !Calendar.current.isDate(items[index].timestamp, inSameDayAs: items[index - 1].timestamp)
    }

    private static func actionSenderName(of message: ChatMessage, chat: Details) -> String {
        // A message you sent usually stores the recipient or the room rather than you.
        if message.isOutgoing {
            return chat.ownName
        }
        return message.incomingSenderName(contactName: chat.contactName)
    }
}
