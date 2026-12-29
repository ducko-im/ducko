import DuckoXMPP
import Foundation

public struct Attachment: Sendable, Identifiable, Codable, Equatable {
    public var id: UUID
    public var url: String
    public var mimeType: String?
    public var fileName: String?
    public var fileSize: Int64?
    public var oobDescription: String?

    /// Where an attachment's bytes came from, which decides whether it may be opened from disk.
    public enum Origin: String, Sendable, Codable {
        /// Supplied by a peer, or otherwise not written by this app.
        case remote
        /// A file on this Mac that the user put there: one this app wrote to the downloads folder after a transfer the
        /// user accepted, or one the user chose to send, directly or by an upload still under way.
        case locallySaved
    }

    /// The file the user uploaded as this attachment. Kept apart from `url`, which is the link the message carries, so that
    /// an upload is never taken for a file sent directly.
    public private(set) var sentFile: SentFile?

    /// Stored optionally so records written before provenance existed decode as `.remote`, which is the safe reading
    /// for anything this app cannot show it wrote itself.
    private var savedOrigin: Origin?

    /// Who supplied the attachment. A URL's scheme cannot answer this: a peer can send `file:` just as easily as this
    /// app writes it, so the scheme says where the bytes claim to live, never who chose the path.
    public var origin: Origin {
        savedOrigin ?? .remote
    }

    public init(
        id: UUID,
        url: String,
        mimeType: String? = nil,
        fileName: String? = nil,
        fileSize: Int64? = nil,
        oobDescription: String? = nil
    ) {
        self.id = id
        self.url = url
        self.mimeType = mimeType
        self.fileName = fileName
        self.fileSize = fileSize
        self.oobDescription = oobDescription
        self.savedOrigin = .remote
    }

    /// An attachment for a file this app itself saved to the downloads folder, or one the user chose to send, directly
    /// or by an upload still under way.
    /// The only way to reach `.locallySaved`, so provenance cannot be claimed by a caller parsing a peer's stanza.
    public static func locallySaved(
        id: UUID,
        fileURL: URL,
        mimeType: String? = nil,
        fileSize: Int64? = nil
    ) -> Attachment {
        var attachment = Attachment(
            id: id, url: fileURL.absoluteString, mimeType: mimeType,
            fileName: fileURL.lastPathComponent, fileSize: fileSize
        )
        attachment.savedOrigin = .locallySaved
        return attachment
    }

    /// An attachment for a file the user uploaded, shared as the link `url`. The only way to name a `sentFile`.
    static func uploaded(id: UUID, url: String, file: FileTransferService.FileInfo) -> Attachment {
        var attachment = Attachment(id: id, url: url, mimeType: file.mimeType, fileName: file.name, fileSize: file.size)
        attachment.sentFile = file.sentFile
        return attachment
    }

    /// The file on this Mac that the user sent as this attachment, directly or by upload.
    var fileSentFromHere: URL? {
        localFileURL ?? sentFile?.url
    }

    /// The attachment with the file the user sent at another place, or, for an upload, without one.
    func keepingSentFile(at url: URL?) -> Attachment {
        var attachment = self
        if localFileURL == nil {
            attachment.sentFile = url.flatMap { sentFile?.moved(to: $0) }
        } else if let url {
            attachment.url = url.absoluteString
        }
        return attachment
    }

    /// The attachment's own file when it lives on disk. A finished upload has none: its file is `sentFile`.
    /// Only a `locallySaved` file qualifies: a peer that sends a `file:` URL is naming a path on the recipient's
    /// machine, and honouring it would open the recipient's own documents inside the sender's message.
    public var localFileURL: URL? {
        guard origin == .locallySaved, let parsed = URL(string: url), parsed.isFileURL else { return nil }
        return parsed
    }

    /// The attachment's address on the web, restricted to the schemes an image loader or the browser may be handed.
    /// The string comes from a peer, so anything else — `file:`, a custom scheme, something unparseable — resolves to
    /// nothing rather than reaching a loader that would act on it.
    public var remoteURL: URL? {
        guard let parsed = URL(string: url), parsed.isWebAddress else { return nil }
        return parsed
    }

    /// Whether a chat shows the attachment as a picture rather than as a file.
    public var isImage: Bool {
        mimeType.map(Self.isPicture(mimeType:)) == true
    }

    /// An SVG is shown as a file: a tiny one can take minutes to draw, and nothing can stop it once it has started.
    static func isPicture(mimeType: String) -> Bool {
        let type = mimeType.bareMediaType
        return type.hasPrefix("image/") && type != "image/svg+xml"
    }

    /// The name the attachment is shown under. Unless the file is one this app saved or the user chose to send, a peer
    /// chose the name, so it is reduced to one visible file name the way an offered file's is: a direction override or a
    /// control character could otherwise make it read as a different file.
    public var displayFileName: String {
        guard let fileName, !fileName.isEmpty else { return Self.fileName(forLink: url) }
        return origin == .locallySaved ? fileName : JingleFileDescription.sanitizeFileName(fileName)
    }

    /// The name a peer's link is shown and saved under: its last path component, reduced to one visible file name.
    public static func fileName(forLink link: String) -> String {
        JingleFileDescription.sanitizeFileName(URL(string: link)?.lastPathComponent ?? link)
    }

    public var formattedFileSize: String? {
        guard let fileSize else { return nil }
        return ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }
}

extension [Attachment] {
    /// Whether `body` only repeats one of these attachments' links, as the body of a shared file's message does. White
    /// space around either does not count.
    func areLinked(by body: String) -> Bool {
        linked(by: body) != nil
    }

    /// The attachment whose link is all that `body` holds.
    func linked(by body: String) -> Attachment? {
        let link = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return first { $0.url.trimmingCharacters(in: .whitespacesAndNewlines) == link }
    }
}

public extension [Attachment] {
    /// The web addresses these attachments' pictures are fetched from, without fragments, which are never sent.
    var pictureAddresses: Set<URL> {
        Set(lazy.filter(\.isImage).compactMap { (EncryptedFileLink(link: $0.url)?.downloadURL ?? $0.remoteURL)?.withoutFragment })
    }
}

public extension Sequence<URL> {
    /// The link of a message that is previewed: its first previewable one that is none of its pictures. A picture shows
    /// in the message itself, and fetching a preview would request it before the reader agrees. Links are compared as
    /// `URL`s, since a link found in text is percent-encoded.
    func firstPreviewable(besides pictures: Set<URL>) -> URL? {
        first { $0.isPreviewable && !pictures.contains($0.withoutFragment) }
    }
}
