import DuckoCore
import Foundation

public actor MockTranscriptStore: TranscriptStore {
    public var messages: [ChatMessage] = []
    public var amendments: [(amendment: TranscriptAmendment, conversationID: UUID)] = []
    public private(set) var notes: [TimelineNote] = []
    public private(set) var deletedTranscriptConversationIDs: [UUID] = []
    /// The days `matchingMessages` was asked for, in the order asked.
    public private(set) var matchedDays: [TranscriptDay] = []
    /// The ids `findMessages(stanzaID:conversationID:)` and `findMessages(stanzaOrOriginID:conversationID:)` were asked for,
    /// for which the file store can read the whole transcript.
    public private(set) var searchedStanzaIDs: [String] = []
    /// The limits `fetchMessages(for:before:limit:)` was asked with, in the order asked.
    public private(set) var fetchedLimits: [Int] = []
    private var fetchMessagesGate: (entered: AsyncSemaphore, release: AsyncSemaphore)?
    private var fetchNotesGate: (entered: AsyncSemaphore, release: AsyncSemaphore)?
    private var fetchMessagesError: (any Error)?
    private var unstorableStanzaIDs: Set<String> = []
    private var deleteTranscriptsError: (any Error)?
    private var findMessageByIDError: (any Error)?
    private var amendmentGate: (entered: AsyncSemaphore, release: AsyncSemaphore, error: (any Error)?)?

    /// The file store keeps one file per GMT day.
    private static let dayCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    public init() {}

    /// Holds the next `fetchMessages(for:before:limit:)` until `release` is signaled, signaling `entered` once it is
    /// held.
    public func installFetchMessagesGate(entered: AsyncSemaphore, release: AsyncSemaphore) {
        fetchMessagesGate = (entered, release)
    }

    /// Makes storing a message with one of `stanzaIDs` throw, until it is set back to an empty set.
    public func setUnstorableStanzaIDs(_ stanzaIDs: Set<String>) {
        unstorableStanzaIDs = stanzaIDs
    }

    private func failIfUnstorable(_ message: ChatMessage) throws {
        if let stanzaID = message.stanzaID, unstorableStanzaIDs.contains(stanzaID) { throw CocoaError(.fileWriteOutOfSpace) }
    }

    /// Holds the next `fetchNotes(for:since:before:)` until `release` is signaled, signaling `entered` once it is held.
    /// A caller that fetches its messages first is held with those already read.
    public func installFetchNotesGate(entered: AsyncSemaphore, release: AsyncSemaphore) {
        fetchNotesGate = (entered, release)
    }

    /// Makes every `fetchMessages(for:before:limit:)` throw `error` until it is set back to nil.
    public func setFetchMessagesError(_ error: (any Error)?) {
        fetchMessagesError = error
    }

    /// Makes every `deleteTranscripts(for:)` throw `error`, deleting nothing, until it is set back to nil.
    public func setDeleteTranscriptsError(_ error: (any Error)?) {
        deleteTranscriptsError = error
    }

    /// Makes every `findMessage(id:conversationID:)` throw `error` until it is set back to nil.
    public func setFindMessageByIDError(_ error: (any Error)?) {
        findMessageByIDError = error
    }

    /// Holds the next `appendAmendment(_:conversationID:)` until `release` is signaled, signaling `entered` once it is
    /// held. With `error`, or for a caller cancelled meanwhile, it then throws, appending nothing.
    public func installAmendmentGate(entered: AsyncSemaphore, release: AsyncSemaphore, error: (any Error)? = nil) {
        amendmentGate = (entered, release, error)
    }

    public func addMessage(_ message: ChatMessage) {
        messages.append(message)
    }

    // MARK: - Write

    public func appendMessage(_ message: ChatMessage) async throws {
        try failIfUnstorable(message)
        messages.append(message)
    }

    public func appendMessages(_ messages: [ChatMessage]) async throws {
        self.messages.append(contentsOf: messages)
    }

    public func appendAmendment(_ amendment: TranscriptAmendment, conversationID: UUID) async throws {
        if let gate = amendmentGate {
            amendmentGate = nil
            await gate.entered.signal()
            await gate.release.wait()
            if let error = gate.error { throw error }
            try Task.checkCancellation()
        }
        amendments.append((amendment, conversationID))
    }

    public func appendNote(_ note: TimelineNote) async throws {
        notes.append(note)
    }

    /// Mirrors `FileTranscriptStore.storeEncryptedMessage(_:fromArchive:)`.
    public func storeEncryptedMessage(_ message: ChatMessage, fromArchive: Bool) async throws -> EncryptedMessageStoreOutcome {
        let stored = applyAmendments(to: messages.filter { $0.conversationID == message.conversationID })
        if let serverID = message.serverID, let match = stored.first(where: { $0.serverID == serverID }) {
            guard match.isUndecryptable, !match.isRetracted, !message.isUndecryptable, match.isOutgoing == message.isOutgoing
            else { return .duplicate }
            amendments.append((.decrypted(match, as: message), message.conversationID))
            return .upgraded(placeholderID: match.id, timestamp: match.timestamp)
        }
        if message.serverID == nil || fromArchive, let stanzaID = message.stanzaID {
            let isDuplicate = stored.contains { row in
                guard row.stanzaID == stanzaID, !fromArchive || row.serverID == nil else { return false }
                return message.isOutgoing ? row.isOutgoing : row.isReceived(from: message.fromJID, as: message.roomSender)
            }
            if isDuplicate { return .duplicate }
        }
        try failIfUnstorable(message)
        messages.append(message)
        return .inserted
    }

    // MARK: - Read

    public func fetchMessages(for conversationID: UUID, before: Date?, limit: Int) async throws -> [ChatMessage] {
        fetchedLimits.append(limit)
        if let gate = fetchMessagesGate {
            fetchMessagesGate = nil
            await gate.entered.signal()
            await gate.release.wait()
        }
        if let fetchMessagesError { throw fetchMessagesError }
        var filtered = messages.filter { $0.conversationID == conversationID }
        if let before {
            filtered = filtered.filter { $0.timestamp < before }
        }
        // As in the file store: of two messages with one timestamp, the one appended later is the newer.
        let newestFirst = filtered.enumerated().sorted { lhs, rhs in
            lhs.element.timestamp == rhs.element.timestamp ? lhs.offset > rhs.offset : lhs.element.timestamp > rhs.element.timestamp
        }
        var result = newestFirst.prefix(limit).map(\.element)
        result = applyAmendments(to: result)
        return result
    }

    public func fetchMessages(for conversationID: UUID, on date: Date) async throws -> [ChatMessage] {
        var filtered = messages.filter {
            $0.conversationID == conversationID && Self.dayCalendar.isDate($0.timestamp, inSameDayAs: date)
        }
        filtered = applyAmendments(to: filtered)
        return filtered.sorted { $0.timestamp < $1.timestamp }
    }

    public func fetchNotes(for conversationID: UUID, since: Date?, before: Date?) async throws -> [TimelineNote] {
        if let gate = fetchNotesGate {
            fetchNotesGate = nil
            await gate.entered.signal()
            await gate.release.wait()
        }
        return notes.filter { note in
            guard note.conversationID == conversationID else { return false }
            if let since, note.timestamp < since { return false }
            if let before, note.timestamp >= before { return false }
            return true
        }.sorted { $0.timestamp < $1.timestamp }
    }

    // MARK: - Lookup

    public func findMessage(id: UUID, conversationID: UUID) async throws -> ChatMessage? {
        if let findMessageByIDError { throw findMessageByIDError }
        let match = messages.first { $0.id == id && $0.conversationID == conversationID }
        guard var message = match else { return nil }
        message = applyAmendments(to: [message]).first ?? message
        return message
    }

    public func findMessage(stanzaID: String, conversationID: UUID) async throws -> ChatMessage? {
        let match = messages.first { $0.stanzaID == stanzaID && $0.conversationID == conversationID }
        guard var message = match else { return nil }
        message = applyAmendments(to: [message]).first ?? message
        return message
    }

    public func findMessages(stanzaID: String, conversationID: UUID) async throws -> [ChatMessage] {
        findMessages(in: conversationID, withID: stanzaID) { $0.stanzaID == stanzaID }
    }

    public func findMessages(stanzaOrOriginID id: String, conversationID: UUID) async throws -> [ChatMessage] {
        findMessages(in: conversationID, withID: id) { $0.stanzaID == id || $0.originID == id }
    }

    private func findMessages(in conversationID: UUID, withID id: String, where predicate: (ChatMessage) -> Bool) -> [ChatMessage] {
        searchedStanzaIDs.append(id)
        let matched = messages.filter { $0.conversationID == conversationID && predicate($0) }
        // As in the file store: the newest day's matches first, and within a day in the order they were appended.
        let newestDayFirst = matched.enumerated().sorted { lhs, rhs in
            let lhsDay = Self.dayCalendar.startOfDay(for: lhs.element.timestamp)
            let rhsDay = Self.dayCalendar.startOfDay(for: rhs.element.timestamp)
            return lhsDay == rhsDay ? lhs.offset < rhs.offset : lhsDay > rhsDay
        }
        return applyAmendments(to: newestDayFirst.map(\.element))
    }

    public func findMessage(serverID: String, conversationID: UUID) async throws -> ChatMessage? {
        applyAmendments(to: messages.filter { $0.conversationID == conversationID }).first { $0.serverID == serverID }
    }

    public func messageExists(serverID: String, conversationID: UUID) async throws -> Bool {
        try await findMessage(serverID: serverID, conversationID: conversationID) != nil
    }

    public func messageExists(stanzaID: String, fromJID: String, as roomSender: RoomSenderIdentity?, conversationID: UUID) async throws -> Bool {
        // Match FileTranscriptStore: outgoing rows store `fromJID` as the
        // recipient, so an unfiltered match would shadow fresh inbound stanzas.
        messages.contains {
            $0.stanzaID == stanzaID
                && $0.isReceived(from: fromJID, as: roomSender)
                && $0.conversationID == conversationID
        }
    }

    public func findCall(_ callID: String, conversationID: UUID) async throws -> ChatMessage? {
        applyAmendments(to: messages.filter { $0.conversationID == conversationID }).first { $0.call?.has(callID: callID) == true }
    }

    // MARK: - Days

    public func transcriptDays(for conversationID: UUID) async throws -> [Date] {
        let timestamps = messages.filter { $0.conversationID == conversationID }.map(\.timestamp)
            + notes.filter { $0.conversationID == conversationID }.map(\.timestamp)
        return Set(timestamps.map { Self.dayCalendar.startOfDay(for: $0) }).sorted(by: >)
    }

    public func matchingMessages(_ query: String, in conversationID: UUID, on day: Date) async throws -> [ChatMessage] {
        matchedDays.append(TranscriptDay(conversationID: conversationID, date: day))
        return try await fetchMessages(for: conversationID, on: day).filter { $0.matchesSearch(query) }
    }

    // MARK: - Lifecycle

    public func deleteTranscripts(for conversationID: UUID) async throws {
        if let deleteTranscriptsError { throw deleteTranscriptsError }
        deletedTranscriptConversationIDs.append(conversationID)
        messages.removeAll { $0.conversationID == conversationID }
        // Conversation-targeted amendments are kept (orphaned but harmless) for mock simplicity.
    }

    public func writeMetadata(_ metadata: TranscriptMetadata, for conversationID: UUID) async throws {}

    // MARK: - Amendment Application

    private func applyAmendments(to messages: [ChatMessage]) -> [ChatMessage] {
        let targets = amendmentsByTarget()
        var result = messages
        for index in result.indices {
            for amendment in targets[result[index].id] ?? [] {
                result[index].apply(amendment)
            }
        }
        return result
    }

    /// Each stored message's amendments, by its id, resolved as FileTranscriptStore resolves them: UUID authoritative,
    /// then stanzaID, then serverID. A plain OR would let a stale stanzaID override the UUID intent. An amendment without
    /// a UUID goes to the conversation's last message stored with that id, and a server id an amendment assigns routes
    /// the later amendments that target it.
    private func amendmentsByTarget() -> [UUID: [TranscriptAmendment]] {
        var stored: [UUID: ChatMessage] = [:]
        var stanzaToID: [UUID: [String: UUID]] = [:]
        var serverToID: [UUID: [String: UUID]] = [:]
        for message in messages {
            stored[message.id] = message
            if let stanzaID = message.stanzaID {
                stanzaToID[message.conversationID, default: [:]][stanzaID] = message.id
            }
            if let serverID = message.serverID {
                serverToID[message.conversationID, default: [:]][serverID] = message.id
            }
        }
        var targets: [UUID: [TranscriptAmendment]] = [:]
        for (amendment, conversationID) in amendments {
            let targetID: UUID? = if let messageID = amendment.targetMessageID {
                messageID
            } else if let stanzaID = amendment.targetStanzaID {
                stanzaToID[conversationID]?[stanzaID]
            } else if let serverID = amendment.targetServerID {
                serverToID[conversationID]?[serverID]
            } else {
                nil
            }
            guard let targetID, var message = stored[targetID], message.conversationID == conversationID else { continue }
            let serverID = message.serverID
            message.apply(amendment)
            if message.serverID != serverID, let assigned = message.serverID {
                serverToID[conversationID, default: [:]][assigned] = targetID
            }
            stored[targetID] = message
            targets[targetID, default: []].append(amendment)
        }
        return targets
    }
}
