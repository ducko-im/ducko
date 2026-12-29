import AppKit
import DuckoTestSupport
import SwiftUI
import Testing
@testable import DuckoCore
@testable import DuckoUI

/// How a picture in a message is fetched, shown, and opened: under the reader's consent, once per run, and from the user's own
/// file only while that is what was sent.
@MainActor
struct AttachmentPictureTests {
    private nonisolated static let link = "https://upload.example.com/x7/photo.png"

    private nonisolated static func pngBytes() throws -> [UInt8] {
        try Array(PictureDecoderTests.png(width: 4, height: 3))
    }

    /// Twice as many pixels as points.
    private static func redPNG(width: CGFloat, height: CGFloat) throws -> [UInt8] {
        try Array(pngData(of: Color(red: 1, green: 0, blue: 0).frame(width: width, height: height)))
    }

    /// Where `window` shows red, in points, and whether that reaches into the upper left corner.
    private static func redArea(in window: NSWindow) throws -> (frame: CGRect, fillsCorner: Bool)? {
        let view = try #require(window.contentView)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        func isRed(_ x: Int, _ y: Int) -> Bool {
            guard let color = bitmap.colorAt(x: x, y: y) else { return false }
            return color.redComponent > 0.6 && color.greenComponent < 0.35 && color.blueComponent < 0.35
        }
        var area = CGRect.null
        for y in 0 ..< bitmap.pixelsHigh {
            for x in 0 ..< bitmap.pixelsWide where isRed(x, y) {
                area = area.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        guard !area.isNull else { return nil }
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        let frame = area.applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
        return (frame, isRed(Int(area.minX) + 1, Int(area.minY) + 1))
    }

    /// The red area once there is one, since a loaded picture is drawn a moment later.
    private static func drawnRedArea(in window: NSWindow) async throws -> (frame: CGRect, fillsCorner: Bool) {
        try await eventually { try redArea(in: window) != nil }
        return try #require(try redArea(in: window))
    }

    /// A picture's message in a window that is never on screen, driven through accessibility as VoiceOver would click it.
    @MainActor
    private final class Shown {
        let environment: AppEnvironment
        let attachments = TranscriptAttachments()
        let attachment: DuckoCore.Attachment
        let window: NSWindow
        private let tree: AccessibilityTree

        init(
            _ attachment: DuckoCore.Attachment, root: URL, download: @escaping FileTransferService.RemoteFileDownload, isEncrypted: Bool = false,
            loadsOnSight: Bool = false, isOutgoing: Bool = false, transferStatus: TransferStatus? = nil
        ) async {
            self.attachment = attachment
            self.environment = AppEnvironment(
                store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore(),
                downloadsDirectory: root.appending(path: "Downloads"), sessionFiles: SessionFiles(root: root), uncachedFileDownload: download
            )
            let message = ChatMessage(
                id: UUID(), conversationID: UUID(), fromJID: "bob@example.com", body: "", timestamp: Date(), isOutgoing: isOutgoing,
                isDelivered: true, isEdited: false, type: "chat", isEncrypted: isEncrypted, attachments: [attachment]
            )
            await attachments.noteSentFiles([message].currentSentFiles(), of: [message])
            // A window shrinks to its content, which would hide what a picture draws beside its frame.
            self.window = showInWindow(
                Row(message: message, loadsOnSight: loadsOnSight, transferStatus: transferStatus)
                    .frame(width: 400, height: 400).environment(environment).environment(attachments)
            )
            self.tree = AccessibilityTree(of: window)
        }

        /// The message as a transcript builds its row anew whenever the files behind the uploads change.
        private struct Row: View {
            @Environment(TranscriptAttachments.self) private var attachments
            let message: ChatMessage
            let loadsOnSight: Bool
            let transferStatus: TransferStatus?

            var body: some View {
                MessageContentView(
                    message: message, isGroupchatIncoming: false, actionSenderName: "", loadsIncomingImagesOnSight: loadsOnSight,
                    transferStatus: transferStatus, sendState: nil, sentFiles: message.sentFiles(among: attachments.sentFiles)
                )
            }
        }

        /// Whether the picture waits for the reader's click.
        var waitsForClick: Bool {
            tree.holds("attachment-load-image")
        }

        func click() throws {
            try press(waitsForClick ? "attachment-load-image" : "attachment-picture")
        }

        func press(_ identifier: String) throws {
            try #require(tree.press(identifier))
        }

        /// The file Quick Look was asked to show. Asking makes its host the window's first responder, though no panel opens for
        /// a window that is not on screen.
        var openedFile: URL? {
            (window.firstResponder as? QuickLookHostView)?.previewItem as URL?
        }

        var isLoading: Bool {
            if case .loading = attachments.picture(attachment.id) { true } else { false }
        }

        var isLoaded: Bool {
            if case .loaded = attachments.picture(attachment.id) { true } else { false }
        }

        var isTooLargeToShow: Bool {
            if case .tooLargeToShow = attachments.picture(attachment.id) { true } else { false }
        }

        var hasFailed: Bool {
            if case .failed = attachments.picture(attachment.id) { true } else { false }
        }

        func close() {
            tree.close()
            window.close()
        }
    }

    private static func webPicture() -> DuckoCore.Attachment {
        Attachment(id: UUID(), url: link, mimeType: "image/png", fileName: "photo.png")
    }

    // MARK: - Consent

    /// A received image in a message that came encrypted or in the clear, in a chat that loads images on sight or not.
    @Test(arguments: [
        (isEncrypted: true, loadsOnSight: true, fetchesOnSight: true, fetchesWhenAsked: true),
        (isEncrypted: true, loadsOnSight: false, fetchesOnSight: false, fetchesWhenAsked: true),
        (isEncrypted: false, loadsOnSight: true, fetchesOnSight: false, fetchesWhenAsked: false)
    ])
    func `an encrypted image is fetched as a remote image would be, and only from an encrypted message`(
        isEncrypted: Bool, loadsOnSight: Bool, fetchesOnSight: Bool, fetchesWhenAsked: Bool
    ) async throws {
        let fixture = try EncryptedFileFixture(plaintext: Self.pngBytes())
        let attachment = try #require(EncryptedFileLink(link: fixture.link)).attachment()
        try await withTemporaryDirectory { root in
            let shown = await Shown(attachment, root: root, download: fixture.download, isEncrypted: isEncrypted, loadsOnSight: loadsOnSight)
            defer { shown.close() }

            if fetchesOnSight {
                try await eventually { shown.isLoaded }
            } else {
                await leaveTimeForUnwantedWork()
                #expect(fixture.fetches.isEmpty)
            }
            try shown.click()
            if fetchesWhenAsked {
                try await eventually { shown.isLoaded }
            } else {
                await leaveTimeForUnwantedWork()
                #expect(shown.attachments.picture(attachment.id) == nil)
            }
            #expect(fixture.fetches.count == (fetchesWhenAsked ? 1 : 0))
        }
    }

    // MARK: - Opening

    @Test(arguments: [false, true])
    func `the first click only fetches a picture, and the second opens it`(isEncrypted: Bool) async throws {
        let fixture = try EncryptedFileFixture(plaintext: Self.pngBytes())
        let server = try ScriptedDownload(.success(Self.pngBytes()))
        let attachment = try isEncrypted ? #require(EncryptedFileLink(link: fixture.link)).attachment() : Self.webPicture()
        try await withTemporaryDirectory { root in
            let shown = await Shown(attachment, root: root, download: isEncrypted ? fixture.download : server.download, isEncrypted: isEncrypted)
            defer { shown.close() }
            await leaveTimeForUnwantedWork()
            #expect(shown.waitsForClick)
            #expect(server.requestCount + fixture.fetches.count == 0)

            try shown.click()
            try await eventually { shown.isLoaded }
            await leaveTimeForUnwantedWork()
            #expect(shown.openedFile == nil)

            try shown.click()
            try await eventually { shown.openedFile != nil }

            let file = try #require(shown.openedFile)
            #expect(file.lastPathComponent == "photo.png")
            #expect(try Array(Data(contentsOf: file)) == fixture.plaintext)
            #expect(server.requestCount + fixture.fetches.count == 1)
        }
    }

    @Test func `a click while the picture downloads opens nothing`() async throws {
        let server = try ScriptedDownload(.success(Self.pngBytes()), isHeld: true)
        try await withTemporaryDirectory { root in
            let shown = await Shown(Self.webPicture(), root: root, download: server.download, loadsOnSight: true)
            defer { shown.close() }
            try await eventually { server.requestCount == 1 }

            try shown.click()
            await leaveTimeForUnwantedWork()
            await server.release()
            try await eventually { shown.isLoaded }
            await leaveTimeForUnwantedWork()

            #expect(shown.openedFile == nil)
            #expect(server.requestCount == 1)
        }
    }

    @Test func `an error page in a picture's place fails, and the next click requests the picture again`() async throws {
        let server = try ScriptedDownload(.success(Array("<html>Not found</html>".utf8)), .success(Self.pngBytes()))
        try await withTemporaryDirectory { root in
            let shown = await Shown(Self.webPicture(), root: root, download: server.download, loadsOnSight: true)
            defer { shown.close() }
            try await eventually { shown.hasFailed }
            await leaveTimeForUnwantedWork()
            #expect(server.requestCount == 1)

            try shown.click()
            try await eventually { shown.isLoaded }

            #expect(server.requestCount == 2)
        }
    }

    /// Two other pictures are being read, so this one's read waits when its row goes.
    @Test func `a row that goes away while its picture waits to be read leaves the picture loading`() async throws {
        let server = try ScriptedDownload(.success(Self.pngBytes()))
        try await withTemporaryDirectory { root in
            let shown = await Shown(Self.webPicture(), root: root, download: server.download)
            defer { shown.close() }
            let other = root.appending(path: "other.png")
            try Data([1]).write(to: other)
            let reads = HeldReads()
            defer { reads.release() }
            let pictures = shown.environment.fileTransferService.pictures
            // Downloaded before, so the click has nothing left to wait for but the read.
            _ = try await pictures.file(for: #require(shown.attachment.remoteFile(isInEncryptedMessage: false)))
            let others = (0 ..< 2).map { _ in
                Task { try await pictures.read(localFile: other) { _ in reads.hold() } }
            }
            try await eventually { reads.running == 2 }

            try shown.click()
            try await eventually { shown.isLoading }
            await leaveTimeForUnwantedWork()
            shown.window.contentView = nil
            await leaveTimeForUnwantedWork()
            #expect(shown.isLoading)
            reads.release()

            try await eventually { shown.isLoaded }
            for task in others { try await task.value }
        }
    }

    @Test func `a picture too large to show is requested once and opens from its file`() async throws {
        let server = try ScriptedDownload(.success(Array(PictureDecoderTests.png(width: 20000, height: 5001))))
        try await withTemporaryDirectory { root in
            let shown = await Shown(Self.webPicture(), root: root, download: server.download, loadsOnSight: true)
            defer { shown.close() }
            try await eventually { shown.isTooLargeToShow }
            await leaveTimeForUnwantedWork()

            try shown.click()
            try await eventually { shown.openedFile != nil }

            #expect(shown.isTooLargeToShow)
            #expect(server.requestCount == 1)
        }
    }

    // MARK: - Files on this Mac

    private static func showLocalPicture(_ contents: [UInt8], root: URL) async throws -> (shown: Shown, file: URL) {
        let file = root.appending(path: "photo.png")
        try Data(contents).write(to: file)
        let attachment = Attachment.locallySaved(id: UUID(), fileURL: file, mimeType: "image/png")
        return await (Shown(attachment, root: root, download: ScriptedDownload(.failure(.fileTooLarge)).download), file)
    }

    @Test func `a picture that was received or sent directly shows and opens from its file`() async throws {
        try await withTemporaryDirectory { root in
            let (shown, file) = try await Self.showLocalPicture(Self.pngBytes(), root: root)
            defer { shown.close() }
            try await eventually { shown.isLoaded }
            #expect(shown.openedFile == nil)

            try shown.click()
            try await eventually { shown.openedFile == file }
        }
    }

    @Test func `a click reads a picture on this Mac again that could not be read`() async throws {
        try await withTemporaryDirectory { root in
            let (shown, file) = try await Self.showLocalPicture([], root: root)
            defer { shown.close() }
            try await eventually { shown.hasFailed }

            try Data(Self.redPNG(width: 200, height: 200)).write(to: file)
            try shown.click()

            try await eventually { shown.isLoaded }
            // In the frame its row was measured with.
            let red = try await Self.drawnRedArea(in: shown.window)
            #expect(abs(red.frame.width - 240) <= 1 && abs(red.frame.height - 180) <= 1)
        }
    }

    /// Two hundred by one hundred points when its row was built, and then red only in the middle of a tall one.
    @Test func `a picture edited after its row was sized is cropped to its frame, not stretched`() async throws {
        try await withTemporaryDirectory { root in
            let blue = try pngData(of: Color(red: 0, green: 0, blue: 1).frame(width: 100, height: 50))
            let (shown, file) = try await Self.showLocalPicture(Array(blue), root: root)
            defer { shown.close() }
            // No suspension since the row was built, so its picture is not read yet.
            try pngData(of: Color(red: 1, green: 0, blue: 0).frame(width: 50, height: 50).frame(width: 50, height: 100).background(.white)).write(to: file)

            try await eventually { shown.isLoaded }

            let red = try await Self.drawnRedArea(in: shown.window)
            #expect(abs(red.frame.width - 200) <= 1 && abs(red.frame.height - 100) <= 1)
        }
    }

    /// A file sent twice can have changed in between.
    @Test func `each attachment is sized by the picture as it was when it was first shown`() throws {
        try withTemporaryDirectory { root in
            let attachments = TranscriptAttachments()
            let file = root.appending(path: "photo.png")
            let (missing, wide, tall) = (UUID(), UUID(), UUID())
            #expect(attachments.size(ofLocalPicture: file, for: missing) == nil)
            for (id, width, height) in [(wide, 4, 3), (tall, 3, 4)] {
                try PictureDecoderTests.png(width: width, height: height).write(to: file)
                #expect(attachments.size(ofLocalPicture: file, for: id) == CGSize(width: width, height: height))
            }

            #expect(attachments.size(ofLocalPicture: file, for: wide) == CGSize(width: 4, height: 3))
            #expect(attachments.size(ofLocalPicture: file, for: missing) == nil)
        }
    }

    /// The time and the Reveal in Finder button stand in the message's corners, so they would float beside a wider one.
    @Test(arguments: [true, false])
    func `the message of a tall picture on this Mac is no wider than the picture, which has round corners`(isUpload: Bool) async throws {
        try await withTemporaryDirectory { root in
            let picture = try Self.redPNG(width: 150, height: 400)
            let shown = try await isUpload
                ? Self.showUpload(picture, root: root, server: ScriptedDownload(.failure(.fileTooLarge))).shown
                : Self.showLocalPicture(picture, root: root).shown
            defer { shown.close() }
            try await eventually { shown.isLoaded }

            let red = try await Self.drawnRedArea(in: shown.window)

            #expect(abs(red.frame.width - 90) <= 1 && abs(red.frame.height - 240) <= 1)
            // The message stands in the middle of the window.
            #expect(abs(red.frame.midX - 200) <= 1)
            #expect(!red.fillsCorner)
        }
    }

    /// Where the picture stands once its upload ends and the bubble goes. The bubble of 264 points is in the window's middle.
    @Test(arguments: [true, false])
    func `a narrow picture in a bubble stands at the message's own side`(isOutgoing: Bool) async throws {
        try await withTemporaryDirectory { root in
            let file = root.appending(path: "photo.png")
            try Data(Self.redPNG(width: 150, height: 400)).write(to: file)
            let shown = await Shown(
                .locallySaved(id: UUID(), fileURL: file, mimeType: "image/png"), root: root, download: ScriptedDownload(.failure(.fileTooLarge)).download,
                isOutgoing: isOutgoing, transferStatus: .uploading(progress: 0.5, rate: nil)
            )
            defer { shown.close() }
            try await eventually { shown.isLoaded }

            let red = try await Self.drawnRedArea(in: shown.window).frame

            #expect(abs(red.width - 90) <= 1)
            #expect(abs(isOutgoing ? red.maxX - 320 : red.minX - 80) <= 1, "\(red)")
        }
    }

    /// The room of 80 by 56 points is in the window's middle. The time is in its lower right corner, where it would take the
    /// clicks on a picture beneath it.
    @Test(arguments: [true, false])
    func `a small picture on its own keeps its size at the message's own side and above its time`(isOutgoing: Bool) async throws {
        try await withTemporaryDirectory { root in
            let file = root.appending(path: "icon.png")
            try Data(Self.redPNG(width: 12, height: 12)).write(to: file)
            let shown = await Shown(
                .locallySaved(id: UUID(), fileURL: file, mimeType: "image/png"), root: root, download: ScriptedDownload(.failure(.fileTooLarge)).download,
                isOutgoing: isOutgoing
            )
            defer { shown.close() }
            try await eventually { shown.isLoaded }

            let red = try await Self.drawnRedArea(in: shown.window).frame

            #expect(abs(red.width - 24) <= 1 && abs(red.height - 24) <= 1)
            #expect(abs(red.minY - 172) <= 1, "\(red)")
            #expect(abs(isOutgoing ? red.maxX - 240 : red.minX - 160) <= 1, "\(red)")
        }
    }

    @Test func `a tall picture from a link is cropped to a frame of its own with round corners`() async throws {
        try await withTemporaryDirectory { root in
            let server = try ScriptedDownload(.success(Self.redPNG(width: 150, height: 400)))
            let shown = await Shown(Self.webPicture(), root: root, download: server.download, loadsOnSight: true)
            defer { shown.close() }
            try await eventually { shown.isLoaded }

            let red = try await Self.drawnRedArea(in: shown.window)

            #expect(abs(red.frame.width - 240) <= 1 && abs(red.frame.height - 180) <= 1)
            #expect(!red.fillsCorner)
        }
    }

    @Test func `a tile draws nothing beside itself`() async throws {
        try await withTemporaryDirectory { root in
            let file = root.appending(path: "photo.png")
            try Data(Self.redPNG(width: 150, height: 400)).write(to: file)
            let tile = AttachmentView(
                attachment: .locallySaved(id: UUID(), fileURL: file, mimeType: "image/png"), isOutgoing: false, loadsIncomingImageOnSight: false,
                isInEncryptedMessage: false, sentFile: nil, fillsFrame: true
            )
            let environment = AppEnvironment(store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
            let window = showInWindow(tile.frame(width: 100, height: 100).frame(width: 400, height: 400).environment(environment).environment(TranscriptAttachments()))
            defer { window.close() }

            let red = try await Self.drawnRedArea(in: window)

            #expect(abs(red.frame.width - 100) <= 1 && abs(red.frame.height - 100) <= 1)
        }
    }

    @Test func `a dropped thumbnail is made again from the stored file, and from the link once the user's own was edited`() async throws {
        let server = try ScriptedDownload(.success(Self.pngBytes()))
        try await withTemporaryDirectory { root in
            let store = PictureStore(sessionFiles: SessionFiles(root: root), download: server.download)
            let thumbnails = TranscriptAttachments.thumbnailCache()
            let attachments = TranscriptAttachments(thumbnails: thumbnails)
            let file = root.appending(path: "photo.png")
            try Data(Self.pngBytes()).write(to: file)
            let web = try #require(Self.webPicture().remoteFile(isInEncryptedMessage: false))
            let sentFile = try FileTransferService.FileInfo(readingAttributesAt: file).sentFile
            let (webID, sentID) = (UUID(), UUID())
            @MainActor func load(_ id: UUID, from source: TranscriptAttachments.PictureSource) async throws {
                attachments.loadPicture(id, from: source, in: store)
                try await eventually { if case .loading = attachments.picture(id) { false } else { true } }
            }

            try await load(webID, from: .remote(web))
            try await load(sentID, from: .sent(sentFile))
            thumbnails.removeAllObjects()
            #expect(attachments.needsLoading(webID))
            try await load(webID, from: .remote(web))
            guard case .loaded = attachments.picture(webID) else {
                Issue.record("Expected the picture to load again")
                return
            }
            #expect(server.requestCount == 1)

            #expect(attachments.needsLoading(sentID))
            try Data(Self.pngBytes() + [0]).write(to: file)
            try await load(sentID, from: .sent(sentFile))
            #expect(attachments.picture(sentID) == nil)
            #expect(attachments.thumbnail(sentID) == nil)
        }
    }

    // MARK: - Uploads

    /// Shows the upload of a file that holds `contents`, and returns that file.
    private static func showUpload(
        _ contents: [UInt8], root: URL, server: ScriptedDownload
    ) async throws -> (shown: Shown, file: URL) {
        let file = root.appending(path: "photo.png")
        try Data(contents).write(to: file)
        let attachment = try Attachment.uploaded(id: UUID(), url: link, file: FileTransferService.FileInfo(readingAttributesAt: file))
        return await (Shown(attachment, root: root, download: server.download, isOutgoing: true), file)
    }

    private static func uploadedDocument(in root: URL) throws -> (attachment: DuckoCore.Attachment, file: URL) {
        let file = root.appending(path: "report.pdf")
        try Data("report".utf8).write(to: file)
        let info = try FileTransferService.FileInfo(readingAttributesAt: file)
        return (Attachment.uploaded(id: UUID(), url: "https://upload.example.com/report.pdf", file: info), file)
    }

    private static func message(with attachment: DuckoCore.Attachment) -> ChatMessage {
        ChatMessage(
            id: UUID(), conversationID: UUID(), fromJID: "bob@example.com", body: attachment.url, timestamp: Date(), isOutgoing: true,
            isDelivered: false, isEdited: false, type: "chat", attachments: [attachment]
        )
    }

    @Test func `an uploaded picture opens the user's own file, and the uploaded copy once that was edited`() async throws {
        let server = try ScriptedDownload(.success(Self.pngBytes()))
        try await withTemporaryDirectory { root in
            let (shown, file) = try await Self.showUpload(Self.pngBytes(), root: root, server: server)
            defer { shown.close() }
            try await eventually { shown.isLoaded }
            #expect(shown.openedFile == nil)
            try shown.click()
            try await eventually { shown.openedFile == file }
            #expect(server.requestCount == 0)

            let original = root.appending(path: "original.png")
            try FileManager.default.copyItem(at: file, to: original)
            try Data(Self.pngBytes() + [0]).write(to: file)
            try shown.click()
            try await eventually { shown.openedFile != nil && shown.openedFile != file }

            #expect(shown.openedFile.map(SessionFiles.contains) == true)
            #expect(shown.attachments.sentFiles.isEmpty)
            #expect(server.requestCount == 1)

            // Back as it was, it would change the row's height.
            try FileManager.default.removeItem(at: file)
            try FileManager.default.moveItem(at: original, to: file)
            let message = Self.message(with: shown.attachment)
            let files = await [message].currentSentFiles()
            #expect(files.values.map(\.url) == [file])
            shown.attachments.noteSentFiles(files, of: [message])
            #expect(shown.attachments.sentFiles.isEmpty)
        }
    }

    @Test func `an uploaded picture too large to show still opens the user's own file`() async throws {
        let server = try ScriptedDownload(.success(Self.pngBytes()))
        try await withTemporaryDirectory { root in
            let contents = try Array(PictureDecoderTests.png(width: 20000, height: 5001))
            let (shown, file) = try await Self.showUpload(contents, root: root, server: server)
            defer { shown.close() }
            try await eventually { shown.isTooLargeToShow }

            try shown.click()
            try await eventually { shown.openedFile == file }

            #expect(server.requestCount == 0)
        }
    }

    @Test func `a document opens the user's own file, and offers it again once it is back`() async throws {
        try await withTemporaryDirectory { root in
            let (attachment, file) = try Self.uploadedDocument(in: root)
            let shown = await Shown(attachment, root: root, download: ScriptedDownload(.failure(.fileTooLarge)).download, isOutgoing: true)
            defer { shown.close() }
            try shown.press("attachment-preview-button")
            try await eventually { shown.openedFile == file }

            let elsewhere = root.appending(path: "elsewhere.pdf")
            try FileManager.default.moveItem(at: file, to: elsewhere)
            #expect(await shown.attachments.currentLocalFile(of: attachment) == nil)
            #expect(shown.attachments.sentFiles.isEmpty)

            try FileManager.default.moveItem(at: elsewhere, to: file)
            let message = Self.message(with: attachment)
            await shown.attachments.noteSentFiles([message].currentSentFiles(), of: [message])
            #expect(shown.attachments.sentFiles[attachment.id]?.url == file)
        }
    }

    /// The row was built while the file was still the one that was sent, and draws it only after the change.
    @Test func `a picture edited before it is read is drawn from its link`() async throws {
        let server = try ScriptedDownload(.success(Self.pngBytes()))
        try await withTemporaryDirectory { root in
            let (shown, file) = try await Self.showUpload(Self.pngBytes(), root: root, server: server)
            defer { shown.close() }
            // No suspension since the row was built, so its picture is not read yet.
            try Data(Self.pngBytes() + [0]).write(to: file)

            try await eventually { shown.isLoaded && server.requestCount == 1 }

            #expect(shown.attachments.sentFiles.isEmpty)
        }
    }

    @Test func `an unchanged file that is no picture gives way to the link, also after a refresh`() async throws {
        let server = try ScriptedDownload(.success(Self.pngBytes()))
        try await withTemporaryDirectory { root in
            let (shown, file) = try await Self.showUpload(Array("no picture".utf8), root: root, server: server)
            defer { shown.close() }
            try await eventually { shown.isLoaded }
            #expect(server.requestCount == 1)

            let message = Self.message(with: shown.attachment)
            let files = await [message].currentSentFiles()
            #expect(files.values.map(\.url) == [file])
            shown.attachments.noteSentFiles(files, of: [message])

            #expect(shown.attachments.sentFiles.isEmpty)
        }
    }

    @Test func `the files behind uploads follow a refresh, in a chat and in Chat History`() async throws {
        try await withTemporaryDirectory { root in
            let fixture = try await ChatWindowFixture.make()
            let (attachment, file) = try Self.uploadedDocument(in: root)
            await fixture.transcripts.addMessage(ChatMessage(
                id: UUID(), conversationID: fixture.conversationID, stanzaID: "m1", fromJID: "bob@example.com", body: attachment.url, timestamp: Date(),
                isOutgoing: true, isDelivered: false, isEdited: false, type: "chat", attachments: [attachment]
            ))
            let history = TranscriptViewerState(environment: fixture.environment)
            await history.load()
            await history.select(.conversation(fixture.conversationID))?.value
            await fixture.windowState.refreshMessages()
            #expect(fixture.windowState.transcriptAttachments.sentFiles[attachment.id]?.url == file)
            #expect(history.transcriptAttachments.sentFiles[attachment.id]?.url == file)

            try FileManager.default.removeItem(at: file)
            await fixture.windowState.refreshMessages()
            await history.refreshDay()

            #expect(fixture.windowState.transcriptAttachments.sentFiles.isEmpty)
            #expect(history.transcriptAttachments.sentFiles.isEmpty)
        }
    }

    @Test func `the file behind an upload on an older page is found`() async throws {
        try await withTemporaryDirectory { root in
            let fixture = try await ChatWindowFixture.make(loads: false)
            let (attachment, file) = try Self.uploadedDocument(in: root)
            func message(at offset: Int, body: String, attachments: [DuckoCore.Attachment]) -> ChatMessage {
                ChatMessage(
                    id: UUID(), conversationID: fixture.conversationID, stanzaID: UUID().uuidString, fromJID: "bob@example.com", body: body,
                    timestamp: Date(timeIntervalSince1970: 1_772_400_000 + TimeInterval(offset)), isOutgoing: true, isDelivered: true, isEdited: false,
                    type: "chat", attachments: attachments
                )
            }
            try await fixture.transcripts.appendMessages(
                [message(at: 0, body: attachment.url, attachments: [attachment])]
                    + (1 ... MessageWindow.initialCount).map { message(at: $0, body: "text", attachments: []) }
            )
            await fixture.windowState.load()
            try #require(fixture.windowState.transcriptAttachments.sentFiles.isEmpty)

            await fixture.windowState.loadOlderMessages()

            #expect(fixture.windowState.transcriptAttachments.sentFiles[attachment.id]?.url == file)
        }
    }

    // MARK: - Drafts

    /// A picture shows itself in the bar above the message field, and what can't be read as one a symbol.
    @Test(arguments: [true, false])
    func `a queued picture shows its preview once it is read`(isPicture: Bool) async throws {
        try await withTemporaryDirectory { root in
            let file = root.appending(path: "pond.png")
            try Data(isPicture ? Self.redPNG(width: 50, height: 50) : Array("no picture".utf8)).write(to: file)
            let fixture = try await ChatWindowFixture.make()
            fixture.windowState.addAttachment(url: file)
            let window = showInWindow(PendingAttachmentBar(windowState: fixture.windowState).frame(width: 400, height: 60).environment(fixture.environment))
            defer { window.close() }

            if isPicture {
                let red = try await Self.drawnRedArea(in: window)
                #expect(abs(red.frame.width - 24) <= 1 && abs(red.frame.height - 24) <= 1)
            } else {
                await leaveTimeForUnwantedWork()
                #expect(try Self.redArea(in: window) == nil)
            }
        }
    }

    // MARK: - Saving

    @Test func `a save that fails for one of two files saves the other and names the failed one`() async throws {
        let png = try Self.pngBytes()
        try await withTemporaryDirectory { root in
            let downloads = root.appending(path: "Downloads")
            let fixture = try await ChatWindowFixture.make(downloadsDirectory: downloads, sessionFiles: SessionFiles(root: root)) { url, file, _ in
                guard url.lastPathComponent == "two.png" else { throw FileTransferService.FileTransferError.downloadFailed("Broken off") }
                try Data(png).write(to: file)
            }
            let message = ChatMessage(
                id: UUID(), conversationID: fixture.conversationID, fromJID: "bob@example.com", body: "", timestamp: Date(), isOutgoing: false,
                isDelivered: false, isEdited: false, type: "chat",
                attachments: ["one.png", "two.png"].map { Attachment(id: UUID(), url: "https://upload.example.com/\($0)", mimeType: "image/png") }
            )

            await fixture.windowState.saveToDownloads(message)

            #expect(try FileManager.default.contentsOfDirectory(atPath: downloads.path) == ["two.png"])
            #expect(fixture.windowState.lastSendError == "one.png: Could not download the file: Broken off")
        }
    }

    @Test func `saves that fail while the reader sees another failure are shown after it`() async throws {
        let attachments = TranscriptAttachments()
        for name in ["one", "two", "three"] { attachments.noteSaveFailure("\(name).png: Broken off") }
        #expect(attachments.saveError == "one.png: Broken off")

        attachments.dismissSaveError()
        #expect(attachments.saveError == nil)
        // Before the earlier ones are shown.
        attachments.noteSaveFailure("four.png: Broken off")
        await leaveTimeForUnwantedWork()
        #expect(attachments.saveError == "four.png: Broken off")

        attachments.dismissSaveError()
        try await eventually { attachments.saveError == "two.png: Broken off\nthree.png: Broken off" }

        attachments.dismissSaveError()
        await leaveTimeForUnwantedWork()
        #expect(attachments.saveError == nil)
    }

    // MARK: - Link previews

    /// The link of an encrypted picture never reads as text, so what a caption can hold is the address it is fetched from.
    @Test func `a picture's address in a caption has no preview, and the next link does`() async throws {
        let picture = "https://upload.example.com/files/photo.png"
        let secret = String(repeating: "ab", count: 44)
        let fixture = try await ChatWindowFixture.make(linkPreviewFetcher: CountingLinkPreviewFetcher())
        let message = ChatMessage(
            id: UUID(), conversationID: fixture.conversationID, stanzaID: "m1", fromJID: "bob@example.com", body: "\(picture) from https://example.com/page",
            timestamp: Date(), isOutgoing: false, isDelivered: false, isEdited: false, type: "chat", isEncrypted: true,
            attachments: [Attachment(id: UUID(), url: "aesgcm://upload.example.com/files/photo.png#\(secret)", mimeType: "image/png")]
        )
        await fixture.transcripts.addMessage(message)

        await fixture.windowState.refreshMessages()

        try await eventually { fixture.windowState.linkPreview(for: message) != nil }
        #expect(fixture.windowState.linkPreview(for: message)?.url == "https://example.com/page")
    }
}
