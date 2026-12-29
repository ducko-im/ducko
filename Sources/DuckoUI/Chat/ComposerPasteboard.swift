import AppKit
import DuckoCore
import ImageIO
import UniformTypeIdentifiers

/// What a paste or a drop into a chat holds: text, files, files another app only promises, or the data of an image.
enum ComposerPasteboard {
    enum Attachment: Equatable {
        case files([URL])
        /// Files another app writes only once they are asked for.
        case promises([NSFilePromiseReceiver])
        case image(Data, name: String)
        /// An image type is on the pasteboard, but its data cannot be read.
        case unreadableImage
    }

    enum ImageError: LocalizedError {
        case unreadable
        case unknownFormat
        case undecodable
        case unwritable(any Error)

        var errorDescription: String? {
            switch self {
            case .unreadable: "The image could not be read"
            case .unknownFormat: "The image is in a format Ducko can't read"
            case .undecodable: "The image is damaged"
            case .unwritable: "The image could not be saved for sending"
            }
        }
    }

    /// The types a paste can insert as text, in the order an item's text is read from them.
    static let textTypes: [NSPasteboard.PasteboardType] = [.string, .rtf, .rtfd, .html, .URL]

    /// Whether the pasteboard offers a file or an image. Reads only the types: reading contents outside a paste the user
    /// asked for raises the system's clipboard-access alert.
    static func offersAttachment(_ board: NSPasteboard) -> Bool {
        guard let types = board.types else { return false }
        return types.contains(.fileURL) || types.contains { UTType($0.rawValue)?.conforms(to: .image) == true }
    }

    /// Whether the pasteboard offers anything a paste inserts as text. Reads only the types, like `offersAttachment`.
    static func offersText(_ board: NSPasteboard) -> Bool {
        guard let types = board.types else { return false }
        return types.contains { textTypes.contains($0) }
    }

    /// What a paste or a drop inserts.
    enum Paste: Equatable {
        case text(String)
        case attachment(Attachment)
    }

    /// What a paste of `board` inserts, or nil when it holds nothing to paste. Files win, since a copied file also
    /// carries its name as text. Meaningful text, that of the first item with any, then wins over an image, which a
    /// browser's or a document's copy carries alongside. Text that is only whitespace is pasted when nothing else is.
    static func paste(on board: NSPasteboard) -> Paste? {
        content(of: board, takesPromises: false)?.paste(imageName: "Pasted Image")
    }

    /// The types a drop view registers for: files, files another app promises, and images.
    static var droppableTypes: [NSPasteboard.PasteboardType] {
        [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
            + NSImage.imageTypes.map { NSPasteboard.PasteboardType($0) }
    }

    /// What a drop of `board` inserts, or nil when it holds nothing to insert. As for a paste, except that files another app
    /// promises come before text, since a browser's picture carries its address beside the promise.
    static func drop(on board: NSPasteboard) -> Paste? {
        content(of: board, takesPromises: true)?.paste(imageName: "Image")
    }

    /// Whether a drop of `board` would attach something rather than insert text. An image's data is not read for this.
    static func offersDroppedAttachment(_ board: NSPasteboard) -> Bool {
        switch content(of: board, takesPromises: true) {
        case .files, .promises, .image: true
        case .text, nil: false
        }
    }

    private static func promises(on board: NSPasteboard) -> [NSFilePromiseReceiver] {
        board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []
    }

    /// What of a pasteboard is taken.
    private enum Content {
        case files([URL])
        case promises([NSFilePromiseReceiver])
        case text(String)
        case image(item: NSPasteboardItem, type: NSPasteboard.PasteboardType)

        /// Reads the image's data.
        func paste(imageName: String) -> Paste {
            switch self {
            case let .files(urls): .attachment(.files(urls))
            case let .promises(receivers): .attachment(.promises(receivers))
            case let .text(text): .text(text)
            case let .image(item, type): .attachment(item.data(forType: type).map { .image($0, name: imageName) } ?? .unreadableImage)
            }
        }
    }

    private static func content(of board: NSPasteboard, takesPromises: Bool) -> Content? {
        let fileURLs = files(on: board)
        if !fileURLs.isEmpty { return .files(fileURLs) }
        let promises = takesPromises ? promises(on: board) : []
        if !promises.isEmpty { return .promises(promises) }
        return textOrImage(on: board)
    }

    private static func textOrImage(on board: NSPasteboard) -> Content? {
        var image: Content?
        var whitespace: String?
        for item in board.pasteboardItems ?? [] {
            let text = plainText(of: item)
            if let meaningful = meaningfulText(text, of: item) { return .text(meaningful) }
            // The first type is the original. Safari lists a TIFF after it.
            if image == nil, let type = imageType(of: item) {
                image = .image(item: item, type: type)
            }
            if whitespace == nil, let text, !text.isEmpty, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                whitespace = text
            }
        }
        return image ?? whitespace.map(Content.text)
    }

    /// Every file on the pasteboard, in item order, whatever name or path text the items also carry.
    static func files(on board: NSPasteboard) -> [URL] {
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return urls ?? []
    }

    /// Writes `data` to a session file called `name`, with the extension of the image's actual format, so the attachment is
    /// sent with the matching type.
    static func writeImage(_ data: Data, named name: String, in sessionFiles: SessionFiles) throws -> URL {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
              let fileExtension = type.preferredFilenameExtension else { throw ImageError.unknownFormat }
        guard PictureThumbnail.isPicture(data) else { throw ImageError.undecodable }
        do {
            let url = try sessionFiles.makeFolder().appendingPathComponent(name).appendingPathExtension(fileExtension)
            try data.write(to: url)
            return url
        } catch {
            throw ImageError.unwritable(error)
        }
    }

    // MARK: - Items

    private static func imageType(of item: NSPasteboardItem) -> NSPasteboard.PasteboardType? {
        item.types.first { UTType($0.rawValue)?.conforms(to: .image) == true }
    }

    /// The item's `text`, or nil when it holds only whitespace and attachment characters, as rich text that only wraps
    /// an image does. It is nil too when the text is only an address on an item that carries an image, since a
    /// browser's Copy Image puts the image's address beside its data.
    private static func meaningfulText(_ text: String?, of item: NSPasteboardItem) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FFFC}")))
        guard !trimmed.isEmpty else { return nil }
        if imageType(of: item) != nil, isAddress(trimmed) { return nil }
        return text
    }

    private static func isAddress(_ text: String) -> Bool {
        text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil && URL(string: text)?.scheme != nil
    }

    /// The text of the first representation the item carries among `textTypes`.
    private static func plainText(of item: NSPasteboardItem) -> String? {
        for type in textTypes where item.types.contains(type) {
            switch type {
            case .rtf, .rtfd, .html:
                guard let data = item.data(forType: type) else { continue }
                let documentType: NSAttributedString.DocumentType = switch type {
                case .rtf: .rtf
                case .rtfd: .rtfd
                default: .html
                }
                return (try? NSAttributedString(data: data, options: [.documentType: documentType], documentAttributes: nil))?.string
            default:
                return item.string(forType: type)
            }
        }
        return nil
    }
}
