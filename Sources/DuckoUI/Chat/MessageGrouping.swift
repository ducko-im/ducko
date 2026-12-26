import DuckoCore
import Foundation

struct MessagePosition: Equatable {
    let isFirstInGroup: Bool
    let isLastInGroup: Bool
}

/// How far apart two messages may be and still stand in one group.
let messageGroupingInterval: TimeInterval = 120

/// A note between two messages ends the group before it and starts a new one after it, and so does the line above the
/// message `newMessagesStart`.
func computeMessagePositions(
    _ items: [TimelineItem],
    newMessagesStart: UUID? = nil,
    groupingInterval: TimeInterval = messageGroupingInterval
) -> [UUID: MessagePosition] {
    var positions: [UUID: MessagePosition] = [:]

    for (index, item) in items.enumerated() {
        guard case let .message(message) = item else { continue }
        let prevMessage = index > 0 ? items[index - 1].message : nil
        let nextMessage = index < items.count - 1 ? items[index + 1].message : nil

        let isFirstInGroup = message.id == newMessagesStart || !isSameGroup(message, as: prevMessage, interval: groupingInterval)
        let isLastInGroup = (nextMessage != nil && nextMessage?.id == newMessagesStart)
            || !isSameGroup(message, as: nextMessage, interval: groupingInterval)

        positions[message.id] = MessagePosition(isFirstInGroup: isFirstInGroup, isLastInGroup: isLastInGroup)
    }

    return positions
}

private extension TimelineItem {
    var message: ChatMessage? {
        if case let .message(message) = self { message } else { nil }
    }
}

private func isSameGroup(_ a: ChatMessage, as b: ChatMessage?, interval: TimeInterval) -> Bool {
    guard let b, a.isOutgoing == b.isOutgoing, a.fromJID == b.fromJID else { return false }
    return isWithin(interval, a.timestamp, b.timestamp)
}

private func isWithin(_ interval: TimeInterval, _ a: Date, _ b: Date) -> Bool {
    abs(a.timeIntervalSince(b)) <= interval
}

/// The uploads that start a group of the user's messages. Uploads follow the timeline, and each starts a group unless it
/// comes within `groupingInterval` of the user's own message or upload before it.
func uploadsStartingGroups(
    _ uploads: [FileTransferService.ActiveTransfer], after last: TimelineItem?,
    groupingInterval: TimeInterval = messageGroupingInterval
) -> Set<UUID> {
    var previous: Date? = if case let .message(message) = last, message.isOutgoing { message.timestamp } else { nil }
    var starting: Set<UUID> = []
    for upload in uploads {
        if previous.map({ !isWithin(groupingInterval, upload.startedAt, $0) }) ?? true {
            starting.insert(upload.id)
        }
        previous = upload.startedAt
    }
    return starting
}

/// An entry of a chat, as the grouping of files sees it.
enum FileGroupEntry {
    case message(ChatMessage)
    /// A note, which ends a run.
    case note
    /// A file being uploaded, which counts as the user's file-only message.
    case sendingFile(id: UUID, startedAt: Date)
}

extension ChatMessage {
    /// Whether the message's attachments are one image, which can be a tile of a grid.
    var isSingleImage: Bool {
        attachments.count == 1 && attachments[0].isImage
    }
}

/// The positions of the entries in runs drawn as one bubble: consecutive file-only messages from one sender, each within
/// `groupingInterval` of the one before it and on the same day. An entry outside a run of two or more has none. Text,
/// a reply, an edited or retracted message, a note or the line above the message `newMessagesStart` ends a run, and so
/// does a file whose encryption marks differ, since the run shows one set of them. A file with reactions stands alone as
/// well, because they hang over its bubble's edge, unless it is an image, which shows them on itself. The message
/// `listedMessageID`, whose reactions are all listed, counts as one with reactions even when the last one goes.
func computeFileGroupPositions(
    _ entries: [FileGroupEntry], newMessagesStart: UUID? = nil, listedMessageID: UUID? = nil,
    groupingInterval: TimeInterval = messageGroupingInterval
) -> [UUID: MessagePosition] {
    var runs: [[UUID]] = []
    var current: FileRun?
    for entry in entries {
        guard let member = FileRunMember(entry, listedMessageID: listedMessageID) else {
            current.map { runs.append($0.ids) }
            current = nil
            continue
        }
        if var run = current, member.id != newMessagesStart, run.admits(member, interval: groupingInterval) {
            run.add(member)
            current = run
        } else {
            current.map { runs.append($0.ids) }
            current = FileRun(member)
        }
    }
    current.map { runs.append($0.ids) }

    var positions: [UUID: MessagePosition] = [:]
    for run in runs where run.count > 1 {
        for (index, id) in run.enumerated() {
            positions[id] = MessagePosition(isFirstInGroup: index == 0, isLastInGroup: index == run.count - 1)
        }
    }
    return positions
}

private struct FileRunMember {
    let id: UUID
    let timestamp: Date
    /// Nil for a file being uploaded, which is the user's own.
    let message: ChatMessage?

    var isOutgoing: Bool {
        message?.isOutgoing ?? true
    }

    init?(_ entry: FileGroupEntry, listedMessageID: UUID?) {
        switch entry {
        case let .message(message):
            guard !message.attachments.isEmpty, !message.isRetracted, !message.isEdited, message.replyToID == nil,
                  message.shownBody == nil,
                  message.isSingleImage || (message.id != listedMessageID && message.reactions.allSatisfy(\.emojis.isEmpty)) else { return nil }
            self.id = message.id
            self.timestamp = message.timestamp
            self.message = message
        case .note:
            return nil
        case let .sendingFile(id, startedAt):
            self.id = id
            self.timestamp = startedAt
            self.message = nil
        }
    }
}

private struct FileRun {
    private(set) var ids: [UUID]
    private let isOutgoing: Bool
    private let fromJID: String?
    /// The first occupant id any of the run's messages carries, which every later one must agree with.
    private var occupantID: String?
    /// The encryption marks of the run's stored messages, which every later one must share. Nil while the run holds
    /// only uploads, whose marks are not known yet.
    private var encryptionMarks: EncryptionMarks?
    private var lastTimestamp: Date

    init(_ member: FileRunMember) {
        self.ids = [member.id]
        self.isOutgoing = member.isOutgoing
        self.fromJID = member.message?.fromJID
        self.occupantID = member.message?.roomSender?.occupantID
        self.encryptionMarks = member.message.map(EncryptionMarks.init)
        self.lastTimestamp = member.timestamp
    }

    func admits(_ member: FileRunMember, interval: TimeInterval) -> Bool {
        guard member.isOutgoing == isOutgoing, isWithin(interval, member.timestamp, lastTimestamp),
              Calendar.current.isDate(member.timestamp, inSameDayAs: lastTimestamp) else { return false }
        if let encryptionMarks, let message = member.message, EncryptionMarks(message) != encryptionMarks { return false }
        guard !isOutgoing, let fromJID else { return true }
        return member.message?.isReceived(from: fromJID, as: occupantID.map { RoomSenderIdentity(occupantID: $0) }) == true
    }

    mutating func add(_ member: FileRunMember) {
        ids.append(member.id)
        occupantID = occupantID ?? member.message?.roomSender?.occupantID
        encryptionMarks = encryptionMarks ?? member.message.map(EncryptionMarks.init)
        lastTimestamp = member.timestamp
    }
}

/// What a message's marks say about its encryption.
private struct EncryptionMarks: Equatable {
    let isEncrypted: Bool
    let isFromUntrustedDevice: Bool

    init(_ message: ChatMessage) {
        self.isEncrypted = message.isEncrypted
        self.isFromUntrustedDevice = message.isFromUntrustedDevice
    }
}
