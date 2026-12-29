import Foundation
import Logging

private let log = Logger(label: "im.ducko.core.transcripts")

/// File-based transcript storage using append-only JSONL files, one per UTC date per conversation.
public actor FileTranscriptStore: TranscriptStore {
    private let baseDirectory: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let fileHandle: @Sendable (URL) throws -> FileHandle

    /// In-memory index mapping conversationID → stanzaID → date string for single-file lookups in findMessage/messageExists.
    private var stanzaIndex: [UUID: [String: String]] = [:]

    /// In-memory index mapping conversationID → serverID → date string for single-file lookups in findMessage/messageExists.
    private var serverIndex: [UUID: [String: String]] = [:]

    /// In-memory index of message UUID → (conversationID, date string). Authoritative
    /// for amendment routing; disambiguates stanza ID collisions
    /// within a single per-day file.
    private var uuidIndex: [UUID: (UUID, String)] = [:]

    /// What each date file read so far held, by conversationID and date string, so looking for an ID that is stored
    /// nowhere, as an archive sync does for every new message, does not read the whole history each time.
    private var readFiles: [UUID: [String: ReadFile]] = [:]

    /// The stanza, origin, server and call IDs a date file held when it was `size` bytes long. Files are only ever
    /// appended to, also by another process, so one that still has that size holds the same.
    private struct ReadFile {
        let size: Int
        let ids: Set<String>
    }

    private static let newline = Data("\n".utf8)

    /// Creates a store using the default transcripts directory under `BuildEnvironment.appSupportDirectory`.
    public static func makeDefault() -> FileTranscriptStore {
        let dir = BuildEnvironment.appSupportDirectory.appendingPathComponent("Transcripts", isDirectory: true)
        return FileTranscriptStore(baseDirectory: dir)
    }

    public init(baseDirectory: URL) {
        self.init(baseDirectory: baseDirectory, openFileHandle: FileHandle.openOwnerOnlyForAppending(at:))
    }

    init(baseDirectory: URL, openFileHandle: @escaping @Sendable (URL) throws -> FileHandle) {
        self.baseDirectory = baseDirectory
        self.fileHandle = openFileHandle
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    // MARK: - Write

    public func appendMessage(_ message: ChatMessage) throws {
        let dateString = Self.dateString(for: message.timestamp)
        let fileURL = transcriptFileURL(conversationID: message.conversationID, dateString: dateString)
        // Copied before the record is written: once the record exists, the message can be retracted, also by another process,
        // and the copy has to be there to be removed.
        let (message, keptFiles) = keepingSentFiles(of: message)
        do {
            try appendRecord(TranscriptRecord.from(message), to: fileURL, conversationID: message.conversationID)
        } catch {
            if let keptFiles { try? FileManager.default.removeItem(at: keptFiles) }
            throw error
        }
        indexEntry(id: message.id, stanzaID: message.stanzaID, serverID: message.serverID, conversationID: message.conversationID, dateString: dateString)
    }

    public func appendMessages(_ messages: [ChatMessage]) async throws {
        guard !messages.isEmpty else { return }

        // Group by (conversationID, date) to minimize file opens
        var grouped: [(key: (UUID, String), messages: [ChatMessage])] = []
        var groupMap: [String: Int] = [:]
        for message in messages {
            let dateString = Self.dateString(for: message.timestamp)
            let key = "\(message.conversationID)|\(dateString)"
            if let index = groupMap[key] {
                grouped[index].messages.append(message)
            } else {
                groupMap[key] = grouped.count
                grouped.append((key: (message.conversationID, dateString), messages: [message]))
            }
        }

        for group in grouped {
            let fileURL = transcriptFileURL(conversationID: group.key.0, dateString: group.key.1)
            try ensureDirectoryExists(for: group.key.0)
            let handle = try fileHandle(fileURL)
            defer { try? handle.close() }

            for message in group.messages {
                let record = TranscriptRecord.from(message)
                try writeRecord(record, to: handle)
                indexEntry(id: message.id, stanzaID: message.stanzaID, serverID: message.serverID, conversationID: group.key.0, dateString: group.key.1)
            }
        }
    }

    public func appendAmendment(_ amendment: TranscriptAmendment, conversationID: UUID) throws {
        // Amendments must land in the SAME daily file as the target message because
        // applyAmendments runs per-file. If the amendment's date differs from the
        // message's date, the per-file stanzaToID map won't resolve the target and
        // the amendment is silently dropped. Resolve via the in-memory index first
        // (verifying the conversationID matches to reject cross-conversation
        // stanzaID collisions), then scan this conversation's files. Fail closed
        // if the target cannot be located — writing to an arbitrary date file
        // would leave a dangling amendment record that may later attach to an
        // unrelated message with a colliding stanzaID.
        guard let dateString = resolveAmendmentDate(amendment: amendment, conversationID: conversationID) else {
            // Privacy policy: identifiers only at debug. Warning carries
            // action so missing-target rates stay observable.
            log.warning("Amendment target not found (action=\(amendment.action.rawValue))")
            log.debug("Amendment target not found in conversation \(conversationID): messageID=\(amendment.targetMessageID?.uuidString ?? "nil") stanzaID=\(amendment.targetStanzaID ?? "nil") serverID=\(amendment.targetServerID ?? "nil")")
            return
        }
        if amendment.action == .retract, let messageID = amendment.targetMessageID {
            removeKeptFiles(ofMessage: messageID, conversationID: conversationID)
        }
        let fileURL = transcriptFileURL(conversationID: conversationID, dateString: dateString)
        let record = TranscriptRecord.from(amendment)
        try appendRecord(record, to: fileURL, conversationID: conversationID)
        Self.indexNewestDay(amendment.serverID, in: &serverIndex[conversationID, default: [:]], dateString: dateString)
    }

    public func appendNote(_ note: TimelineNote) async throws {
        let fileURL = transcriptFileURL(conversationID: note.conversationID, dateString: Self.dateString(for: note.timestamp))
        try appendRecord(TranscriptRecord.from(note), to: fileURL, conversationID: note.conversationID)
    }

    /// Runs without a suspension between the lookup and the write, so the live and archive paths cannot both store a
    /// copy of one message.
    public func storeEncryptedMessage(_ message: ChatMessage, fromArchive: Bool) async throws -> EncryptedMessageStoreOutcome {
        let conversationID = message.conversationID
        if let serverID = message.serverID, let stored = try findMessage(serverID: serverID, conversationID: conversationID) {
            // A server id is the server's to choose, so one that names a message of the other direction upgrades nothing.
            guard stored.isUndecryptable, !stored.isRetracted, !message.isUndecryptable,
                  stored.isOutgoing == message.isOutgoing
            else { return .duplicate }
            try appendAmendment(.decrypted(stored, as: message), conversationID: conversationID)
            return .upgraded(placeholderID: stored.id, timestamp: stored.timestamp)
        }
        // A message id restarts with each client, so it is a key only where no server id tells two messages apart.
        if message.serverID == nil || fromArchive, let stanzaID = message.stanzaID {
            let matches = try lookupMessage(stanzaID: stanzaID, conversationID: conversationID) { stored in
                if fromArchive, stored.serverID != nil { return false }
                return message.isOutgoing ? stored.isOutgoing : stored.isReceived(from: message.fromJID, as: message.roomSender)
            }
            if matches != nil { return .duplicate }
        }
        try appendMessage(message)
        return .inserted
    }

    /// Locates the date file containing the amendment's target message within `conversationID`.
    /// Returns nil if the target cannot be found in the indexes or by scanning the conversation's files.
    private func resolveAmendmentDate(amendment: TranscriptAmendment, conversationID: UUID) -> String? {
        // UUID is authoritative — never fall through to stanzaID/serverID,
        // which can collide across senders and leave a dangling record in
        // the wrong file.
        if let messageID = amendment.targetMessageID {
            if let (indexedConv, date) = uuidIndex[messageID], indexedConv == conversationID { return date }
            return scanConversationForTarget(amendment: amendment, conversationID: conversationID)
        }
        if let stanzaID = amendment.targetStanzaID, let date = stanzaIndex[conversationID]?[stanzaID] { return date }
        if let serverID = amendment.targetServerID, let date = serverIndex[conversationID]?[serverID] { return date }
        return scanConversationForTarget(amendment: amendment, conversationID: conversationID)
    }

    /// Scans the given conversation's transcript files for the amendment's target message.
    /// Populates the in-memory indexes for any matching message found. Newest files first.
    private func scanConversationForTarget(amendment: TranscriptAmendment, conversationID: UUID) -> String? {
        guard let dateFiles = try? listDateFiles(for: conversationID) else { return nil }
        for (dateString, fileURL) in dateFiles {
            guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { continue }
            let lines = data.split(separator: UInt8(ascii: "\n"))
            for line in lines {
                guard !line.isEmpty,
                      let record = try? decoder.decode(TranscriptRecord.self, from: Data(line))
                else { continue }
                switch record {
                case let .message(entry):
                    if amendmentMatches(amendment, entry: entry) {
                        indexEntry(id: entry.id, stanzaID: entry.stanzaID, serverID: entry.serverID, conversationID: conversationID, dateString: dateString)
                        return dateString
                    }
                case let .amendment(entry):
                    // A server ID recorded after the message was stored lives in the message's file too.
                    if amendmentMatches(amendment, assignment: entry) {
                        Self.indexNewestDay(entry.serverID, in: &serverIndex[conversationID, default: [:]], dateString: dateString)
                        return dateString
                    }
                case .note:
                    continue
                }
            }
        }
        return nil
    }

    /// Returns true when `entry` matches the amendment's target.
    /// UUID is authoritative when present; no fallback to stanzaID/serverID.
    private func amendmentMatches(_ amendment: TranscriptAmendment, entry: TranscriptRecord.MessageEntry) -> Bool {
        if let uuid = amendment.targetMessageID { return entry.id == uuid }
        if let sid = amendment.targetStanzaID { return entry.stanzaID == sid }
        if let srvid = amendment.targetServerID { return entry.serverID == srvid }
        return false
    }

    /// Returns true when `assignment` records the server ID a server-ID-only amendment targets.
    private func amendmentMatches(_ amendment: TranscriptAmendment, assignment: TranscriptRecord.AmendmentEntry) -> Bool {
        guard amendment.targetMessageID == nil, amendment.targetStanzaID == nil,
              let srvid = amendment.targetServerID
        else { return false }
        return assignment.serverID == srvid
    }

    /// Populates the uuid/stanza/server indexes for a message that is written or found by a scan. Reads fill only
    /// the uuid index: a stanza or server ID can recur within a conversation, since each sender picks its own, and
    /// reading an older day before the newer one is indexed would point the ID at the older message.
    private func indexEntry(id: UUID, stanzaID: String?, serverID: String?, conversationID: UUID, dateString: String) {
        uuidIndex[id] = (conversationID, dateString)
        Self.indexNewestDay(stanzaID, in: &stanzaIndex[conversationID, default: [:]], dateString: dateString)
        Self.indexNewestDay(serverID, in: &serverIndex[conversationID, default: [:]], dateString: dateString)
    }

    /// A recurring ID keeps its newest day, the one the newest-first scan resolves, so writing an older message, as an
    /// archive sync does, leaves later amendments on the newer one.
    private static func indexNewestDay(_ id: String?, in index: inout [String: String], dateString: String) {
        guard let id else { return }
        if let indexedDate = index[id], indexedDate > dateString { return }
        index[id] = dateString
    }

    // MARK: - Sent Files

    /// Copies the files that Ducko itself will remove into the message's own folder, which goes with the message: those the
    /// user sent from a session folder or from another message's kept files.
    ///
    /// Returns the message as it is to be stored, and that folder when a file was copied. When a file can't be copied, an
    /// upload is stored without it. A direct send keeps the path, which the running transfer still reads.
    private func keepingSentFiles(of message: ChatMessage) -> (message: ChatMessage, folder: URL?) {
        guard message.isOutgoing else { return (message, nil) }
        let folder = keptFilesFolder(ofMessage: message.id, conversationID: message.conversationID)
        var stored = message
        var hasCopies = false
        for (index, attachment) in message.attachments.enumerated() {
            guard let file = attachment.fileSentFromHere, SessionFiles.contains(file) || isKept(file) else { continue }
            do {
                try ensureDirectoryExists(for: message.conversationID)
                try FileManager.default.createOwnerOnlyDirectory(at: folder)
                let copy = folder.appending(path: file.lastPathComponent, directoryHint: .notDirectory)
                // Copied from what a link points at, since the link's target can go too.
                try FileManager.default.copyItem(at: file.resolvingSymlinksInPath(), to: copy)
                stored.attachments[index] = attachment.keepingSentFile(at: copy)
                hasCopies = true
            } catch {
                log.warning("A sent file could not be kept with its message")
                log.debug("Keeping a sent file failed with: \(error)")
                if !hasCopies { try? FileManager.default.removeItem(at: folder) }
                stored.attachments[index] = attachment.keepingSentFile(at: nil)
            }
        }
        return (stored, hasCopies ? folder : nil)
    }

    /// Whether `file` lies in this store, as a file kept with a message does.
    private func isKept(_ file: URL) -> Bool {
        file.resolvingSymlinksInPath().path.hasPrefix(baseDirectory.resolvingSymlinksInPath().path + "/")
    }

    private func removeKeptFiles(ofMessage messageID: UUID, conversationID: UUID) {
        let folder = keptFilesFolder(ofMessage: messageID, conversationID: conversationID)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        do {
            try FileManager.default.removeItem(at: folder)
        } catch {
            log.warning("The kept file of a retracted message could not be removed")
            log.debug("Removing the kept file of a retracted message failed with: \(error)")
        }
    }

    private func keptFilesFolder(ofMessage messageID: UUID, conversationID: UUID) -> URL {
        conversationDirectory(for: conversationID)
            .appending(path: "Attachments", directoryHint: .isDirectory)
            .appending(path: messageID.uuidString, directoryHint: .isDirectory)
    }

    // MARK: - Read

    public func fetchMessages(for conversationID: UUID, before: Date?, limit: Int) async throws -> [ChatMessage] {
        let dateFiles = try listDateFiles(for: conversationID)
        var result: [ChatMessage] = []

        for (dateString, fileURL) in dateFiles {
            // Skip files that are entirely after the `before` cutoff
            if let before, let fileDate = Self.parseDate(dateString), fileDate > before {
                continue
            }

            let messages = try readAndMaterialize(fileURL: fileURL, conversationID: conversationID)
            let filtered: [ChatMessage] = if let before {
                messages.filter { $0.timestamp < before }
            } else {
                messages
            }

            result.append(contentsOf: filtered)
            if result.count >= limit { break }
        }

        // Among messages of the same second, the one written later is the newer.
        return Array(Self.oldestFirst(result).reversed().prefix(limit))
    }

    public func fetchMessages(for conversationID: UUID, on date: Date) async throws -> [ChatMessage] {
        let dateStr = Self.dateString(for: date)
        let fileURL = transcriptFileURL(conversationID: conversationID, dateString: dateStr)
        return try Self.oldestFirst(readAndMaterialize(fileURL: fileURL, conversationID: conversationID))
    }

    public func fetchNotes(for conversationID: UUID, since: Date?, before: Date?) async throws -> [TimelineNote] {
        // A note lives in the file of its own day, so a file is skipped when its whole day lies outside the bounds.
        let sinceDay = since.map(Self.dateString(for:))
        let beforeDay = before.map(Self.dateString(for:))
        var result: [TimelineNote] = []
        for (dateString, fileURL) in try listDateFiles(for: conversationID) {
            if let sinceDay, dateString < sinceDay { continue }
            if let beforeDay, dateString > beforeDay { continue }
            result.append(contentsOf: readNotes(fileURL: fileURL, conversationID: conversationID).filter { note in
                if let since, note.timestamp < since { return false }
                if let before, note.timestamp >= before { return false }
                return true
            })
        }
        return result.sorted { $0.timestamp < $1.timestamp }
    }

    // MARK: - Lookup

    public func findMessage(id: UUID, conversationID: UUID) async throws -> ChatMessage? {
        // Fast path: uuid index points at the file containing this message.
        if let (indexedConv, dateString) = uuidIndex[id], indexedConv == conversationID {
            let fileURL = transcriptFileURL(conversationID: conversationID, dateString: dateString)
            let messages = try readAndMaterialize(fileURL: fileURL, conversationID: conversationID)
            if let match = messages.first(where: { $0.id == id }) {
                return match
            }
        }
        // Slow path: scan all date files for the matching UUID.
        return try findMessage(in: conversationID) { $0.id == id }
    }

    public func findMessage(stanzaID: String, conversationID: UUID) async throws -> ChatMessage? {
        try lookupMessage(stanzaID: stanzaID, conversationID: conversationID) { _ in true }
    }

    public func findMessages(stanzaID: String, conversationID: UUID) async throws -> [ChatMessage] {
        try findMessages(in: conversationID, withID: stanzaID) { $0.stanzaID == stanzaID }
    }

    public func findMessages(stanzaOrOriginID id: String, conversationID: UUID) async throws -> [ChatMessage] {
        try findMessages(in: conversationID, withID: id) { $0.stanzaID == id || $0.originID == id }
    }

    /// Looks in every file that can hold `id`, not only the day `stanzaIndex` names: that index holds one day per
    /// stanzaID, and callers need the messages with a colliding ID in the other files too.
    private func findMessages(in conversationID: UUID, withID id: String, where predicate: (ChatMessage) -> Bool) throws -> [ChatMessage] {
        try listDateFiles(for: conversationID, thatCanHold: id).flatMap { _, fileURL in
            try readAndMaterialize(fileURL: fileURL, conversationID: conversationID).filter(predicate)
        }
    }

    public func findMessage(serverID: String, conversationID: UUID) throws -> ChatMessage? {
        // Fast path: check server index to read only one file.
        if let dateString = serverIndex[conversationID]?[serverID] {
            let fileURL = transcriptFileURL(conversationID: conversationID, dateString: dateString)
            let messages = try readAndMaterialize(fileURL: fileURL, conversationID: conversationID)
            if let match = messages.first(where: { $0.serverID == serverID }) {
                return match
            }
        }
        // Slow path: scan the date files that can hold it
        return try findMessage(in: conversationID, withID: serverID) { $0.serverID == serverID }
    }

    public func messageExists(serverID: String, conversationID: UUID) async throws -> Bool {
        try findMessage(serverID: serverID, conversationID: conversationID) != nil
    }

    public func messageExists(stanzaID: String, fromJID: String, as roomSender: RoomSenderIdentity?, conversationID: UUID) async throws -> Bool {
        // Inbound-only dedup: outgoing 1:1 rows persist `fromJID` as the RECIPIENT (so carbons can find them), so
        // matching outgoing rows would let an inbound from bob alias an outgoing alice→bob row and be dropped.
        try lookupMessage(stanzaID: stanzaID, conversationID: conversationID) { msg in
            msg.isReceived(from: fromJID, as: roomSender)
        } != nil
    }

    public func findCall(_ callID: String, conversationID: UUID) async throws -> ChatMessage? {
        try findMessage(in: conversationID, withID: callID) { $0.call?.has(callID: callID) == true }
    }

    /// The message stored under `stanzaID` that also satisfies `predicate`. The stanza index holds one day per stanzaID,
    /// so a miss there falls through to the per-file scan.
    private func lookupMessage(
        stanzaID: String, conversationID: UUID, where predicate: (ChatMessage) -> Bool
    ) throws -> ChatMessage? {
        let matches: (ChatMessage) -> Bool = { $0.stanzaID == stanzaID && predicate($0) }
        if let dateString = stanzaIndex[conversationID]?[stanzaID] {
            let fileURL = transcriptFileURL(conversationID: conversationID, dateString: dateString)
            if let match = try readAndMaterialize(fileURL: fileURL, conversationID: conversationID).first(where: matches) {
                return match
            }
        }
        return try findMessage(in: conversationID, withID: stanzaID, where: matches)
    }

    // MARK: - Days

    public func transcriptDays(for conversationID: UUID) async throws -> [Date] {
        try listDateFiles(for: conversationID).compactMap { Self.parseDate($0.dateString) }
    }

    public func matchingMessages(_ query: String, in conversationID: UUID, on day: Date) async throws -> [ChatMessage] {
        let fileURL = transcriptFileURL(conversationID: conversationID, dateString: Self.dateString(for: day))
        return try Self.oldestFirst(readAndMaterialize(fileURL: fileURL, conversationID: conversationID).filter { $0.matchesSearch(query) })
    }

    // MARK: - Lifecycle

    public func deleteTranscripts(for conversationID: UUID) async throws {
        let dir = conversationDirectory(for: conversationID)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
        stanzaIndex[conversationID] = nil
        serverIndex[conversationID] = nil
        readFiles[conversationID] = nil
        uuidIndex = uuidIndex.filter { $0.value.0 != conversationID }
    }

    public func writeMetadata(_ metadata: TranscriptMetadata, for conversationID: UUID) async throws {
        try ensureDirectoryExists(for: conversationID)
        let metaURL = conversationDirectory(for: conversationID).appendingPathComponent("meta.json")
        let metaEncoder = JSONEncoder()
        metaEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try metaEncoder.encode(metadata)
        try data.write(to: metaURL, options: .atomic)
    }

    private func conversationDirectory(for conversationID: UUID) -> URL {
        baseDirectory.appendingPathComponent(conversationID.uuidString, isDirectory: true)
    }

    private func transcriptFileURL(conversationID: UUID, dateString: String) -> URL {
        conversationDirectory(for: conversationID).appendingPathComponent("\(dateString).jsonl")
    }

    static func dateString(for date: Date) -> String {
        let calendar = Calendar(identifier: .gregorian)
        let components = calendar.dateComponents(in: .gmt, from: date)
        return String(format: "%04d-%02d-%02d", components.year!, components.month!, components.day!)
    }

    private static func parseDate(_ dateString: String) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let parts = dateString.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2])
        else { return nil }
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    /// A day's file holds messages in the order they were written, so one that arrived late, such as from the server
    /// archive or an import, follows newer ones. Timestamps are stored to the second, and the stable sort keeps messages
    /// of the same second in the order they were written.
    private static func oldestFirst(_ messages: [ChatMessage]) -> [ChatMessage] {
        messages.sorted { $0.timestamp < $1.timestamp }
    }

    private func ensureDirectoryExists(for conversationID: UUID) throws {
        let dir = conversationDirectory(for: conversationID)
        try FileManager.default.createOwnerOnlyDirectory(at: dir)
    }

    private func appendRecord(_ record: TranscriptRecord, to fileURL: URL, conversationID: UUID) throws {
        try ensureDirectoryExists(for: conversationID)
        let handle = try fileHandle(fileURL)
        defer { try? handle.close() }
        try writeRecord(record, to: handle)
    }

    private func writeRecord(_ record: TranscriptRecord, to handle: FileHandle) throws {
        var data = try encoder.encode(record)
        data.append(Self.newline)
        try handle.write(contentsOf: data)
    }

    /// Walks date files newest-first and returns the first message matching the predicate. With `id`, the predicate
    /// must match only messages with that stanza, origin, server or call ID, since files known not to hold it are skipped.
    private func findMessage(
        in conversationID: UUID, withID id: String? = nil, where predicate: (ChatMessage) -> Bool
    ) throws -> ChatMessage? {
        let dateFiles = try listDateFiles(for: conversationID, thatCanHold: id)
        for (_, fileURL) in dateFiles {
            let messages = try readAndMaterialize(fileURL: fileURL, conversationID: conversationID)
            if let match = messages.first(where: predicate) {
                return match
            }
        }
        return nil
    }

    /// Lists date files for a conversation, sorted newest first. With the stanza, origin, server or call ID `id`, it
    /// leaves out the files known not to hold it.
    private func listDateFiles(for conversationID: UUID, thatCanHold id: String? = nil) throws -> [(dateString: String, url: URL)] {
        let dir = conversationDirectory(for: conversationID)
        guard FileManager.default.fileExists(atPath: dir.path) else { return [] }
        let contents = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: id == nil ? nil : [.fileSizeKey])
        return contents
            .filter { $0.pathExtension == "jsonl" }
            .map { (dateString: $0.deletingPathExtension().lastPathComponent, url: $0) }
            .filter { dateString, url in
                guard let id, let file = readFiles[conversationID]?[dateString], !file.ids.contains(id) else { return true }
                return (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize != file.size
            }
            .sorted { $0.dateString > $1.dateString } // newest first
    }

    private func readAndMaterialize(fileURL: URL, conversationID: UUID) throws -> [ChatMessage] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let data = try Data(contentsOf: fileURL)
        guard !data.isEmpty else { return [] }

        var accumulator = MaterializationAccumulator()
        var amendments: [TranscriptAmendment] = []
        let dateString = fileURL.deletingPathExtension().lastPathComponent

        let lines = data.split(separator: UInt8(ascii: "\n"))
        for line in lines {
            guard !line.isEmpty else { continue }
            do {
                let record = try decoder.decode(TranscriptRecord.self, from: Data(line))
                switch record {
                case .message:
                    ingestMessageRecord(
                        record, conversationID: conversationID, dateString: dateString, into: &accumulator
                    )
                case .amendment:
                    if let amendment = record.toAmendment() {
                        amendments.append(amendment)
                    }
                case .note:
                    break
                }
            } catch {
                log.debug("Skipping malformed transcript line: \(error)")
            }
        }

        applyAmendments(amendments, to: &accumulator.messages, stanzaToID: accumulator.stanzaToID, serverToID: &accumulator.serverToID)
        let messages = accumulator.order.compactMap { accumulator.messages[$0] }
        readFiles[conversationID, default: [:]][dateString] = ReadFile(
            size: data.count, ids: Set(messages.lazy.flatMap { [$0.stanzaID, $0.originID, $0.serverID].compactMap(\.self) + ($0.call?.callIDs ?? []) })
        )
        return messages
    }

    private func readNotes(fileURL: URL, conversationID: UUID) -> [TimelineNote] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        // The substring check skips the JSON decode for the message and amendment lines that make up nearly every file.
        let marker = Data(#""type":"note""#.utf8)
        return data.split(separator: UInt8(ascii: "\n")).compactMap { line in
            guard line.firstRange(of: marker) != nil else { return nil }
            return try? decoder.decode(TranscriptRecord.self, from: Data(line)).toNote(conversationID: conversationID)
        }
    }

    /// Per-file materialization state. `order` preserves insertion order (the dict
    /// does not); the stanza/server-ID maps route amendments back to their messages.
    private struct MaterializationAccumulator {
        var messages: [UUID: ChatMessage] = [:]
        var order: [UUID] = []
        var stanzaToID: [String: UUID] = [:]
        var serverToID: [String: UUID] = [:]
    }

    private func ingestMessageRecord(
        _ record: TranscriptRecord,
        conversationID: UUID,
        dateString: String,
        into accumulator: inout MaterializationAccumulator
    ) {
        guard var msg = record.toChatMessage(conversationID: conversationID) else { return }
        msg.isDelivered = !msg.isOutgoing
        accumulator.messages[msg.id] = msg
        accumulator.order.append(msg.id)
        uuidIndex[msg.id] = (conversationID, dateString)
        if let sid = msg.stanzaID { accumulator.stanzaToID[sid] = msg.id }
        if let srvid = msg.serverID { accumulator.serverToID[srvid] = msg.id }
    }

    /// Applies amendment records to a mutable message dictionary. A recorded server ID routes the later amendments that
    /// target it.
    private func applyAmendments(
        _ amendments: [TranscriptAmendment],
        to messages: inout [UUID: ChatMessage],
        stanzaToID: [String: UUID],
        serverToID: inout [String: UUID]
    ) {
        for amendment in amendments {
            // UUID-bearing amendments fail closed: stanzaID/serverID fallback
            // would re-introduce the stanza ID collision risk this field
            // exists to prevent. Amendments without a UUID still resolve via
            // stanzaID/serverID: chat markers in a room or a private chat with one
            // of its occupants, and the moderations, receipts, markers and errors
            // stored before those named the message.
            let targetID: UUID? = if let uuid = amendment.targetMessageID {
                messages[uuid] != nil ? uuid : nil
            } else if let sid = amendment.targetStanzaID {
                stanzaToID[sid]
            } else if let srvid = amendment.targetServerID {
                serverToID[srvid]
            } else {
                nil
            }
            guard let targetID, var msg = messages[targetID] else { continue }

            let serverID = msg.serverID
            msg.apply(amendment)
            if msg.serverID != serverID, let assigned = msg.serverID {
                serverToID[assigned] = targetID
            }
            messages[targetID] = msg
        }
    }
}
