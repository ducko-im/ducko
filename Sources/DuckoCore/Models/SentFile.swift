import Foundation

/// The file on this Mac that the user uploaded, as it was when it was sent.
public struct SentFile: Sendable, Codable, Equatable {
    public private(set) var path: String
    let size: Int64
    /// When the file's contents last changed, in seconds since the reference date. A `Date` would lose its fraction in a
    /// transcript.
    let modifiedAt: Double

    init(path: String, size: Int64, modificationDate: Date) {
        self.path = path
        self.size = size
        self.modifiedAt = modificationDate.timeIntervalSinceReferenceDate
    }

    public var url: URL {
        URL(filePath: path, directoryHint: .notDirectory)
    }

    /// The same file at another place, for a copy that keeps the change date.
    func moved(to url: URL) -> SentFile {
        var moved = self
        moved.path = url.path
        return moved
    }

    /// Whether the file still has the size and change date it was sent with.
    var isUnchanged: Bool {
        guard let file = try? FileTransferService.FileInfo(readingAttributesAt: url) else { return false }
        return file.sentFile == self
    }

    /// Whether a file, not a folder, is there, changed or not.
    var exists: Bool {
        (try? FileTransferService.FileInfo(readingAttributesAt: url)) != nil
    }
}

public extension Attachment {
    /// The file the user uploaded, while it can stand for what was sent: a document as long as it is there, and a picture
    /// only as long as it is unchanged, since it is shown as what the chat received.
    @concurrent
    func currentSentFile() async -> SentFile? {
        guard let sentFile, isImage ? sentFile.isUnchanged : sentFile.exists else { return nil }
        return sentFile
    }
}

public extension [ChatMessage] {
    /// The files the user uploaded with these messages that can stand for what was sent, by attachment id.
    @concurrent
    func currentSentFiles() async -> [UUID: SentFile] {
        var files: [UUID: SentFile] = [:]
        for attachment in lazy.flatMap(\.attachments) where attachment.sentFile != nil {
            files[attachment.id] = await attachment.currentSentFile()
        }
        return files
    }
}
