import DuckoTestSupport
import Foundation
import os
import Testing
@testable import DuckoCore

private func webPicture(_ path: String = "photo.png", name: String = "photo.png") -> RemoteFile {
    webPicture(at: URL(string: "https://upload.example.com/\(path)")!, name: name)
}

private func webPicture(at url: URL, name: String) -> RemoteFile {
    RemoteFile(source: .web(url), name: name)
}

private func encryptedPicture(_ fixture: EncryptedFileFixture, name: String = "photo.png") throws -> RemoteFile {
    try RemoteFile(source: .encrypted(#require(EncryptedFileLink(link: fixture.link))), name: name)
}

/// Every file below `root`, by path.
private func files(below root: URL) -> [URL] {
    let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
    return (enumerator?.allObjects as? [URL] ?? []).filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
}

private func isQuarantined(_ url: URL) throws -> Bool {
    var fresh = url
    fresh.removeAllCachedResourceValues()
    return try fresh.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties != nil
}

enum PictureStoreTests {
    struct Requests {
        enum Use: CaseIterable {
            case show, open, save
        }

        private static func use(_ use: Use, _ picture: RemoteFile, with service: FileTransferService) async throws {
            switch use {
            case .show: #expect(try await service.pictures.read(picture) { Array($0) } == [1, 2, 3])
            case .open: #expect(try await Data(contentsOf: service.pictures.openableFile(for: picture)) == Data([1, 2, 3]))
            case .save: #expect(try await Data(contentsOf: service.saveToDownloads(picture, isPicture: true)) == Data([1, 2, 3]))
            }
        }

        @Test(arguments: [[Use.show, .open, .save], [.save, .show, .open], [.open, .save, .show]])
        func `a picture shown, opened and saved is requested once, in any order`(uses: [Use]) async throws {
            let server = try #require(LoopbackHTTPServer(responses: [.init(status: 200, body: [1, 2, 3])]))
            defer { server.stop() }
            try await withTemporaryDirectory { directory in
                let service = await FileTransferService(
                    downloadsDirectory: directory.appending(path: "Downloads"), sessionFiles: SessionFiles(root: directory)
                )
                for use in uses {
                    try await Self.use(use, webPicture(at: server.url(path: "photo.png"), name: "photo.png"), with: service)
                }
                #expect(server.requests.count == 1)
            }
        }

        @Test func `uses that overlap wait for one request, which goes on when its first asker leaves`() async throws {
            let download = ScriptedDownload(.success([1, 2, 3]), isHeld: true)
            try await withTemporaryDirectory { directory in
                let service = await FileTransferService(
                    downloadsDirectory: directory.appending(path: "Downloads"), sessionFiles: SessionFiles(root: directory),
                    uncachedFileDownload: download.download
                )
                let first = Task { try await Self.use(.show, webPicture(), with: service) }
                try await eventually { download.requestCount == 1 }
                let others = Use.allCases.map { use in Task { try await Self.use(use, webPicture(), with: service) } }
                await leaveTimeForUnwantedWork()
                first.cancel()
                await download.release()

                for task in others { try await task.value }
                #expect(download.requestCount == 1)
            }
        }

        @Test func `a picture shared under two names is requested once, and opened and saved under each`() async throws {
            let download = ScriptedDownload(.success([1, 2, 3]))
            try await withTemporaryDirectory { directory in
                let service = await FileTransferService(
                    downloadsDirectory: directory.appending(path: "Downloads"), sessionFiles: SessionFiles(root: directory),
                    uncachedFileDownload: download.download
                )
                for name in ["pond.png", "ducks.png", "pond.png"] {
                    let opened = try await service.pictures.openableFile(for: webPicture(name: name))
                    #expect(opened.lastPathComponent == name)
                    #expect(try Data(contentsOf: opened) == Data([1, 2, 3]))
                    #expect(try isQuarantined(opened))
                }
                #expect(files(below: directory).count == 2)

                let saved = try await service.saveToDownloads(webPicture(name: "ducks.png"), isPicture: true)
                #expect(saved.lastPathComponent == "ducks.png")
                #expect(download.requestCount == 1)
            }
        }

        @Test func `a failed download is tried again, and a file that was cleared away is downloaded again`() async throws {
            let download = ScriptedDownload(.failure(.downloadFailed("Broken off")), .success([1, 2, 3]))
            try await withTemporaryDirectory { directory in
                let store = PictureStore(sessionFiles: SessionFiles(root: directory), download: download.download)

                await #expect(throws: FileTransferService.FileTransferError.self) { try await store.file(for: webPicture()) }
                #expect(files(below: directory).isEmpty)
                let file = try await store.file(for: webPicture())
                try FileManager.default.removeItem(at: file)

                #expect(try await store.read(webPicture()) { Array($0) } == [1, 2, 3])
                #expect(download.requestCount == 3)
            }
        }

        /// A web picture opened under the name it was downloaded with, one opened under another name, and an encrypted one.
        /// Only the first is downloaded again, since its opened file is the download itself.
        @Test(arguments: [(name: "photo.png", isEncrypted: false, downloads: 2), ("ducks.png", false, 1), ("photo.png", true, 1)])
        func `an opened file that was cleared away is made again`(name: String, isEncrypted: Bool, downloads: Int) async throws {
            let fixture = try EncryptedFileFixture(plaintext: [1, 2, 3])
            let server = ScriptedDownload(.success([1, 2, 3]))
            let picture = try isEncrypted ? encryptedPicture(fixture, name: name) : webPicture(name: name)
            try await withTemporaryDirectory { directory in
                let store = PictureStore(sessionFiles: SessionFiles(root: directory), download: isEncrypted ? fixture.download : server.download)
                if !isEncrypted { _ = try await store.openableFile(for: webPicture()) }
                let opened = try await store.openableFile(for: picture)
                try FileManager.default.removeItem(at: opened)

                let again = try await store.openableFile(for: picture)

                #expect(try Data(contentsOf: again) == Data([1, 2, 3]))
                #expect(again.lastPathComponent == name)
                #expect(server.requestCount + fixture.fetches.count == downloads)
            }
        }

        @Test func `a copy under another name opens while the picture is gone, and is made again once that is downloaded anew`() async throws {
            let download = ScriptedDownload(.success([1]), .failure(.downloadFailed("Offline")), .success([2]))
            try await withTemporaryDirectory { directory in
                let store = PictureStore(sessionFiles: SessionFiles(root: directory), download: download.download)
                let file = try await store.file(for: webPicture())
                let copy = try await store.openableFile(for: webPicture(name: "ducks.png"))
                try FileManager.default.removeItem(at: file)

                await #expect(throws: FileTransferService.FileTransferError.self) { try await store.file(for: webPicture()) }
                #expect(try await store.openableFile(for: webPicture(name: "ducks.png")) == copy)

                #expect(try await store.read(webPicture()) { Array($0) } == [2])
                #expect(try await Data(contentsOf: store.openableFile(for: webPicture(name: "ducks.png"))) == Data([2]))
            }
        }

        @Test func `a web picture is kept under its sanitized name and quarantined, and its size is limited`() async throws {
            let download = ScriptedDownload(.success([1]))
            try await withTemporaryDirectory { directory in
                let store = PictureStore(sessionFiles: SessionFiles(root: directory), download: download.download)

                let file = try await store.openableFile(for: webPicture(name: "../pond.png"))

                #expect(!file.lastPathComponent.contains("/") && file.lastPathComponent.hasSuffix("pond.png"))
                #expect(SessionFiles.contains(file))
                #expect(try isQuarantined(file))
                #expect(download.sizeLimits == [FileTransferService.maxInMemoryFileSize])
            }
        }

        /// The file system takes names of up to 255 characters, and image proxies make longer ones.
        @Test(arguments: [245, 300]) func `a picture with a long name is shown and opened`(length: Int) async throws {
            let name = String(repeating: "a", count: length) + ".png"
            let fixture = try EncryptedFileFixture(plaintext: [1])
            try await withTemporaryDirectory { directory in
                let sessionFiles = SessionFiles(root: directory)
                let web = PictureStore(sessionFiles: sessionFiles, download: ScriptedDownload(.success([1])).download)
                let encrypted = PictureStore(sessionFiles: sessionFiles, download: fixture.download)

                let files = try await [web.openableFile(for: webPicture(name: name)), encrypted.openableFile(for: encryptedPicture(fixture, name: name))]

                #expect(files.allSatisfy { $0.lastPathComponent.hasPrefix("aaa") && $0.pathExtension == "png" })
            }
        }

        @Test func `a session folder that can't be made fails the download without naming it`() async throws {
            try await withTemporaryDirectory { directory in
                let file = directory.appending(path: "no folder")
                try Data().write(to: file)
                let store = PictureStore(sessionFiles: SessionFiles(root: file), download: ScriptedDownload(.success([1])).download)

                let error = await #expect(throws: FileTransferService.FileTransferError.self) { try await store.file(for: webPicture()) }

                #expect(error?.localizedDescription == "Could not download the file: The download could not be stored")
            }
        }
    }

    struct UnreadablePictures {
        @Test func `bytes that are no picture are requested again by the next read`() async throws {
            let download = ScriptedDownload(.success(Array("<html>".utf8)), .success([1, 2, 3]))
            try await withTemporaryDirectory { directory in
                let store = PictureStore(sessionFiles: SessionFiles(root: directory), download: download.download)
                let read = { @Sendable (data: Data) throws -> Int in
                    guard data.first == 1 else { throw PictureStore.PictureError.notAPicture }
                    return data.count
                }

                await #expect(throws: PictureStore.PictureError.self) { try await store.read(webPicture(), read) }

                let count = try await store.read(webPicture(), read)
                #expect(count == 3)
                #expect(download.requestCount == 2)
            }
        }

        /// The first read holds its bytes while the entry is replaced, and fails only then.
        @Test func `a read that fails after the picture was downloaded anew leaves the new one`() async throws {
            let download = ScriptedDownload(.success([1]), .success([2]))
            try await withTemporaryDirectory { directory in
                let store = PictureStore(sessionFiles: SessionFiles(root: directory), download: download.download)
                let reads = HeldReads()
                defer { reads.release() }
                let late = Task {
                    try await store.read(webPicture()) { _ in
                        reads.hold()
                        throw PictureStore.PictureError.notAPicture
                    }
                }
                try await eventually { reads.running == 1 }
                try await FileManager.default.removeItem(at: store.file(for: webPicture()))
                let new = try await store.file(for: webPicture())
                reads.release()
                await #expect(throws: PictureStore.PictureError.self) { try await late.value }

                #expect(try await store.file(for: webPicture()) == new)
                #expect(FileManager.default.fileExists(atPath: new.path))
                #expect(download.requestCount == 2)
            }
        }
    }

    struct EncryptedPictures {
        private static let plaintext = Array("A picture only the chat's members can see.".utf8)

        private static func readableCopies(below root: URL) throws -> [URL] {
            try files(below: root).filter { try Data(contentsOf: $0).range(of: Data(plaintext)) != nil }
        }

        @Test func `a shown picture leaves no readable copy, and an opened one a single private one`() async throws {
            let fixture = try EncryptedFileFixture(plaintext: Self.plaintext)
            let picture = try encryptedPicture(fixture)
            try await withTemporaryDirectory { directory in
                let store = PictureStore(sessionFiles: SessionFiles(root: directory), download: fixture.download)

                #expect(try await store.read(picture) { Array($0) } == Self.plaintext)
                #expect(try Self.readableCopies(below: directory).isEmpty)
                #expect(fixture.fetches.map(\.mode) == [0o600])

                async let first = store.openableFile(for: picture)
                async let second = store.openableFile(for: picture)
                let opened = try await [first, second]

                #expect(opened[0] == opened[1])
                #expect(opened[0].lastPathComponent == "photo.png")
                #expect(try Self.readableCopies(below: directory).map(\.lastPathComponent) == ["photo.png"])
                #expect(try posixMode(of: opened[0]) == 0o600)
                #expect(try isQuarantined(opened[0]))
                // macOS clears temporary files one by one, and the readable copy can outlive the encrypted one.
                for file in files(below: directory) where file != opened[0] && file.lastPathComponent != "photo.png" {
                    try FileManager.default.removeItem(at: file)
                }
                #expect(files(below: directory).count == 1)
                #expect(try await store.openableFile(for: picture) == opened[0])
                #expect(fixture.fetches.count == 1)

                // Shown again, it is downloaded again, and still opens from that copy.
                #expect(try await store.read(picture) { Array($0) } == Self.plaintext)
                #expect(try await store.openableFile(for: picture) == opened[0])
                #expect(fixture.fetches.count == 2)
                #expect(try Self.readableCopies(below: directory).count == 1)
            }
        }

        @Test func `a wrong tag writes nothing, and the picture is requested again`() async throws {
            let fixture = try EncryptedFileFixture(plaintext: Self.plaintext, tampersWithTag: true)
            let picture = try encryptedPicture(fixture)
            try await withTemporaryDirectory { directory in
                let store = PictureStore(sessionFiles: SessionFiles(root: directory), download: fixture.download)

                for _ in 0 ..< 2 {
                    await #expect(throws: FileTransferService.FileTransferError.self) { try await store.openableFile(for: picture) }
                    #expect(files(below: directory).isEmpty)
                }
                #expect(fixture.fetches.count == 2)
            }
        }
    }

    struct Limits {
        @Test func `two pictures are read at once, whatever their kind, and the others wait`() async throws {
            let fixture = try EncryptedFileFixture(plaintext: [1])
            let encrypted = try encryptedPicture(fixture)
            try await withTemporaryDirectory { directory in
                let store = PictureStore(sessionFiles: SessionFiles(root: directory), download: fixture.download)
                let local = directory.appending(path: "local.png")
                try Data([1]).write(to: local)
                let sent = try FileTransferService.FileInfo(readingAttributesAt: local).sentFile
                // Downloaded before, so every read asks for its permit at once.
                for picture in [webPicture(), encrypted] { _ = try await store.file(for: picture) }
                let reads = HeldReads()
                defer { reads.release() }
                let tasks = [
                    Task { try await store.read(webPicture()) { _ in reads.hold() } },
                    Task { try await store.read(encrypted) { _ in reads.hold() } },
                    Task { try await store.read(localFile: local) { _ in reads.hold() } },
                    Task { try await store.read(sentFile: sent) { _ in reads.hold() } }
                ]
                try await eventually { reads.running >= 2 }
                await leaveTimeForUnwantedWork()
                reads.release()

                for task in tasks { try await task.value }
                #expect(reads.most == 2)
            }
        }

        @Test func `downloads under way hold no stored picture back from being read`() async throws {
            let held = ScriptedDownload(.success([1]), isHeld: true)
            try await withTemporaryDirectory { directory in
                let store = PictureStore(sessionFiles: SessionFiles(root: directory)) { url, fileURL, maxSize in
                    guard url.lastPathComponent == "stored.png" else { return try await held.download(url, fileURL, maxSize) }
                    try Data([7]).write(to: fileURL)
                }
                _ = try await store.file(for: webPicture("stored.png"))
                let downloads = (0 ..< 5).map { index in Task { try await store.read(webPicture("\(index).png")) { $0.count } } }
                try await eventually { held.requestCount == 5 }

                let stored = Task { try await store.read(webPicture("stored.png")) { Array($0) } }
                let bytes = try #require(try await boundedResult(of: stored, timeout: arrivalTimeout)).get()

                #expect(bytes == [7])
                for _ in downloads { await held.release() }
                for task in downloads { #expect(try await task.value == 1) }
            }
        }
    }

    /// A picture need not come with a length, unlike a file that is only saved.
    struct Framing {
        /// Saving tells this case from other failures, which read the same way.
        private func isTooLarge(_ error: FileTransferService.FileTransferError?) -> Bool {
            if case .fileTooLarge = error { true } else { false }
        }

        private static func fetch(_ response: LoopbackHTTPServer.Response, maxSize: Int64 = 10000) async throws -> [UInt8] {
            let server = try #require(LoopbackHTTPServer(responses: [response]))
            defer { server.stop() }
            return try await withTemporaryDirectory { directory in
                let file = directory.appending(path: "picture")
                try Data().write(to: file)
                try await FileTransferService.fetchUncachedFile(from: server.url(), into: file, maxSize: maxSize)
                return try Array(Data(contentsOf: file))
            }
        }

        @Test(arguments: [LoopbackHTTPServer.Response.Framing.chunked(terminated: true), .closeDelimited, .contentLength])
        func `a body arrives whole with and without a length`(framing: LoopbackHTTPServer.Response.Framing) async throws {
            #expect(try await Self.fetch(.init(status: 200, body: [1, 2, 3], framing: framing)) == [1, 2, 3])
        }

        @Test func `a gzip body arrives decoded, and its decoded bytes count against the limit`() async throws {
            // "ducko " repeated 400 times, gzip-compressed.
            let gzipBody: [UInt8] = [
                0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0xFF, 0x4B, 0x29, 0x4D, 0xCE, 0xCE, 0x57, 0x48, 0x19, 0x25, 0x47,
                0xC9, 0x51, 0x72, 0x94, 0x1C, 0x25, 0x47, 0xC9, 0x51, 0x72, 0x94, 0x1C, 0x25, 0xA9, 0x44, 0x02, 0x00, 0x88, 0xBE, 0x2A,
                0x21, 0x60, 0x09, 0x00, 0x00
            ]
            let response = LoopbackHTTPServer.Response(status: 200, body: gzipBody, extraHeaders: ["Content-Encoding: gzip"])

            #expect(try await Self.fetch(response) == Array(String(repeating: "ducko ", count: 400).utf8))
            let error = await #expect(throws: FileTransferService.FileTransferError.self) { try await Self.fetch(response, maxSize: 1000) }
            #expect(isTooLarge(error))
        }

        @Test(arguments: [LoopbackHTTPServer.Response.Framing.contentLength, .chunked(terminated: true), .closeDelimited])
        func `a body over the limit is refused as too large`(framing: LoopbackHTTPServer.Response.Framing) async {
            let response = LoopbackHTTPServer.Response(status: 200, body: Array(repeating: 1, count: 11), framing: framing)

            let error = await #expect(throws: FileTransferService.FileTransferError.self) { try await Self.fetch(response, maxSize: 10) }

            #expect(isTooLarge(error))
        }

        @Test func `a body shorter than its declared length is refused`() async {
            await #expect(throws: FileTransferService.FileTransferError.self) {
                try await Self.fetch(.init(status: 200, body: [1, 2, 3], framing: .declaredLength(10)))
            }
        }
    }

    struct Saving {
        private static func withService(
            _ download: @escaping FileTransferService.RemoteFileDownload = FileTransferService.fetchUncachedFile,
            _ body: (FileTransferService, URL) async throws -> Void
        ) async throws {
            try await withTemporaryDirectory { directory in
                let downloads = directory.appending(path: "Downloads")
                let service = await FileTransferService(
                    downloadsDirectory: downloads, sessionFiles: SessionFiles(root: directory), uncachedFileDownload: download
                )
                try await body(service, downloads)
            }
        }

        @Test func `a picture without a length is saved, and a document without one is not`() async throws {
            let server = try #require(LoopbackHTTPServer(responses: [.init(status: 200, body: [1, 2], framing: .closeDelimited)]))
            defer { server.stop() }
            try await Self.withService { service, downloads in
                let file = webPicture(at: server.url(), name: "pond.png")

                let saved = try await service.saveToDownloads(file, isPicture: true)
                let second = try await service.saveToDownloads(file, isPicture: true)

                #expect(try Data(contentsOf: saved) == Data([1, 2]))
                #expect([saved, second].map(\.lastPathComponent) == ["pond.png", "pond 2.png"])
                #expect(saved.deletingLastPathComponent().standardizedFileURL == downloads.standardizedFileURL)
                #expect(try isQuarantined(saved))
                #expect(try posixMode(of: saved) & 0o044 == 0o044)
                #expect(server.requests.count == 1)
                let error = await #expect(throws: FileTransferService.FileTransferError.self) {
                    try await service.saveToDownloads(file, isPicture: false)
                }
                #expect(error?.localizedDescription == "Could not download the file: The server did not provide a file size")
            }
        }

        @Test func `an encrypted picture is saved decrypted, and not written elsewhere`() async throws {
            let fixture = try EncryptedFileFixture(plaintext: Array("plain".utf8))
            try await Self.withService(fixture.download) { service, downloads in
                let saved = try await service.saveToDownloads(encryptedPicture(fixture), isPicture: true)

                #expect(try Data(contentsOf: saved) == Data(fixture.plaintext))
                let copies = try files(below: downloads.deletingLastPathComponent()).filter { try Data(contentsOf: $0) == Data(fixture.plaintext) }
                #expect(copies.count == 1)
            }
        }

        /// The store refuses the picture for its size, so it is downloaded as any other file is.
        @Test func `a web picture over the store's limit is still saved, and an encrypted one is refused`() async throws {
            let server = try #require(LoopbackHTTPServer(responses: [.init(status: 200, body: [1, 2])]))
            defer { server.stop() }
            try await Self.withService(ScriptedDownload(.failure(.fileTooLarge)).download) { service, _ in
                let saved = try await service.saveToDownloads(webPicture(at: server.url(), name: "pond.png"), isPicture: true)
                #expect(try Data(contentsOf: saved) == Data([1, 2]))

                let encrypted = try encryptedPicture(EncryptedFileFixture(plaintext: [1]))
                let error = await #expect(throws: FileTransferService.FileTransferError.self) {
                    try await service.saveToDownloads(encrypted, isPicture: true)
                }
                #expect(error?.localizedDescription == "Could not download the file: The file is too large")
            }
        }

        @Test func `an encrypted picture's download is limited in size`() async throws {
            let download = ScriptedDownload(.failure(.fileTooLarge))
            try await Self.withService(download.download) { service, _ in
                let picture = try encryptedPicture(EncryptedFileFixture(plaintext: [1]))
                await #expect(throws: FileTransferService.FileTransferError.self) { try await service.pictures.file(for: picture) }
                #expect(download.sizeLimits == [FileTransferService.maxInMemoryFileSize])
            }
        }

        @Test func `an encrypted file saved again takes the next name and is quarantined`() async throws {
            for isPicture in [true, false] {
                let fixture = try EncryptedFileFixture(plaintext: [1, 2])
                try await Self.withService(fixture.download) { service, downloads in
                    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
                    try Data([9]).write(to: downloads.appending(path: "photo.png"))
                    let saved = try await service.saveToDownloads(encryptedPicture(fixture), isPicture: isPicture)

                    #expect(saved.lastPathComponent == "photo 2.png")
                    #expect(try Data(contentsOf: saved) == Data([1, 2]))
                    #expect(try isQuarantined(saved))
                    #expect(try Data(contentsOf: downloads.appending(path: "photo.png")) == Data([9]))
                }
            }
        }

        @Test func `a picture that fails for another reason is not requested a second time`() async throws {
            let server = try #require(LoopbackHTTPServer(responses: [.init(status: 404, body: [])]))
            defer { server.stop() }
            try await Self.withService { service, _ in
                let error = await #expect(throws: FileTransferService.FileTransferError.self) {
                    try await service.saveToDownloads(webPicture(at: server.url(), name: "pond.png"), isPicture: true)
                }
                #expect(error?.localizedDescription == "Could not download the file: The file is not available at that link")
                #expect(server.requests.count == 1)
            }
        }
    }
}
