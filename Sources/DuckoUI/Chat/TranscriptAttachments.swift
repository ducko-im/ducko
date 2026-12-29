import AppKit
import DuckoCore
import Logging

private let log = Logger(label: "im.ducko.ui.attachments")

/// What one transcript knows of its attachments: the remote pictures the reader asked to load, how far each picture has
/// come, and the files behind the user's own uploads. Held outside the rows, so a picture stays loaded when its row
/// scrolls out of view and its cell is reused. Deliberately not persisted: the consent covers these pictures in this
/// session, not every link the sender ever posts.
@MainActor @Observable
final class TranscriptAttachments {
    enum Picture {
        /// `id` names the load, whose outcome counts only while no other load has taken its place.
        case loading(id: UUID)
        case loaded
        /// Too large to draw in the chat. It can still be opened.
        case tooLargeToShow
        case failed
    }

    enum PictureSource {
        case remote(RemoteFile)
        /// A file on this Mac that was received or sent directly.
        case local(URL)
        /// The file the user uploaded.
        case sent(SentFile)
    }

    private var requestedAttachmentIDs: Set<UUID> = []
    private var pictures: [UUID: Picture] = [:]
    /// The files of the user's uploads that can stand for what was sent, by attachment id.
    private(set) var sentFiles: [UUID: SentFile] = [:]
    /// The uploaded pictures whose file turned out to be another one or unreadable. They stay on their link while the transcript is
    /// open, so a refresh does not bring the file back and change the row's height.
    @ObservationIgnored private var refusedAttachmentIDs: Set<UUID> = []
    @ObservationIgnored private let thumbnails: NSCache<NSUUID, NSImage>
    /// The size each picture on this Mac is drawn from, which its row's height follows, or nil for one that could not be read.
    /// Kept by attachment id rather than by file, since a file sent twice can have changed in between.
    @ObservationIgnored private var localPictureSizes: [UUID: CGSize?] = [:]
    /// Why Save to Downloads left files out, until the reader has seen it. Kept for Chat History, whose rows come and go
    /// with the day. A chat reports it as its send error.
    private(set) var saveError: String?
    /// The failures that came while `saveError` was shown. An open alert keeps its text, so they are shown after it.
    @ObservationIgnored private var laterSaveErrors: [String] = []

    /// A cache that keeps about 90 pictures of the usual shape.
    static func thumbnailCache() -> NSCache<NSUUID, NSImage> {
        let cache = NSCache<NSUUID, NSImage>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }

    init(thumbnails: NSCache<NSUUID, NSImage> = thumbnailCache()) {
        self.thumbnails = thumbnails
    }

    // MARK: - Consent

    func isRequested(_ attachmentID: UUID) -> Bool {
        requestedAttachmentIDs.contains(attachmentID)
    }

    func request(_ attachmentID: UUID) {
        requestedAttachmentIDs.insert(attachmentID)
    }

    // MARK: - Pictures

    func picture(_ attachmentID: UUID) -> Picture? {
        pictures[attachmentID]
    }

    /// The loaded picture, or nil while there is none and when the cache let go of it.
    func thumbnail(_ attachmentID: UUID) -> NSImage? {
        guard case .loaded = pictures[attachmentID] else { return nil }
        return thumbnails.object(forKey: attachmentID as NSUUID)
    }

    /// Whether the picture is still to be loaded, for the first time or again after the cache let go of it. A failed one
    /// waits for the reader's click.
    func needsLoading(_ attachmentID: UUID) -> Bool {
        switch pictures[attachmentID] {
        case nil: true
        case .loaded: thumbnails.object(forKey: attachmentID as NSUUID) == nil
        case .loading, .tooLargeToShow, .failed: false
        }
    }

    /// Loads the picture in a task of its own, so a row that goes away meanwhile does not end it.
    func loadPicture(_ attachmentID: UUID, from source: PictureSource, in store: PictureStore) {
        if case .loading = pictures[attachmentID] { return }
        let isSentFile = if case .sent = source { true } else { false }
        // A row built before its file was refused still names it.
        guard !isSentFile || !refusedAttachmentIDs.contains(attachmentID) else { return }
        let loadID = UUID()
        pictures[attachmentID] = .loading(id: loadID)
        Task {
            do {
                let outcome = switch source {
                case let .remote(file): try await store.read(file, PictureDecoder.decode)
                case let .local(url): try await store.read(localFile: url, PictureDecoder.decode)
                case let .sent(sentFile): try await store.read(sentFile: sentFile, PictureDecoder.decode)
                }
                guard isCurrentLoad(loadID, of: attachmentID) else { return }
                switch outcome {
                case let .image(image):
                    thumbnails.setObject(image, forKey: attachmentID as NSUUID, cost: Int(image.size.width * image.size.height) * 4)
                    pictures[attachmentID] = .loaded
                case .tooLargeToShow:
                    pictures[attachmentID] = .tooLargeToShow
                }
            } catch {
                guard isCurrentLoad(loadID, of: attachmentID) else { return }
                if isSentFile {
                    log.debug("An uploaded picture is shown from its link, since its file can't be: \(error)")
                    refuseSentFile(attachmentID)
                } else {
                    failPicture(attachmentID, error)
                }
            }
        }
    }

    private func isCurrentLoad(_ loadID: UUID, of attachmentID: UUID) -> Bool {
        guard case .loading(id: loadID) = pictures[attachmentID] else { return false }
        return true
    }

    func failPicture(_ attachmentID: UUID, _ error: any Error) {
        log.warning("A picture could not be shown")
        log.debug("Showing a picture failed with: \(error)")
        pictures[attachmentID] = .failed
    }

    /// The size in points of the attachment's picture, which lies on this Mac at `url`, or nil when it can't be read. Read
    /// once, as soon as the row is measured, and kept whatever becomes of the file, so the row keeps its height.
    func size(ofLocalPicture url: URL, for attachmentID: UUID) -> CGSize? {
        if let known = localPictureSizes[attachmentID] { return known }
        let size = PictureThumbnail.size(ofPictureAt: url)
        localPictureSizes[attachmentID] = .some(size)
        return size
    }

    // MARK: - Saving

    func noteSaveFailure(_ failure: String) {
        if saveError == nil {
            saveError = failure
        } else {
            laterSaveErrors.append(failure)
        }
    }

    /// Takes the failure the reader has seen away, and shows those that came meanwhile once its alert is gone.
    func dismissSaveError() {
        saveError = nil
        guard !laterSaveErrors.isEmpty else { return }
        let failure = laterSaveErrors.joined(separator: "\n")
        laterSaveErrors = []
        Task { noteSaveFailure(failure) }
    }

    // MARK: - Sent files

    /// Takes over what was found out about the files the user uploaded with `messages`.
    func noteSentFiles(_ files: [UUID: SentFile], of messages: [ChatMessage]) {
        for attachment in messages.lazy.flatMap(\.attachments) where attachment.sentFile != nil {
            let file = refusedAttachmentIDs.contains(attachment.id) ? nil : files[attachment.id]
            if sentFiles[attachment.id] != file { sentFiles[attachment.id] = file }
        }
    }

    /// The files on this Mac behind the message's attachments, looked up again right before they are handed on.
    func currentLocalFiles(of message: ChatMessage) async -> [URL] {
        var files: [URL] = []
        for attachment in message.attachments {
            if let file = await currentLocalFile(of: attachment) {
                files.append(file)
            }
        }
        return files
    }

    /// The file on this Mac behind the attachment. An uploaded picture's file that can no longer stand for what was sent is
    /// refused. A document's is left out only until a refresh finds it again, since its card keeps its height.
    func currentLocalFile(of attachment: Attachment) async -> URL? {
        if let file = attachment.localFileURL { return file }
        guard sentFiles[attachment.id] != nil else { return nil }
        guard let sentFile = await attachment.currentSentFile() else {
            if attachment.isImage {
                refuseSentFile(attachment.id)
            } else {
                sentFiles[attachment.id] = nil
            }
            return nil
        }
        return sentFile.url
    }

    private func refuseSentFile(_ attachmentID: UUID) {
        refusedAttachmentIDs.insert(attachmentID)
        sentFiles[attachmentID] = nil
        // What is loaded next comes from the link.
        pictures[attachmentID] = nil
        thumbnails.removeObject(forKey: attachmentID as NSUUID)
    }
}
