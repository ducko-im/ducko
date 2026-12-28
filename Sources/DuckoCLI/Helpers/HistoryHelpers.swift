import DuckoCore
import DuckoXMPP
import Foundation

func parseBeforeDate(_ string: String?) throws -> Date? {
    guard let string else { return nil }
    guard let date = Date(xmppTimestamp: string) else { throw CLIError.invalidDate(string) }
    return date
}

/// The newest `limit` messages before `before` in the chat or room with `jid`.
func fetchHistory(
    jid: BareJID, before: Date?, limit: Int,
    environment: AppEnvironment, accountID: UUID
) async throws -> [ChatMessage] {
    guard let conversation = try await resolveConversation(jid: .bare(jid), environment: environment, accountID: accountID) else {
        return []
    }
    return try await environment.chatService.fetchMessageHistory(for: conversation.id, before: before, limit: limit)
}

/// The fewest entries one request asks an archive for, however few messages are wanted, since entries without a text,
/// such as receipts, count among them.
private let archivePageSize = 50

/// The messages `fetchHistory` gives once the server's archive was asked for them and the catch-up at sign-in no longer
/// runs. The catch-up stores messages of the chat as well, from the oldest missed one on. While it runs, those could stand
/// right before the archive's answer, with the ones between them still missing.
func fetchServerHistory(
    jid: BareJID, before: Date?, limit: Int,
    environment: AppEnvironment, accountID: UUID
) async throws -> [ChatMessage] {
    while true {
        let (added, hasMore) = try await environment.chatService.fetchServerHistory(
            jid: jid, accountID: accountID, before: before, limit: max(limit, archivePageSize)
        )
        if let conversation = try await resolveConversation(jid: .bare(jid), environment: environment, accountID: accountID) {
            _ = await environment.chatService.finishCatchUp(of: conversation)
        }
        let messages = try await fetchHistory(jid: jid, before: before, limit: limit, environment: environment, accountID: accountID)
        // One answer can hold fewer than asked for, though the archive goes on.
        guard messages.count < limit, !added.isEmpty, hasMore else { return messages }
    }
}

/// A chat's timeline notes, with the name they call the contact by.
struct HistoryNotes {
    let notes: [TimelineNote]
    let contactName: String
}

/// The timeline notes that belong among `messages`: those from the oldest message on, up to `before`.
func fetchHistoryNotes(
    jid: BareJID, among messages: [ChatMessage], before: Date?,
    environment: AppEnvironment, accountID: UUID
) async throws -> HistoryNotes {
    guard let conversation = try await resolveConversation(jid: .bare(jid), environment: environment, accountID: accountID) else {
        return HistoryNotes(notes: [], contactName: jid.description)
    }
    let notes = await environment.chatService.fetchNotes(for: conversation.id, since: messages.first?.timestamp, before: before)
    return HistoryNotes(notes: notes, contactName: jid.description)
}

/// One day of one conversation, with the messages a search found on it, oldest first.
struct HistorySearchDay {
    /// The conversation's address. A private chat in a room has the room's bare address, so it is named by its
    /// occupant's.
    let jid: JID
    let date: Date
    let messages: [ChatMessage]
}

/// The newest `limit` messages a search finds in the chat with `jid`, or in all the account's conversations when no
/// `jid` is given. They come by conversation and day, newest day first.
func searchHistory(
    jid: BareJID?, query: String, limit: Int,
    environment: AppEnvironment, accountID: UUID
) async throws -> [HistorySearchDay] {
    let conversations: [Conversation] = if let jid {
        try await [resolveConversation(jid: .bare(jid), environment: environment, accountID: accountID)].compactMap(\.self)
    } else {
        try await environment.chatService.fetchAllConversations().filter { $0.accountID == accountID }
    }
    let jids = Dictionary(conversations.map { ($0.id, $0.chatAddress) }, uniquingKeysWith: { first, _ in first })
    let found = try await environment.chatService.searchTranscriptMessages(query: query, in: conversations.map(\.id), limit: limit)
    return found.compactMap { day, messages in
        jids[day.conversationID].map { HistorySearchDay(jid: $0, date: day.date, messages: messages) }
    }
}

func resolveConversation(jid: JID, environment: AppEnvironment, accountID: UUID) async throws -> Conversation? {
    try await environment.chatService.loadConversations(for: accountID)
    let conversations = await MainActor.run { environment.chatService.openConversations }
    return conversation(with: jid, among: conversations, accountID: accountID)
}

/// The account's conversation with `jid` among `conversations`. A room and the private chats with its occupants share
/// the room's address, so an occupant's address `room@service/nick` names the private chat with them, and a bare
/// address the chat or room.
func conversation(with jid: JID, among conversations: [Conversation], accountID: UUID) -> Conversation? {
    let nickname = occupantNickname(jid)
    // Scope by account: `openConversations` is a cross-account union, so a bare-JID match alone could
    // resolve another account's conversation when the same peer is rostered on two accounts.
    return conversations.first { $0.jid == jid.bareJID && $0.accountID == accountID && $0.occupantNickname == nickname }
}

/// Prints a search's results. Those of all conversations name each day's conversation on a line before its messages.
/// Those of one conversation are its matches alone, oldest first.
@MainActor
func printSearchResults(
    _ days: [HistorySearchDay], ofAllConversations: Bool,
    environment: AppEnvironment, formatter: any CLIFormatter, accountJID: BareJID
) {
    guard ofAllConversations, !days.isEmpty else {
        printHistory(days.reversed().flatMap(\.messages), environment: environment, formatter: formatter, accountJID: accountJID)
        return
    }
    for day in days {
        print(formatter.formatSearchDay(jid: day.jid, day: day.date, matchCount: day.messages.count))
        for message in day.messages {
            printStoredMessage(message, environment: environment, formatter: formatter, accountJID: accountJID)
        }
    }
}

@MainActor
func printHistory(
    _ messages: [ChatMessage], notes: HistoryNotes? = nil,
    environment: AppEnvironment, formatter: any CLIFormatter, accountJID: BareJID
) {
    guard !messages.isEmpty || notes?.notes.isEmpty == false else {
        print(formatter.formatEmptyResult(.messages))
        return
    }
    for item in TimelineItem.merged(messages: messages, notes: notes?.notes ?? []) {
        switch item {
        case let .message(message): printStoredMessage(message, environment: environment, formatter: formatter, accountJID: accountJID)
        case let .note(note):
            guard let notes else { continue }
            print(formatter.formatNote(note, contactName: notes.contactName))
        }
    }
}

@MainActor
private func printStoredMessage(_ message: ChatMessage, environment: AppEnvironment, formatter: any CLIFormatter, accountJID: BareJID) {
    print(formatter.formatMessage(message, accountJID: accountJID, liveSendState: environment.chatService.liveSendState(messageID: message.id)))
}
