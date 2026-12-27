import DuckoXMPP
import Foundation
import Logging

private let log = Logger(label: "im.ducko.core.calls")

/// Keeps each call's message in its chat in step with the call, and hands what archives tell of calls to the call service.
@MainActor
final class CallRecorder {
    /// How long a host without an engine leaves the writing to an app that runs beside it over the same transcripts. Both hear
    /// of a call at once and would store it twice.
    static let headStart: Duration = .seconds(3)

    private struct Chat: Hashable {
        let accountID: UUID
        let peer: BareJID
    }

    private struct Entry {
        let number: Int
        let call: Call
        let record: CallRecord
    }

    private let calls: CallService
    private let chat: ChatService
    private var lastNumber = 0
    /// What is still to be written of each call. A newer entry takes the place of an older one, since it tells all that did.
    private var entries: [UUID: Entry] = [:]
    /// The last write for each chat, which the next one waits for.
    private var writes: [Chat: (number: Int, task: Task<Void, Never>)] = [:]
    private var rows: [UUID: CallRow] = [:]
    /// The messages stored for calls on a page of older messages, until its reader takes them.
    private var olderRows: [UUID: ChatMessage] = [:]

    init(calls: CallService, chat: ChatService) {
        self.calls = calls
        self.chat = chat
    }

    func wire() {
        calls.onCallChanged = { [weak self] in self?.record($0, $1) }
        chat.onCallArchiveRead = { [weak self] in await self?.settleCatchUp($0, coverage: $1, accountID: $2) }
        chat.onOlderCallsRead = { [weak self] in await self?.settleOlderPage($0, accountID: $1) ?? [] }
    }

    // MARK: - Writing

    func record(_ call: Call, _ change: CallChange) {
        let ending: CallEnding? = if case let .ended(ending) = change { ending } else { nil }
        lastNumber += 1
        let number = lastNumber
        entries[call.id] = Entry(number: number, call: call, record: CallRecord(call, ending: ending))
        let chat = Chat(accountID: call.accountID, peer: call.peer)
        let isDeclinedHere = ending?.outcome == .declined && call.direction == .incoming
        let waits = calls.engine == nil && call.source != .olderHistory && !isDeclinedHere
        // A decline here overtakes the writes that give the app a head start.
        let previous = isDeclinedHere && calls.engine == nil ? nil : writes[chat]?.task
        let task = calls.startTask { [weak self] service in
            defer {
                if self?.writes[chat]?.number == number { self?.writes[chat] = nil }
            }
            if waits, await (try? service.clock.sleep(Self.headStart)) == nil { return }
            await previous?.value
            guard let self, let entry = entries[call.id], !waits || entry.number == number else { return }
            entries[call.id] = nil
            await write(entry)
        }
        writes[chat] = (number, task)
    }

    private func write(_ entry: Entry) async {
        let call = entry.call
        do {
            let written = if let row = rows[call.id] {
                try await chat.updateCall(call, entry.record, in: row)
            } else {
                try await chat.storeCall(call, entry.record)
            }
            rows = rows.filter { calls.call($0.key) != nil || entries[$0.key] != nil }
            guard let written else { return }
            if calls.call(call.id) != nil || entries[call.id] != nil {
                rows[call.id] = CallRow(messageID: written.messageID, conversationID: written.conversationID)
            }
            if case .olderHistory = call.source { olderRows[call.id] = written.added }
            if written.messageID != call.messageID {
                calls.update(call.id) { $0.adoptedMessageID = written.messageID }
            }
            guard call.hasRung, let missed = written.missed, let conversation = chat.openConversations.first(where: { $0.id == written.conversationID }) else { return }
            chat.onIncomingMessage?(missed, conversation)
        } catch {
            log.warning("Could not store a call")
            log.debug("Could not store a call: \(error)")
        }
    }

    /// Waits until what is known of the account's calls now is written.
    func finishWriting(accountID: UUID) async {
        for (chat, write) in writes where chat.accountID == accountID {
            await write.task.value
        }
    }

    // MARK: - Archives

    /// Settles what a catch-up read about calls, by the messages stored for them too. On a host that writes at once, returns
    /// when all is written.
    func settleCatchUp(_ archived: [ArchivedMessage], coverage: CallService.ArchiveCoverage, accountID: UUID) async {
        let progressID = chat.catchUpProgress[accountID]?.id
        let rows = await chat.storedCalls(calls.unknownCalls(in: archived, accountID: accountID), accountID: accountID)
        // A session that ended meanwhile leaves its start in place, so the next one reads all of this again.
        guard chat.catchUpProgress[accountID]?.id == progressID, calls.accounts?.isConnected(accountID) == true else { return }
        calls.finishCatchUp(with: archived, rows: rows, coverage: coverage, accountID: accountID)
        if calls.engine != nil { await finishWriting(accountID: accountID) }
        let proposals = archived.compactMap { calls.arrival(of: $0, from: .catchUp, accountID: accountID) }.filter(\.isProposal)
        await chat.recordArchiveIDs(of: proposals, accountID: accountID)
    }

    /// Settles what a page of a chat's older messages tells about calls, and returns the messages stored for them.
    func settleOlderPage(_ archived: [ArchivedMessage], accountID: UUID) async -> [ChatMessage] {
        let ids = calls.settleOlderPage(archived, accountID: accountID)
        await finishWriting(accountID: accountID)
        return ids.compactMap { olderRows.removeValue(forKey: $0) }
    }
}
