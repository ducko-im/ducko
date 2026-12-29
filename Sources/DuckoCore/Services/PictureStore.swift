import Foundation
import Logging

private let log = Logger(label: "im.ducko.core.pictures")

/// The pictures shared as links that were downloaded in this run. Each is requested from its server once, whether it is shown,
/// opened, or saved first, and again only when its file is gone or could not be read. The files lie in the session folder until
/// Ducko quits. An encrypted picture is decrypted in memory to be shown, and written there readable only when the user opens
/// it.
public actor PictureStore {
    public enum PictureError: Error {
        /// The bytes are no picture, such as those of an error page.
        case notAPicture
        /// The file on this Mac is no longer the one that was sent.
        case changedSinceSent
    }

    private enum Entry {
        case downloading(Task<URL, any Error>)
        /// The picture as its server sent it.
        case stored(URL)
    }

    private let sessionFiles: SessionFiles
    private let download: FileTransferService.RemoteFileDownload
    /// The pictures by their link, whatever name each message gives them.
    private var entries: [RemoteFile.Source: Entry] = [:]
    /// The files the user opens the pictures from, by the name each message gives them. For an encrypted one they are readable
    /// copies, written when the user opened it. macOS clears temporary files one by one, so one can outlive its picture.
    private var openableFiles: [RemoteFile.Source: [String: URL]] = [:]
    /// Bounds the memory that many large pictures take at once, those on this Mac included.
    private let readLimiter = ConcurrencyLimiter(limit: 2)

    init(sessionFiles: SessionFiles, download: @escaping FileTransferService.RemoteFileDownload) {
        self.sessionFiles = sessionFiles
        self.download = download
    }

    /// The downloaded picture, encrypted when it was shared so. A call made while it downloads waits for that download,
    /// which goes on when the caller is cancelled.
    func file(for picture: RemoteFile) async throws -> URL {
        switch entries[picture.source] {
        // macOS clears temporary files that lie unused for days.
        case let .stored(file) where FileManager.default.fileExists(atPath: file.path):
            return file
        case let .downloading(task):
            return try await task.value
        case .stored, nil:
            let task = Task { try await store(picture) }
            entries[picture.source] = .downloading(task)
            return try await task.value
        }
    }

    /// Hands the picture's bytes to `body` and returns its result. When `body` throws `notAPicture`, or an encrypted picture
    /// can't be decrypted, the next request downloads the picture again.
    public nonisolated func read<T: Sendable>(_ picture: RemoteFile, _ body: @escaping @Sendable (Data) throws -> T) async throws -> T {
        let file = try await file(for: picture)
        do {
            return try await readLimiter.withPermit { try await Self.read(file, of: picture, body) }
        } catch {
            switch error {
            case PictureError.notAPicture, FileTransferService.FileTransferError.decryptionFailed:
                await forget(file, of: picture)
            default:
                break
            }
            throw error
        }
    }

    /// Hands the bytes of a picture on this Mac to `body` and returns its result.
    public nonisolated func read<T: Sendable>(localFile file: URL, _ body: @escaping @Sendable (Data) throws -> T) async throws -> T {
        try await readLimiter.withPermit { try await Self.read(file, body) }
    }

    /// Hands the bytes of a picture the user uploaded to `body` and returns its result. Throws `changedSinceSent` when the
    /// file is no longer the one that was sent.
    public nonisolated func read<T: Sendable>(sentFile: SentFile, _ body: @escaping @Sendable (Data) throws -> T) async throws -> T {
        try await readLimiter.withPermit { try await Self.read(sentFile, body) }
    }

    /// The file to open the picture from, under the name `picture` gives it. An encrypted one is first decrypted into a copy
    /// that only the user can read, which is kept for the next time.
    public func openableFile(for picture: RemoteFile) async throws -> URL {
        if let openable = openableFile(of: picture) { return openable }
        let file = try await file(for: picture)
        if let openable = openableFile(of: picture) { return openable }
        let written = switch picture.source {
        case .web:
            // Downloaded for a message that names it differently.
            try FileTransferService.placeReceivedFile(named: picture.name, in: sessionFiles.makeFolder()) {
                try FileManager.default.copyItem(at: file, to: $0)
            }
        case .encrypted:
            // Written while the bytes count against the pictures read at once.
            try await read(picture) { [sessionFiles] bytes in
                // A new folder holds nothing that the write could replace.
                try FileTransferService.placeReceivedFile(named: picture.name, in: sessionFiles.makeFolder()) { try bytes.writeOwnerOnly(to: $0) }
            }
        }
        if let openable = openableFile(of: picture) {
            // Another request wrote its copy meanwhile.
            try? FileManager.default.removeItem(at: written.deletingLastPathComponent())
            return openable
        }
        openableFiles[picture.source, default: [:]][picture.name] = written
        return written
    }

    private func openableFile(of picture: RemoteFile) -> URL? {
        guard let openable = openableFiles[picture.source]?[picture.name], FileManager.default.fileExists(atPath: openable.path) else { return nil }
        return openable
    }

    // MARK: - Downloading

    /// Downloads the picture and makes the outcome its entry: the file, or none after a failure, so the next request tries
    /// again.
    private func store(_ picture: RemoteFile) async throws -> URL {
        do {
            let file = try await fetch(picture)
            entries[picture.source] = .stored(file)
            // Copies of an earlier download may show something else. Those of an encrypted picture can't, since its key opens
            // only the file it was made for.
            if case .web = picture.source { openableFiles[picture.source] = [picture.name: file] }
            return file
        } catch {
            entries[picture.source] = nil
            log.warning("A picture could not be downloaded")
            log.debug("Downloading a picture failed with: \(error)")
            throw error
        }
    }

    private func fetch(_ picture: RemoteFile) async throws -> URL {
        let folder: URL
        do {
            folder = try sessionFiles.makeFolder()
        } catch {
            log.debug("Making a folder for a picture failed with: \(error)")
            throw FileTransferService.FileTransferError.downloadNotStored
        }
        do {
            switch picture.source {
            case let .web(url):
                let stagingURL = try FileTransferService.createStagingFile(in: folder, attributes: nil)
                try await download(url, stagingURL, FileTransferService.maxInMemoryFileSize)
                return try FileTransferService.saveReceivedFile(movingFrom: stagingURL, named: picture.name, in: folder)
            case let .encrypted(link):
                let stagingURL = try FileTransferService.createStagingFile(in: folder, attributes: [.posixPermissions: 0o600])
                try await download(link.downloadURL, stagingURL, FileTransferService.maxInMemoryFileSize)
                return stagingURL
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// Drops the picture's entry while it still holds `file`: a reader that fails late must not take a picture away that
    /// was downloaded again meanwhile.
    private func forget(_ file: URL, of picture: RemoteFile) {
        guard case .stored(file) = entries[picture.source] else { return }
        entries[picture.source] = nil
        openableFiles[picture.source] = nil
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    // MARK: - Reading

    @concurrent
    private static func read<T: Sendable>(_ file: URL, of picture: RemoteFile, _ body: @Sendable (Data) throws -> T) async throws -> T {
        switch picture.source {
        case .web: try await read(file, body)
        case let .encrypted(link): try body(FileTransferService.decryptFile(at: file, with: link))
        }
    }

    @concurrent
    private static func read<T: Sendable>(_ sentFile: SentFile, _ body: @Sendable (Data) throws -> T) async throws -> T {
        guard sentFile.isUnchanged else { throw PictureError.changedSinceSent }
        return try await read(sentFile.url, body)
    }

    @concurrent
    private static func read<T: Sendable>(_ file: URL, _ body: @Sendable (Data) throws -> T) async throws -> T {
        try body(Data(contentsOf: file))
    }
}
