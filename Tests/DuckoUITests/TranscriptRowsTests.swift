import DuckoCore
import Foundation
import Testing
@testable import DuckoUI

struct TranscriptRowsTests {
    private let conversationID = UUID()
    private let accountID = UUID()
    /// Midday, so that messages minutes apart share a day in any time zone.
    private let start = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_700_000_000))!

    private func message(at offset: TimeInterval, body: String = "hello", isOutgoing: Bool = false, localFile: Bool = false) -> ChatMessage {
        ChatMessage(
            id: UUID(), conversationID: conversationID, stanzaID: UUID().uuidString, fromJID: "bob@example.com", body: body,
            timestamp: start.addingTimeInterval(offset), isOutgoing: isOutgoing, isDelivered: false, isEdited: false, type: "chat",
            attachments: localFile ? [.locallySaved(id: UUID(), fileURL: URL(fileURLWithPath: "/tmp/notes.txt"))] : []
        )
    }

    private func rows(
        _ messages: [ChatMessage],
        chat: TranscriptRows.Details = TranscriptRows.Details(),
        transfers: [FileTransferService.ActiveTransfer] = [],
        previews: [UUID: LinkPreview] = [:]
    ) -> [TranscriptRow] {
        TranscriptRows.chat(
            items: messages.map(TimelineItem.message), details: chat,
            transfers: transfers, receivingTransfers: [], linkPreview: { previews[$0.id] }
        )
    }

    /// The indices at which two row lists of one length differ.
    private func changed(_ old: [TranscriptRow], _ new: [TranscriptRow]) -> [Int] {
        old.indices.filter { old[$0] != new[$0] }
    }

    @Test func `equal inputs give equal rows`() {
        let messages = (0 ..< 5).map { message(at: TimeInterval($0 * 10)) }

        #expect(rows(messages) == rows(messages))
    }

    @Test func `a prepend changes only the row that was first`() {
        let messages = (0 ..< 5).map { message(at: TimeInterval($0 * 10)) }
        let before = rows(messages)

        let after = rows([message(at: -10)] + messages)

        // It no longer starts the day, nor its group.
        #expect(changed(before, Array(after.dropFirst())) == [0])
    }

    @Test func `an append changes only the row that was last`() {
        let messages = (0 ..< 5).map { message(at: TimeInterval($0 * 10)) }
        let before = rows(messages)

        let after = rows(messages + [message(at: 60)])

        #expect(changed(before, Array(after.dropLast())) == [4])
    }

    @Test func `a link preview arriving changes exactly its message's row`() {
        let messages = (0 ..< 5).map { message(at: TimeInterval($0 * 10)) }
        let preview = LinkPreview(url: "https://example.com", title: "Example", fetchedAt: Date())

        #expect(changed(rows(messages), rows(messages, previews: [messages[2].id: preview])) == [2])
    }

    @Test func `a transfer's progress changes exactly its message's row`() {
        var messages = (0 ..< 5).map { message(at: TimeInterval($0 * 10)) }
        messages[3] = message(at: 30, body: "", isOutgoing: true, localFile: true)
        let transfer = { (progress: Double) in
            FileTransferService.ActiveTransfer(
                id: messages[3].id, accountID: accountID, fileName: "notes.txt", fileSize: 3,
                state: .transferring(progress: progress), method: .jingle
            )
        }

        #expect(changed(rows(messages, transfers: [transfer(0.2)]), rows(messages, transfers: [transfer(0.6)])) == [3])
    }

    @Test func `a search result changes exactly its message's row`() {
        let messages = (0 ..< 5).map { message(at: TimeInterval($0 * 10)) }
        var chat = TranscriptRows.Details()
        chat.searchResults = [messages[1].id]

        #expect(changed(rows(messages), rows(messages, chat: chat)) == [1])
    }

    @Test func `only rows a search found carry its query, and only the current one is marked current`() {
        let messages = (0 ..< 4).map { message(at: TimeInterval($0 * 10)) }
        var found = TranscriptRows.Details()
        found.searchResults = [messages[1].id, messages[3].id]
        found.searchQuery = "needle"
        found.currentSearchResult = messages[3].id
        var other = found
        other.searchQuery = "haystack"

        let matches = rows(messages, chat: found).map { row -> TranscriptRow.SearchMatch? in
            guard case let .message(message) = row.kind else { return nil }
            return message.searchMatch
        }
        #expect(matches == [
            nil, TranscriptRow.SearchMatch(query: "needle", isCurrent: false),
            nil, TranscriptRow.SearchMatch(query: "needle", isCurrent: true)
        ])
        // A new keyword re-measures the rows it was found in and no others.
        #expect(changed(rows(messages, chat: found), rows(messages, chat: other)) == [1, 3])
    }

    @Test func `only the edited message's row carries the edit's text, and History rows none`() {
        let messages = (0 ..< 3).map { message(at: TimeInterval($0 * 10), isOutgoing: true) }
        var chat = TranscriptRows.Details()
        chat.editing = (messages[1].id, "Fixed")

        let editTexts = rows(messages, chat: chat).map { row -> String? in
            guard case let .message(message) = row.kind else { return nil }
            return message.editText
        }
        let historyEditTexts = TranscriptRows.history(items: messages.map(TimelineItem.message), positions: [:], details: chat, transfers: [])
            .map { row -> String? in
                guard case let .message(message) = row.kind else { return nil }
                return message.editText
            }

        #expect(editTexts == [nil, "Fixed", nil])
        #expect(historyEditTexts == [nil, nil, nil])
    }

    @Test func `the top slot stands above the messages while there is history left to load`() {
        let messages = (0 ..< 3).map { message(at: TimeInterval($0 * 10)) }
        var chat = TranscriptRows.Details()
        #expect(rows(messages, chat: chat).map(\.id) == messages.map(\.id))

        chat.showsTopSlot = true
        #expect(rows(messages, chat: chat).first == TranscriptRow(id: TranscriptRow.topSlotID, kind: .topSlot(isLoading: false)))

        chat.isLoadingOlder = true
        #expect(rows(messages, chat: chat).first?.kind == .topSlot(isLoading: true))
    }

    @Test func `a note that is the first item of a day carries the date, and the message after it does not`() {
        let nextDay: TimeInterval = 86400
        let note = TimelineNote(conversationID: conversationID, timestamp: start.addingTimeInterval(nextDay), kind: .encryptionEnabledByContact)
        let items: [TimelineItem] = [.message(message(at: 0)), .note(note), .message(message(at: nextDay + 10))]

        let rows = TranscriptRows.chat(
            items: items, details: TranscriptRows.Details(),
            transfers: [], receivingTransfers: [], linkPreview: { _ in nil }
        )

        guard case let .note(_, _, noteStartsDay) = rows[1].kind, case let .message(after) = rows[2].kind else {
            Issue.record("Expected a note row and a message row")
            return
        }
        #expect(noteStartsDay)
        #expect(!after.startsDay)
    }

    struct ImageChat {
        let isGroupchat: Bool
        let contactName: String?
        let loadsOnSight: Bool
    }

    @Test(arguments: [
        ImageChat(isGroupchat: false, contactName: "Bob", loadsOnSight: true),
        ImageChat(isGroupchat: false, contactName: nil, loadsOnSight: false),
        ImageChat(isGroupchat: true, contactName: "Bob", loadsOnSight: false)
    ])
    func `incoming images load on sight only in a one-to-one chat with a contact`(chat: ImageChat) {
        let details = TranscriptRows.Details(isGroupchat: chat.isGroupchat, contactName: chat.contactName)

        guard case let .message(row) = rows([message(at: 0)], chat: details)[0].kind else {
            Issue.record("Expected a message row")
            return
        }
        #expect(row.loadsIncomingImagesOnSight == chat.loadsOnSight)
    }

    @Test func `a file waiting to be accepted names the chat, and one being received stands after the messages with its rate`() {
        let sent = message(at: 0, body: "", isOutgoing: true, localFile: true)
        let transfer = { (id: UUID, state: FileTransferService.TransferState, direction: FileTransferService.TransferDirection) in
            FileTransferService.ActiveTransfer(
                id: id, accountID: accountID, fileName: "notes.txt", fileSize: 3, state: state, method: .jingle, direction: direction
            )
        }
        var receiving = transfer(UUID(), .transferring(progress: 0.5), .incoming)
        let rate = TransferRate(bytesPerSecond: 38000, bytesTransferred: 1, totalBytes: 3)
        receiving.rate = rate

        let rows = TranscriptRows.chat(
            items: [.message(sent)], details: TranscriptRows.Details(displayName: "Bob"),
            transfers: [transfer(sent.id, .negotiating, .outgoing)], receivingTransfers: [receiving], linkPreview: { _ in nil }
        )

        guard case let .message(row) = rows[0].kind else {
            Issue.record("Expected a message row")
            return
        }
        #expect(row.transferStatus == .waiting(recipient: "Bob"))
        #expect(rows.last == TranscriptRow(id: receiving.id, kind: .receivingFile(
            TranscriptRow.ReceivingFile(fileName: "notes.txt", fileSize: 3, status: .receiving(progress: 0.5, rate: rate), canStop: true)
        )))
    }

    @Test(arguments: [
        (FileTransferService.TransferMethod.jingle, true),
        (.httpUpload, false)
    ] as [(FileTransferService.TransferMethod, Bool)])
    func `only a file being received directly can be stopped from its row`(method: FileTransferService.TransferMethod, canStop: Bool) {
        let receiving = FileTransferService.ActiveTransfer(
            id: UUID(), accountID: accountID, fileName: "notes.txt", fileSize: 3,
            state: .transferring(progress: 0.5), method: method, direction: .incoming
        )

        let rows = TranscriptRows.chat(
            items: [], details: TranscriptRows.Details(), transfers: [], receivingTransfers: [receiving], linkPreview: { _ in nil }
        )

        guard case let .receivingFile(file) = rows.last?.kind else {
            Issue.record("Expected a receiving-file row")
            return
        }
        #expect(file.canStop == canStop)
    }

    @Test func `a reply carries its quote only while the quoted message is loaded`() {
        let quoted = message(at: 0, body: "the original")
        var reply = message(at: 10, body: "> the original\nthe reply")
        reply.replyToID = quoted.stanzaID
        reply.replyFallbackRange = 0 ..< 15
        reply.htmlBody = "<em>the reply</em>"

        let withQuoted = rows([quoted, reply])
        let withoutQuoted = rows([reply])
        let withContact = rows([quoted, reply], chat: TranscriptRows.Details(contactName: "Bob"))

        guard case let .message(loaded) = withQuoted[1].kind, case let .message(alone) = withoutQuoted[0].kind,
              case let .message(named) = withContact[1].kind else {
            Issue.record("Expected message rows")
            return
        }
        #expect(loaded.replyQuote == TranscriptRow.ReplyQuote(senderName: "bob@example.com", previewText: "the original"))
        #expect(alone.replyQuote == nil)
        #expect(named.replyQuote == TranscriptRow.ReplyQuote(senderName: "Bob", previewText: "the original"))
        // The reply's own quote of the message shows only while the message is not shown as the quote.
        #expect(loaded.message.body == "the reply")
        #expect(loaded.message.htmlBody == "<em>the reply</em>")
        #expect(alone.message.body == "> the original\nthe reply")
        #expect(alone.message.htmlBody == "&gt; the original<br><em>the reply</em>")
    }

    /// A 1:1 chat stores both messages under the contact's address, a room's private chat under the occupant's nickname.
    @Test(arguments: [
        ("bob@example.com", "bob@example.com/phone", false), ("bob@example.com", "alice@example.com", true),
        ("bob", "room@conference.example.com/bob", false), ("bob", "room@conference.example.com/alice", true)
    ])
    func `a reply quotes the message of the author it names, among messages with one id`(sender: String, author: String, quotesOwnMessage: Bool) {
        var theirs = message(at: 0, body: "theirs")
        var own = message(at: 10, body: "own", isOutgoing: true)
        theirs.stanzaID = "shared"
        own.stanzaID = "shared"
        theirs.fromJID = sender
        own.fromJID = sender
        var reply = message(at: 20, body: "the reply")
        reply.replyToID = "shared"
        reply.replyToJID = author

        guard case let .message(row) = rows([theirs, own, reply])[2].kind else {
            Issue.record("Expected a message row")
            return
        }

        #expect(row.replyQuote?.previewText == (quotesOwnMessage ? "own" : "theirs"))
    }

    @Test func `a room reply finds the message it quotes by the room's stanza-id`() {
        var quoted = message(at: 0, body: "the original")
        quoted.type = "groupchat"
        quoted.serverID = "room-assigned"
        var reply = message(at: 10, body: "the reply")
        reply.type = "groupchat"
        reply.replyToID = "room-assigned"

        guard case let .message(row) = rows([quoted, reply], chat: TranscriptRows.Details(isGroupchat: true))[1].kind else {
            Issue.record("Expected a message row")
            return
        }

        #expect(row.replyQuote?.previewText == "the original")
    }

    @Test func `a /me line names you by your own name in the chat and in History`() {
        let sent = message(at: 0, body: "/me waves", isOutgoing: true)
        let received = message(at: 10, body: "/me waves back")
        let names = { (rows: [TranscriptRow]) in
            rows.compactMap { row -> String? in
                guard case let .message(message) = row.kind else { return nil }
                return message.actionSenderName
            }
        }

        let chatRows = rows([sent, received], chat: TranscriptRows.Details(contactName: "Bob", ownName: "Alice"))
        let historyRows = TranscriptRows.history(
            items: [.message(sent)], positions: [:], details: TranscriptRows.Details(ownName: "Alice"), transfers: []
        )

        #expect(names(chatRows) == ["Alice", "Bob"])
        #expect(names(historyRows) == ["Alice"])
    }

    @Test func `a History row carries the stored position and no reply quote`() {
        let quoted = message(at: 0)
        var reply = message(at: 10)
        reply.replyToID = quoted.stanzaID
        let position = MessagePosition(isFirstInGroup: false, isLastInGroup: true)

        let rows = TranscriptRows.history(
            items: [.message(quoted), .message(reply)], positions: [reply.id: position],
            details: TranscriptRows.Details(
                isGroupchat: true, displayName: "Bob", searchResults: [quoted.id, reply.id], searchQuery: "needle", currentSearchResult: reply.id
            ),
            transfers: []
        )

        guard case let .message(row) = rows[1].kind else {
            Issue.record("Expected a message row")
            return
        }
        #expect(row.position == position)
        #expect(row.replyQuote == nil)
        #expect(!row.loadsIncomingImagesOnSight)
        #expect(row.isGroupchat)
        #expect(row.searchMatch == TranscriptRow.SearchMatch(query: "needle", isCurrent: true))
        guard case let .message(other) = rows[0].kind else {
            Issue.record("Expected a message row")
            return
        }
        #expect(other.searchMatch == TranscriptRow.SearchMatch(query: "needle", isCurrent: false))
        #expect(!row.startsDay)
    }

    @Test func `a History row of a file being sent directly carries its status and rate`() {
        let sent = message(at: 0, body: "", isOutgoing: true, localFile: true)
        var transfer = FileTransferService.ActiveTransfer(
            id: sent.id, accountID: accountID, fileName: "notes.txt", fileSize: 3, state: .transferring(progress: 0.4), method: .jingle
        )
        let rate = TransferRate(bytesPerSecond: 2_100_000, bytesTransferred: 1, totalBytes: 3)
        transfer.rate = rate

        let rows = TranscriptRows.history(
            items: [.message(sent)], positions: [:], details: TranscriptRows.Details(displayName: "Bob"), transfers: [transfer]
        )

        guard case let .message(row) = rows[0].kind else {
            Issue.record("Expected a message row")
            return
        }
        #expect(row.transferStatus == .sending(progress: 0.4, rate: rate))
    }
}
