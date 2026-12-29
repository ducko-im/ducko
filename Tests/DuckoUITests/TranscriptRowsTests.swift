import Foundation
import Testing
@testable import DuckoCore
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
        sending: [FileTransferService.ActiveTransfer] = [],
        running: Set<UUID> = [],
        liveSendStates: [UUID: ChatService.LiveSendState] = [:],
        previews: [UUID: LinkPreview] = [:]
    ) -> [TranscriptRow] {
        TranscriptRows.chat(
            items: messages.map(TimelineItem.message), details: chat,
            transfers: TranscriptRows.Transfers(all: transfers, sending: sending, isRunning: { running.contains($0) }),
            liveSendState: { liveSendStates[$0] }, linkPreview: { previews[$0.id] }
        )
    }

    /// The indices at which two row lists of one length differ.
    private func changed(_ old: [TranscriptRow], _ new: [TranscriptRow]) -> [Int] {
        old.indices.filter { old[$0] != new[$0] }
    }

    @Test func `the line above the new messages starts a group and leaves the other rows as they were`() {
        let messages = (0 ..< 4).map { message(at: TimeInterval($0 * 10)) }
        let before = rows(messages)

        let after = rows(messages, chat: TranscriptRows.Details(newMessagesStart: messages[2].id))

        #expect(after.map(\.startsNewMessages) == [false, false, true, false])
        #expect(changed(before, after) == [1, 2])
        guard case let .message(last) = after[1].kind, case let .message(first) = after[2].kind else {
            Issue.record("both rows hold messages")
            return
        }
        #expect(last.position.isLastInGroup)
        #expect(first.position.isFirstInGroup)
    }

    @Test func `only the message whose reactions are listed says so`() {
        let messages = (0 ..< 3).map { message(at: TimeInterval($0 * 10)) }

        let listing = rows(messages, chat: TranscriptRows.Details(listedMessageID: messages[1].id))

        #expect(changed(rows(messages), listing) == [1])
    }

    /// A document with reactions stands alone. It would change its place under the open list with the last one.
    @Test func `a document whose reactions are listed stays out of its run of files when the last one goes`() {
        let messages = (0 ..< 3).map { message(at: TimeInterval($0 * 10), body: "", localFile: true) }
        let fileGroups = { (rows: [TranscriptRow]) -> [MessagePosition?] in
            rows.map { if case let .message(message) = $0.kind { message.fileGroup } else { nil } }
        }

        #expect(fileGroups(rows(messages)).allSatisfy { $0 != nil })
        #expect(fileGroups(rows(messages, chat: TranscriptRows.Details(listedMessageID: messages[1].id))).allSatisfy { $0 == nil })
    }

    @Test func `the line above the new messages parts a run of files`() {
        let messages = (0 ..< 4).map { message(at: TimeInterval($0 * 10), body: "", localFile: true) }

        let after = rows(messages, chat: TranscriptRows.Details(newMessagesStart: messages[2].id))

        let starts = after.map { row in
            guard case let .message(message) = row.kind else { return false }
            return message.fileGroup?.isFirstInGroup == true
        }
        #expect(starts == [true, false, true, false])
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

    @Test func `how far a message's send is changes exactly its row, in the chat and in History`() {
        let messages = (0 ..< 5).map { message(at: TimeInterval($0 * 10), isOutgoing: true) }
        let history = { (states: [UUID: ChatService.LiveSendState]) in
            TranscriptRows.history(
                items: messages.map(TimelineItem.message), positions: [:], details: TranscriptRows.Details(), transfers: [],
                liveSendState: { states[$0] }
            )
        }
        let sending = [messages[2].id: ChatService.LiveSendState.sending], sent = [messages[2].id: ChatService.LiveSendState.sent]

        #expect(changed(rows(messages), rows(messages, liveSendStates: sending)) == [2])
        #expect(changed(rows(messages, liveSendStates: sending), rows(messages, liveSendStates: sent)) == [2])
        #expect(changed(history([:]), history(sending)) == [2])
        #expect(changed(history(sending), history(sent)) == [2])
    }

    @Test func `a call's row keeps its place and id from calling to its end, and changes alone`() {
        var messages = (0 ..< 5).map { message(at: TimeInterval($0 * 10)) }
        messages[2].call = CallRecord(callID: "call")
        let id = messages[2].id
        let calling = rows(messages, chat: TranscriptRows.Details(callStatuses: [id: .calling]))
        let running = rows(messages, chat: TranscriptRows.Details(callStatuses: [id: .running(since: start)]))
        messages[2].call?.outcome = .answered
        messages[2].call?.length = 754
        let ended = rows(messages)

        #expect(calling.map(\.id) == messages.map(\.id))
        #expect(running.map(\.id) == messages.map(\.id))
        #expect(ended.map(\.id) == messages.map(\.id))
        #expect(changed(calling, running) == [2])
        #expect(changed(running, ended) == [2])
        #expect([calling, running, ended].map { shownCall(in: $0[2])?.status } == [.calling, .running(since: start), nil])
    }

    @Test func `a call that just ended tells how before its message does, which has the last word`() {
        var call = message(at: 0)
        call.call = CallRecord(callID: "call", outcome: .answered)
        let known = CallRecord(callID: "call", outcome: .answered, length: 754)
        let chat = TranscriptRows.Details(lastEndedCall: (call.id, known))

        #expect(shownCall(in: rows([call], chat: chat)[0])?.record == known)

        call.call?.outcome = .answeredElsewhere
        #expect(shownCall(in: rows([call], chat: chat)[0])?.record?.outcome == .answeredElsewhere)
    }

    private func shownCall(in row: TranscriptRow) -> (record: CallRecord?, status: CallStatus?)? {
        guard case let .message(message) = row.kind else { return nil }
        return (message.message.call, message.callStatus)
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
        let historyEditTexts = TranscriptRows.history(items: messages.map(TimelineItem.message), positions: [:], details: chat, transfers: [], liveSendState: { _ in nil })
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
            transfers: TranscriptRows.Transfers(all: [], receiving: []), liveSendState: { _ in nil }, linkPreview: { _ in nil }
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
            transfers: TranscriptRows.Transfers(all: [transfer(sent.id, .negotiating, .outgoing)], receiving: [receiving]), liveSendState: { _ in nil }, linkPreview: { _ in nil }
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
            items: [], details: TranscriptRows.Details(), transfers: TranscriptRows.Transfers(all: [], receiving: [receiving]), liveSendState: { _ in nil }, linkPreview: { _ in nil }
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

    @Test func `a quoted reply is quoted with its own words alone`() {
        var quoted = message(at: 0, body: "> the original\nthe answer")
        quoted.replyFallbackRange = 0 ..< 15
        var reply = message(at: 10, body: "the reply")
        reply.replyToID = quoted.stanzaID

        guard case let .message(row) = rows([quoted, reply])[1].kind else {
            Issue.record("Expected a message row")
            return
        }

        #expect(row.replyQuote?.previewText == "the answer")
    }

    /// A retraction empties the message, so its text would leave the quote blank.
    @Test func `a reply to a retracted message says so in its quote`() {
        var quoted = message(at: 0, body: "")
        quoted.isRetracted = true
        var reply = message(at: 10, body: "the reply")
        reply.replyToID = quoted.stanzaID

        guard case let .message(row) = rows([quoted, reply])[1].kind else {
            Issue.record("Expected a message row")
            return
        }

        #expect(row.replyQuote?.previewText == "This message was retracted")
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

    struct ReactionNames {
        let type: String
        let contactName: String?
        let address: String
        let name: String
    }

    /// A room's occupant never takes the contact's name, and a private chat within one has no contact.
    @Test(arguments: [
        ReactionNames(type: "chat", contactName: "Bob Miller", address: "bob@example.com", name: "Bob Miller"),
        ReactionNames(type: "chat", contactName: nil, address: "bob@example.com", name: "bob@example.com"),
        ReactionNames(type: "chat", contactName: nil, address: "Jonas", name: "Jonas"),
        ReactionNames(type: "groupchat", contactName: "Bob Miller", address: "Jo\nnas", name: "Jo nas")
    ])
    func `a reaction names its people, the user first, in the chat and in History`(names: ReactionNames) {
        let reaction = { (isOwn: Bool, emojis: [String]) in
            MessageReaction(
                reactor: Reactor(isOwn: isOwn, address: isOwn ? "alice@example.com" : names.address), emojis: emojis, timestamp: start
            )
        }
        let message = ChatMessage(
            id: UUID(), conversationID: conversationID, fromJID: "bob@example.com", body: "hello", timestamp: start, isOutgoing: false,
            isDelivered: false, isEdited: false, type: names.type, reactions: [reaction(false, ["👍", "❤"]), reaction(true, ["👍"])]
        )
        let details = TranscriptRows.Details(isGroupchat: names.type == "groupchat", contactName: names.contactName)
        let history = TranscriptRows.history(
            items: [.message(message)], positions: [:], details: details, transfers: [], liveSendState: { _ in nil }
        )

        for row in rows([message], chat: details) + history {
            guard case let .message(row) = row.kind else {
                Issue.record("Expected a message row")
                return
            }
            #expect(row.reactions == [
                TranscriptRow.Reaction(id: "👍", emoji: "👍", people: ["You", names.name], isOwn: true),
                TranscriptRow.Reaction(id: "❤", emoji: "❤️", people: [names.name], isOwn: false)
            ])
        }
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
            items: [.message(sent)], positions: [:], details: TranscriptRows.Details(ownName: "Alice"), transfers: [], liveSendState: { _ in nil }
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
            transfers: [], liveSendState: { _ in nil }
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
            items: [.message(sent)], positions: [:], details: TranscriptRows.Details(displayName: "Bob"), transfers: [transfer],
            liveSendState: { _ in nil }
        )

        guard case let .message(row) = rows[0].kind else {
            Issue.record("Expected a message row")
            return
        }
        #expect(row.transferStatus == .sending(progress: 0.4, rate: rate))
    }

    private func upload(
        _ state: FileTransferService.TransferState, messageID: UUID? = nil, mimeType: String? = nil, at offset: TimeInterval = 100
    ) -> FileTransferService.ActiveTransfer {
        var transfer = FileTransferService.ActiveTransfer(
            id: UUID(), accountID: accountID, fileName: "notes.txt", fileSize: 3, state: state,
            conversationID: conversationID, mimeType: mimeType, startedAt: start.addingTimeInterval(offset)
        )
        transfer.messageID = messageID
        return transfer
    }

    @Test func `an upload shows as its own row until its stored message is loaded`() {
        let stored = message(at: 0, body: "https://upload.example.com/notes.txt", isOutgoing: true)
        let running = upload(.uploading(progress: 0.5), messageID: stored.id)

        #expect(rows([], sending: [running], running: [running.id]).map(\.id) == [running.id])
        #expect(rows([stored], sending: [running], running: [running.id]).map(\.id) == [stored.id])
    }

    @Test func `an upload starts a group unless it follows your own message or upload within the grouping window`() {
        let uploads = [60, 300, 360].map { upload(.uploading(progress: 0.5), at: $0) }
        let startsGroup = { (last: ChatMessage) in
            rows([last], sending: uploads).map { row -> Bool? in
                guard case let .sendingFile(file) = row.kind else { return nil }
                return file.startsGroup
            }
        }

        #expect(startsGroup(message(at: 0, isOutgoing: true)) == [nil, false, true, false])
        #expect(startsGroup(message(at: 0)) == [nil, true, true, false])
        #expect(startsGroup(message(at: -200, isOutgoing: true)) == [nil, true, true, false])
    }

    @Test func `a grid whose first tile is an upload starts a group as that upload does`() {
        let uploads = [60, 90].map { upload(.uploading(progress: 0.5), mimeType: "image/png", at: $0) }
        let startsGroup = { (last: ChatMessage) -> Bool? in
            guard case let .imageGrid(grid) = rows([last], sending: uploads).last?.kind else { return nil }
            return grid.startsGroup
        }

        #expect(startsGroup(message(at: 0, isOutgoing: true)) == false)
        #expect(startsGroup(message(at: 0)) == true)
    }

    @Test func `a completed upload never shows, its message loaded or not`() {
        let completed = upload(.completed(downloadURL: "https://upload.example.com/notes.txt"), messageID: UUID())

        #expect(rows([], sending: [completed]).isEmpty)
    }

    @Test func `a failed upload shows in place of the message its attempt took back`() {
        var retracted = message(at: 0, body: "", isOutgoing: true)
        retracted.isRetracted = true
        let failed = upload(.failed("You stopped the upload"), messageID: retracted.id)

        let rows = rows([retracted], sending: [failed])

        #expect(rows.map(\.id) == [failed.id])
        guard case let .sendingFile(file) = rows[0].kind else {
            Issue.record("Expected a sending-file row")
            return
        }
        #expect(file.status == .failed("You stopped the upload"))
        #expect(file.canRetry && file.canRemove && !file.canStop)
    }

    @Test func `a waiting upload can be stopped, and not once its message is on its way`() {
        var sending = upload(.uploading(progress: 1))
        let waiting = upload(.requestingSlot)
        sending.isSendingMessage = true

        let stops = rows([], sending: [waiting, sending], running: [sending.id]).map { row -> Bool? in
            guard case let .sendingFile(file) = row.kind else { return nil }
            return file.canStop
        }

        #expect(stops == [true, false])
    }

    @Test func `a file sent directly can be retried once its failure is stored or its transfer failed again, and not while one runs`() {
        var failed = message(at: 0, body: "", isOutgoing: true, localFile: true)
        failed.errorText = "The contact declined the transfer"
        let retriedCopy = message(at: 10, body: "", isOutgoing: true, localFile: true)
        let failedAgain = FileTransferService.ActiveTransfer(
            id: retriedCopy.id, accountID: accountID, fileName: "notes.txt", fileSize: 3, state: .failed("Declined"), method: .jingle
        )
        let retries = { (running: Set<UUID>) in
            rows([failed, retriedCopy], transfers: [failedAgain], running: running).map { row -> Bool? in
                guard case let .message(message) = row.kind else { return nil }
                return message.canRetry
            }
        }

        #expect(retries([]) == [true, true])
        #expect(retries([failed.id, retriedCopy.id]) == [false, false])
    }

    @Test func `a direct send's retry changes exactly its message's row`() {
        var messages = (0 ..< 4).map { message(at: TimeInterval($0 * 10)) }
        messages[2] = message(at: 20, body: "", isOutgoing: true, localFile: true)
        messages[2].errorText = "Declined"

        #expect(changed(rows(messages), rows(messages, running: [messages[2].id])) == [2])
    }

    /// Files you sent 30 seconds apart, starting at the transcript's start, of the given types.
    private func sentFiles(_ mimeTypes: [String]) -> [ChatMessage] {
        mimeTypes.enumerated().map { offset, mimeType in
            ChatMessage(
                id: UUID(), conversationID: conversationID, fromJID: "bob@example.com", body: "", timestamp: start.addingTimeInterval(TimeInterval(offset * 30)),
                isOutgoing: true, isDelivered: false, isEdited: false, type: "chat",
                attachments: [Attachment(id: UUID(), url: "https://upload.example.com/\(offset)", mimeType: mimeType)]
            )
        }
    }

    @Test func `files sent one after another are drawn as one bubble, an upload continuing the run`() {
        let stored = sentFiles(["application/pdf", "application/pdf"])
        let running = upload(.uploading(progress: 0.5))

        let groups = rows(stored, sending: [running], running: [running.id]).map { row -> MessagePosition? in
            switch row.kind {
            case let .message(message): message.fileGroup
            case let .sendingFile(file): file.fileGroup
            case .note, .imageGrid, .receivingFile, .topSlot: nil
            }
        }

        #expect(groups == [
            MessagePosition(isFirstInGroup: true, isLastInGroup: false), MessagePosition(isFirstInGroup: false, isLastInGroup: false),
            MessagePosition(isFirstInGroup: false, isLastInGroup: true)
        ])
    }

    struct RunOutcome {
        /// The uploads after two delivered files.
        let uploads: [FileTransferService.TransferState]
        /// The delivered file that shows the run's time, by its place in the run.
        let carrier: Int?
    }

    /// The messages that show their run's time, a grid's tiles among them.
    private func timeCarriers(_ rows: [TranscriptRow]) -> [UUID] {
        rows.flatMap { row -> [TranscriptRow.Message] in
            switch row.kind {
            case let .message(message): [message]
            case let .imageGrid(grid): grid.tiles.compactMap { if case let .message(message) = $0 { message } else { nil } }
            case .note, .sendingFile, .receivingFile, .topSlot: []
            }
        }.filter(\.showsRunTime).map(\.message.id)
    }

    @Test(arguments: [
        RunOutcome(uploads: [], carrier: 1),
        RunOutcome(uploads: [.uploading(progress: 0.5)], carrier: nil),
        RunOutcome(uploads: [.requestingSlot], carrier: nil),
        RunOutcome(uploads: [.failed("Refused")], carrier: 1),
        RunOutcome(uploads: [.failed("Refused"), .failed("Refused")], carrier: 1),
        RunOutcome(uploads: [.failed("Refused"), .uploading(progress: 0.5)], carrier: nil),
        RunOutcome(uploads: [.uploading(progress: 0.5), .failed("Refused")], carrier: nil)
    ], ["application/pdf", "image/png"])
    func `a run's time is on its last delivered file once every file after it has failed`(outcome: RunOutcome, mimeType: String) {
        let stored = sentFiles([mimeType, mimeType])

        let rows = rows(stored, sending: outcome.uploads.map { upload($0, mimeType: mimeType, at: 40) })

        #expect(rows.count == (mimeType == "image/png" ? 1 : 2 + outcome.uploads.count))
        #expect(timeCarriers(rows) == outcome.carrier.map { [stored[$0].id] } ?? [])
    }

    @Test(arguments: [([1, 2], 0), ([0, 2], 1), ([0, 1], 2), ([0, 1, 2], nil)] as [([Int], Int?)])
    func `a run's time skips failed files sent directly, and no file shows it when all failed`(failed: [Int], carrier: Int?) {
        var sent = (0 ..< 3).map { message(at: TimeInterval($0 * 10), body: "", isOutgoing: true, localFile: true) }
        for index in failed {
            sent[index].errorText = "Declined"
        }

        #expect(timeCarriers(rows(sent)) == carrier.map { [sent[$0].id] } ?? [])
    }

    @Test func `each run shows its own time, and a file outside a run is marked for none`() {
        let own = sentFiles(["application/pdf", "application/pdf"])
        let theirs = (0 ..< 2).map { message(at: TimeInterval(40 + $0), body: "", localFile: true) }
        let alone = message(at: 60, body: "", isOutgoing: true, localFile: true)

        #expect(timeCarriers(rows(own + theirs + [alone])) == [own[1].id, theirs[1].id])
    }

    @Test func `consecutive images of a run share one grid row, each still its own tile, an upload among them`() {
        let stored = sentFiles(["image/png", "image/jpeg"])
        let running = upload(.uploading(progress: 0.5), mimeType: "image/png")

        let rows = rows(stored, sending: [running], running: [running.id])

        #expect(rows.map(\.id) == [stored[0].id])
        guard case let .imageGrid(grid) = rows[0].kind else {
            Issue.record("Expected a grid row")
            return
        }
        #expect(grid.tiles.map(\.id) == [stored[0].id, stored[1].id, running.id])
        #expect(grid.fileGroup == MessagePosition(isFirstInGroup: true, isLastInGroup: true))
        #expect([stored[1].id, running.id].allSatisfy(rows[0].holds))
    }

    @Test func `a run's other files keep rows of their own, and so does an image with no image beside it`() {
        let stored = sentFiles(["image/png", "image/png", "application/pdf", "image/png"])

        let rows = rows(stored)

        #expect(rows.map(\.id) == [stored[0].id, stored[2].id, stored[3].id])
        guard case let .imageGrid(grid) = rows[0].kind else {
            Issue.record("Expected a grid row")
            return
        }
        #expect(grid.fileGroup == MessagePosition(isFirstInGroup: true, isLastInGroup: false))
    }

    @Test func `a grid ends where its run does, though the next run's images follow at once`() {
        let theirs = (0 ..< 2).map { offset in
            ChatMessage(
                id: UUID(), conversationID: conversationID, fromJID: "bob@example.com", body: "", timestamp: start.addingTimeInterval(TimeInterval(offset * 10)),
                isOutgoing: false, isDelivered: false, isEdited: false, type: "chat",
                attachments: [Attachment(id: UUID(), url: "https://upload.example.com/theirs-\(offset)", mimeType: "image/png")]
            )
        }
        let own = sentFiles(["image/png", "image/png"]).map { message in
            var message = message
            message.timestamp = message.timestamp.addingTimeInterval(30)
            return message
        }

        #expect(rows(theirs + own).map(\.id) == [theirs[0].id, own[0].id])
    }

    @Test func `an image whose send bounced keeps its own row beside the grid, where its mark shows`() {
        var stored = sentFiles(["image/png", "image/png", "image/png"])
        stored[2].errorText = "The server refused the message"

        #expect(rows(stored).map(\.id) == [stored[0].id, stored[2].id])
    }

    @Test func `a quote of a shared file names it, and an upload's row carries the file that stands for its link`() {
        let link = "https://upload.example.com/x7/photo.png"
        var shared = message(at: 0, body: link, isOutgoing: true)
        shared.attachments = [Attachment(id: UUID(), url: link, mimeType: "image/png")]
        var reply = message(at: 200)
        reply.replyToID = shared.stanzaID
        let attachmentID = shared.attachments[0].id
        let file = SentFile(path: "/tmp/photo.png", size: 1, modificationDate: .distantPast)

        let rows = TranscriptRows.chat(
            items: [shared, reply].map(TimelineItem.message), details: TranscriptRows.Details(), transfers: TranscriptRows.Transfers(),
            liveSendState: { _ in nil }, linkPreview: { _ in nil }, sentFiles: [attachmentID: file, UUID(): file]
        )

        let messages = rows.compactMap { row -> TranscriptRow.Message? in if case let .message(message) = row.kind { message } else { nil } }
        #expect(messages.map(\.sentFiles) == [[attachmentID: file], [:]])
        #expect(messages.last?.replyQuote?.previewText == "photo.png")
    }
}
