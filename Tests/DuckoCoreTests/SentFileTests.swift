import DuckoTestSupport
import Foundation
import os
import Testing
@testable import DuckoCore

private let conversationID = UUID()
private let link = "https://upload.example.com/photo.png"

/// An attachment as an upload of the file at `url` makes one.
private func upload(of url: URL) throws -> DuckoCore.Attachment {
    try .uploaded(id: UUID(), url: link, file: FileTransferService.FileInfo(readingAttributesAt: url))
}

private func message(_ attachment: DuckoCore.Attachment, isOutgoing: Bool = true) -> ChatMessage {
    ChatMessage(
        id: UUID(), conversationID: conversationID, stanzaID: UUID().uuidString, fromJID: "bob@example.com", body: attachment.url,
        timestamp: Date(), isOutgoing: isOutgoing, isDelivered: false, isEdited: false, type: "chat", attachments: [attachment]
    )
}

private func retraction(of message: ChatMessage) -> TranscriptAmendment {
    TranscriptAmendment(action: .retract, targetMessageID: message.id, targetStanzaID: message.stanzaID, timestamp: Date())
}

/// The file the user sent, remembered with its message.
enum SentFileTests {
    struct Resolving {
        private enum Change: CaseIterable {
            case none, date, size, removal, folder
        }

        /// A document opens as it is now, while a picture stands for what the chat received.
        @Test(arguments: ["photo.png", "report.pdf"])
        func `an uploaded picture's file counts while it is unchanged, and a document's while it is there`(name: String) async throws {
            for change in Change.allCases {
                try await withTemporaryDirectory { directory in
                    let file = directory.appending(path: name)
                    try Data("sent".utf8).write(to: file)
                    let sent = try message(upload(of: file))
                    switch change {
                    case .none: break
                    case .date: try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: file.path)
                    case .size: try Data("sent and edited".utf8).write(to: file)
                    case .removal: try FileManager.default.removeItem(at: file)
                    case .folder:
                        try FileManager.default.removeItem(at: file)
                        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
                    }

                    let files = await [sent].currentSentFiles()

                    let isExpected = change == .none || (name == "report.pdf" && (change == .date || change == .size))
                    #expect(files.values.map(\.path) == (isExpected ? [file.path] : []), "\(change)")
                }
            }
        }
    }

    struct Storing {
        /// `body` gets a store, the session file, and a directory for other files.
        private static func withStore(_ body: (FileTranscriptStore, _ file: URL, _ directory: URL) async throws -> Void) async throws {
            try await withTemporaryDirectory { directory in
                let file = try SessionFiles(root: directory).makeFolder().appending(path: "photo.png")
                try Data("photo".utf8).write(to: file)
                try await body(FileTranscriptStore(baseDirectory: directory.appending(path: "Transcripts")), file, directory)
            }
        }

        private static func stored(_ message: ChatMessage, in store: FileTranscriptStore) async throws -> DuckoCore.Attachment {
            try #require(try await store.findMessage(id: message.id, conversationID: conversationID)?.attachments.first)
        }

        @Test(arguments: [false, true])
        func `a file Ducko would remove is kept with its message, and goes with it alone`(isDirect: Bool) async throws {
            try await Self.withStore { store, file, _ in
                let attachment = try isDirect ? DuckoCore.Attachment.locallySaved(id: UUID(), fileURL: file) : upload(of: file)
                let first = message(attachment)
                try await store.appendMessage(first)
                let kept = try await Self.stored(first, in: store)
                let keptFile = try #require(kept.fileSentFromHere)
                // The kept picture is sent on, as when it is dragged from Finder into a chat.
                let second = try message(isDirect ? .locallySaved(id: UUID(), fileURL: keptFile) : upload(of: keptFile))
                try await store.appendMessage(second)
                try FileManager.default.removeItem(at: file)

                #expect(keptFile.pathComponents.suffix(4) == [conversationID.uuidString, "Attachments", first.id.uuidString, "photo.png"])
                #expect(try Data(contentsOf: keptFile) == Data("photo".utf8))
                #expect(try posixMode(of: keptFile.deletingLastPathComponent()) == 0o700)
                #expect(kept.url == (isDirect ? keptFile.absoluteString : link))
                #expect(await [message(kept)].currentSentFiles().count == (isDirect ? 0 : 1))

                try await store.appendAmendment(retraction(of: first), conversationID: conversationID)

                let secondFile = try #require(try await Self.stored(second, in: store).fileSentFromHere)
                #expect(!FileManager.default.fileExists(atPath: keptFile.deletingLastPathComponent().path))
                #expect(try Data(contentsOf: secondFile) == Data("photo".utf8))
                try await store.deleteTranscripts(for: conversationID)
                #expect(!FileManager.default.fileExists(atPath: secondFile.path))
            }
        }

        @Test func `the user's own file is recorded where it is, to the fraction of its date, and outlives a retraction`() async throws {
            try await Self.withStore { store, _, directory in
                let file = directory.appending(path: "photo.png")
                try Data("mine".utf8).write(to: file)
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceReferenceDate: 800_000_000.123_456_7)], ofItemAtPath: file.path)
                let sent = try message(upload(of: file))

                try await store.appendMessage(sent)
                #expect(try await Self.stored(sent, in: store) == sent.attachments[0])
                #expect(await [sent].currentSentFiles().count == 1)
                try await store.appendAmendment(retraction(of: sent), conversationID: conversationID)

                #expect(FileManager.default.fileExists(atPath: file.path))
            }
        }

        @Test func `a received message's file is never copied`() async throws {
            try await Self.withStore { store, file, _ in
                let received = message(.locallySaved(id: UUID(), fileURL: file), isOutgoing: false)

                try await store.appendMessage(received)

                #expect(try await Self.stored(received, in: store).localFileURL == file)
            }
        }

        @Test func `a symbolic link is kept as the bytes it points at`() async throws {
            try await Self.withStore { store, file, directory in
                let target = directory.appending(path: "target.png")
                try Data("target".utf8).write(to: target)
                let linkFile = file.deletingLastPathComponent().appending(path: "link.png")
                try FileManager.default.createSymbolicLink(at: linkFile, withDestinationURL: target)
                let sent = try message(upload(of: linkFile))

                try await store.appendMessage(sent)
                try FileManager.default.removeItem(at: target)

                let kept = try #require(try await Self.stored(sent, in: store).sentFile?.url)
                #expect(kept.lastPathComponent == "link.png")
                #expect(try Data(contentsOf: kept) == Data("target".utf8))
            }
        }

        @Test func `a file that can't be copied leaves an upload on its link and a direct send on its file`() async throws {
            try await Self.withStore { store, file, directory in
                let uploaded = try message(upload(of: file))
                let direct = message(.locallySaved(id: UUID(), fileURL: file))
                try FileManager.default.removeItem(at: file)

                try await store.appendMessage(uploaded)
                try await store.appendMessage(direct)

                let storedUpload = try await Self.stored(uploaded, in: store)
                #expect(storedUpload.sentFile == nil && storedUpload.url == link)
                #expect(try await Self.stored(direct, in: store).localFileURL == file)
                let attachments = directory.appending(path: "Transcripts/\(conversationID.uuidString)/Attachments")
                #expect(try FileManager.default.contentsOfDirectory(atPath: attachments.path).isEmpty)
            }
        }

        @Test func `the copy is there when its record is written, and gone when the retraction is`() async throws {
            try await withTemporaryDirectory { directory in
                let base = directory.appending(path: "Transcripts")
                let file = try SessionFiles(root: directory).makeFolder().appending(path: "photo.png")
                try Data("photo".utf8).write(to: file)
                let sent = try message(upload(of: file))
                let folder = base.appending(path: "\(conversationID.uuidString)/Attachments/\(sent.id.uuidString)")
                let copiesAtWrite = OSAllocatedUnfairLock<[Bool]>(initialState: [])
                let fails = OSAllocatedUnfairLock(initialState: true)
                let store = FileTranscriptStore(baseDirectory: base) { url in
                    copiesAtWrite.withLock { $0.append(FileManager.default.fileExists(atPath: folder.appending(path: "photo.png").path)) }
                    if fails.withLock({ $0 }) { throw CocoaError(.fileWriteNoPermission) }
                    return try FileHandle.openOwnerOnlyForAppending(at: url)
                }

                await #expect(throws: CocoaError.self) { try await store.appendMessage(sent) }
                #expect(!FileManager.default.fileExists(atPath: folder.path))
                fails.withLock { $0 = false }
                try await store.appendMessage(sent)
                try await store.appendAmendment(retraction(of: sent), conversationID: conversationID)

                #expect(copiesAtWrite.withLock { $0 } == [true, true, false])
            }
        }
    }
}
