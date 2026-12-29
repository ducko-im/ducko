import CoreServices
import CryptoKit
import DuckoXMPP
import Foundation

extension FileTransferService {
    /// Fetches a web address into an existing file, refusing a body over `maxSize`.
    public typealias RemoteFileDownload = @Sendable (_ url: URL, _ fileURL: URL, _ maxSize: Int64) async throws -> Void

    /// The largest file shared as a link that is read into memory in one piece, as encrypted files and shown pictures are.
    nonisolated static let maxInMemoryFileSize: Int64 = 100 * 1024 * 1024

    /// The size of the authentication tag an encrypted file ends with (XEP-0454).
    private nonisolated static let encryptedFileTagLength = 16

    /// Downloads a file a peer linked to and saves it into `directory` the way `saveReceivedFile` does, with
    /// `fetchRemoteFile`'s checks.
    nonisolated static func downloadRemoteFile(
        from url: URL, named name: String, into directory: URL
    ) async throws -> (fileURL: URL, byteCount: Int64) {
        let stagingURL = try createStagingFile(attributes: nil)
        defer { try? FileManager.default.removeItem(at: stagingURL) }
        let byteCount = try await fetchRemoteFile(from: url, into: stagingURL, maxSize: maxDownloadSize, requiresLength: true, session: .shared)
        return try (saveReceivedFile(movingFrom: stagingURL, named: name, in: directory), byteCount)
    }

    /// Downloads and decrypts the file `link` shares, and returns its bytes. The encrypted bytes are staged in a file only
    /// the user can read, which is deleted whatever the outcome.
    nonisolated func decryptEncryptedFile(_ link: EncryptedFileLink) async throws -> Data {
        let stagingURL = try Self.createStagingFile(attributes: [.posixPermissions: 0o600])
        defer { try? FileManager.default.removeItem(at: stagingURL) }
        try await uncachedFileDownload(link.downloadURL, stagingURL, Self.maxInMemoryFileSize)
        return try Self.decryptFile(at: stagingURL, with: link)
    }

    /// The bytes of the file `link` shares, from its encrypted copy at `fileURL`. The file is AES-256-GCM encrypted with
    /// the link's IV and key, and its last 16 bytes are the tag, which a file cut off on the way does not match.
    nonisolated static func decryptFile(at fileURL: URL, with link: EncryptedFileLink) throws -> Data {
        let encrypted: Data
        do {
            encrypted = try Data(contentsOf: fileURL)
        } catch {
            throw FileTransferError.fileReadFailed(error.shownReason)
        }
        guard encrypted.count >= encryptedFileTagLength else { throw FileTransferError.decryptionFailed }
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: link.initializationVector),
                ciphertext: encrypted.dropLast(encryptedFileTagLength),
                tag: encrypted.suffix(encryptedFileTagLength)
            )
            return try AES.GCM.open(box, using: SymmetricKey(data: link.key))
        } catch {
            throw FileTransferError.decryptionFailed
        }
    }

    /// An empty file in `directory` under a name of its own, with `attributes`.
    nonisolated static func createStagingFile(
        in directory: URL = FileManager.default.temporaryDirectory, attributes: [FileAttributeKey: Any]?
    ) throws -> URL {
        let stagingURL = directory.appending(path: "ducko-download-\(UUID().uuidString)", directoryHint: .notDirectory)
        guard FileManager.default.createFile(atPath: stagingURL.path, contents: nil, attributes: attributes) else {
            throw FileTransferError.downloadNotStored
        }
        return stagingURL
    }

    /// Downloads a picture or an encrypted file as `fetchRemoteFile` does, through a session that keeps no cache, so its
    /// bytes are not also kept on disk. The server need not declare a length: an encrypted file that was cut off fails its
    /// tag, and a picture shows as far as it arrived.
    @Sendable
    public nonisolated static func fetchUncachedFile(from url: URL, into fileURL: URL, maxSize: Int64) async throws {
        _ = try await fetchRemoteFile(from: url, into: fileURL, maxSize: maxSize, requiresLength: false, session: uncachedSession)
    }

    private nonisolated static let uncachedSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    /// Downloads a file a peer linked to into `fileURL`, which exists. Only a web address is fetched, and only a 200 is
    /// kept. An error page or a partial response arrives as a status rather than an error, and saved under the file's
    /// name it would pass for the file. With `requiresLength`, the server must declare the body's length and every byte of
    /// it must arrive, since a body cut off where its framing allows an end reads as a finished one. Without it, a length
    /// is checked only where there is one that counts the bytes as they arrive. The body is streamed to disk and capped at
    /// `maxSize`.
    /// Returns how many bytes it wrote.
    private nonisolated static func fetchRemoteFile(
        from url: URL, into fileURL: URL, maxSize: Int64, requiresLength: Bool, session: URLSession
    ) async throws -> Int64 {
        guard url.isWebAddress else {
            throw FileTransferError.downloadFailed("The link is not a web address")
        }
        var request = URLRequest(url: url)
        // The declared length counts the bytes as sent, so a body decoded on arrival could not be checked against it.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                bytes.task.cancel()
                throw FileTransferError.downloadFailed("The file is not available at that link")
            }
            let encoding = http.value(forHTTPHeaderField: "Content-Encoding")
            let isEncoded = encoding.map { $0.lowercased() != "identity" } ?? false
            if requiresLength, isEncoded {
                bytes.task.cancel()
                throw FileTransferError.downloadFailed("The server sent the file in a form whose size cannot be checked")
            }
            let declaredLength = response.expectedContentLength >= 0 ? response.expectedContentLength : nil
            if requiresLength, declaredLength == nil {
                bytes.task.cancel()
                throw FileTransferError.downloadFailed("The server did not provide a file size")
            }
            if let declaredLength, declaredLength > maxSize {
                bytes.task.cancel()
                throw FileTransferError.fileTooLarge
            }
            return try await writeDownload(bytes, expectedLength: isEncoded ? nil : declaredLength, maxSize: maxSize, to: fileURL)
        } catch let error as FileTransferError {
            throw error
        } catch {
            throw FileTransferError.downloadFailed(error.localizedDescription)
        }
    }

    /// Streams a download to `fileURL`, which exists, in chunks, refusing a body over `maxSize` and one that does not come
    /// to exactly `expectedLength` bytes, when that is known.
    private nonisolated static func writeDownload(
        _ bytes: URLSession.AsyncBytes, expectedLength: Int64?, maxSize: Int64, to fileURL: URL
    ) async throws -> Int64 {
        let handle = try FileHandle(forWritingTo: fileURL)
        defer { try? handle.close() }
        let chunkSize = 64 * 1024
        var chunk: [UInt8] = []
        chunk.reserveCapacity(chunkSize)
        var total: Int64 = 0
        func write() throws {
            total += Int64(chunk.count)
            if let expectedLength, total > expectedLength {
                bytes.task.cancel()
                throw FileTransferError.downloadFailed("The download does not match the file size the server gave")
            }
            guard total <= maxSize else {
                bytes.task.cancel()
                throw FileTransferError.fileTooLarge
            }
            try handle.write(contentsOf: chunk)
            chunk.removeAll(keepingCapacity: true)
        }
        for try await byte in bytes {
            chunk.append(byte)
            if chunk.count == chunkSize { try write() }
        }
        try write()
        if let expectedLength, total != expectedLength {
            throw FileTransferError.downloadFailed("The download does not match the file size the server gave")
        }
        return total
    }

    /// Saves a file shared in a chat to the downloads folder. A picture comes from the store, so it is not downloaded again.
    /// Any other file, and a web picture over the store's size limit, is downloaded here.
    public nonisolated func saveToDownloads(_ file: RemoteFile, isPicture: Bool) async throws -> URL {
        let directory = downloadsDirectory
        switch file.source {
        case let .encrypted(link):
            guard isPicture else { return try await saveEncryptedFile(link, named: file.name) }
            return try await pictures.read(file) { try Self.saveReceivedFile($0, named: file.name, in: directory) }
        case let .web(url):
            if isPicture, let stored = try await storedPicture(file) {
                return try Self.placeReceivedFile(named: file.name, in: directory) { try FileManager.default.copyItem(at: stored, to: $0) }
            }
            return try await Self.downloadRemoteFile(from: url, named: file.name, into: directory).fileURL
        }
    }

    /// The store's file of a web picture, or nil for one over the store's size limit.
    private nonisolated func storedPicture(_ file: RemoteFile) async throws -> URL? {
        do {
            return try await pictures.file(for: file)
        } catch FileTransferError.fileTooLarge {
            return nil
        }
    }

    /// Writes a received file into `directory` under `name`, adding a number when that name is taken, and quarantines it
    /// like any other download. The name reaches here from a peer, so it is sanitized before it can become a path.
    nonisolated static func saveReceivedFile(_ data: Data, named name: String, in directory: URL) throws -> URL {
        try placeReceivedFile(named: name, in: directory) { try data.write(to: $0, options: .withoutOverwriting) }
    }

    /// Saves the bytes of a direct transfer as `saveReceivedFile` does, off the main actor, since copying a large file into
    /// a `Data` and writing it take long.
    @concurrent
    nonisolated static func saveReceivedFile(_ bytes: [UInt8], named name: String, in directory: URL) async throws -> URL {
        try saveReceivedFile(Data(bytes), named: name, in: directory)
    }

    /// Moves a downloaded file into `directory` under `name`, with the same naming and quarantine as `saveReceivedFile`.
    nonisolated static func saveReceivedFile(movingFrom stagingURL: URL, named name: String, in directory: URL) throws -> URL {
        try placeReceivedFile(named: name, in: directory) { try FileManager.default.moveItem(at: stagingURL, to: $0) }
    }

    /// The longest file name a received file is stored under. The file system takes 255, and a number or the suffix of a
    /// file still being written can come on top.
    private nonisolated static let maxFileNameLength = 230

    /// The length of `name` in UTF-16 units, as it is or decomposed, whichever is longer. APFS counts the decomposed name, and
    /// a few characters get shorter by that.
    private nonisolated static func fileNameLength(_ name: String) -> Int {
        max(name.utf16.count, name.decomposedStringWithCanonicalMapping.utf16.count)
    }

    /// The sanitized `name` cut to `maxFileNameLength`, keeping its extension.
    private nonisolated static func shortened(_ name: String) -> String {
        let scalars = name.unicodeScalars
        let fileExtension = scalars.lastIndex(of: ".").map { String(scalars[$0...]) } ?? ""
        let ending = fileNameLength(fileExtension) <= maxFileNameLength / 2 ? fileExtension : ""
        // By scalars, since one character can be as long as the whole name.
        var stem = scalars.dropLast(ending.unicodeScalars.count)
        while fileNameLength(String(stem)) + fileNameLength(ending) > maxFileNameLength { stem.removeLast() }
        return String(stem) + ending
    }

    /// Places a received file under the first free variant of its sanitized name, using `write`, which must fail with
    /// `CocoaError.fileWriteFileExists` rather than replace a file already there, then quarantines it.
    nonisolated static func placeReceivedFile(
        named name: String, in directory: URL, write: (URL) throws -> Void
    ) throws -> URL {
        let safeName = shortened(JingleFileDescription.sanitizeFileName(name))
        let nameURL = URL(filePath: safeName, directoryHint: .notDirectory)
        let stem = nameURL.deletingPathExtension().lastPathComponent
        let pathExtension = nameURL.pathExtension
        var written: URL?
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for number in 1 ... 1000 {
                let candidate = number == 1 ? safeName : [stem + " \(number)", pathExtension].filter { !$0.isEmpty }.joined(separator: ".")
                let fileURL = directory.appending(path: candidate, directoryHint: .notDirectory)
                do {
                    try write(fileURL)
                } catch CocoaError.fileWriteFileExists {
                    continue
                }
                written = fileURL
                break
            }
        } catch {
            throw FileTransferError.fileSaveFailed(error.shownReason)
        }
        guard var fileURL = written else {
            throw FileTransferError.fileSaveFailed("Every name for the file is taken")
        }

        var values = URLResourceValues()
        // The file came from a contact in a chat, which is the provenance Gatekeeper should tell the user about.
        values.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeInstantMessageAttachment as String]
        do {
            try fileURL.setResourceValues(values)
        } catch {
            // Unmarked, the file would open with none of the checks macOS gives a download, so it is not one this side
            // hands on as saved.
            try? FileManager.default.removeItem(at: fileURL)
            throw FileTransferError.fileSaveFailed(error.shownReason)
        }
        return fileURL
    }
}
