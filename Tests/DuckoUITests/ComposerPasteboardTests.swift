import AppKit
import DuckoCore
import DuckoTestSupport
import Testing
import UniformTypeIdentifiers
@testable import DuckoUI

@MainActor
struct ComposerPasteboardTests {
    /// A pasteboard of the test's own, released when the test ends.
    final class Board {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))

        deinit {
            pasteboard.releaseGlobally()
        }

        /// Writes one item per entry, each holding the given types' data.
        func write(_ items: [[NSPasteboard.PasteboardType: Data]]) {
            pasteboard.clearContents()
            let pasteboardItems = items.map { types in
                let item = NSPasteboardItem()
                for (type, data) in types {
                    item.setData(data, forType: type)
                }
                return item
            }
            pasteboard.writeObjects(pasteboardItems)
        }
    }

    static func text(_ string: String) -> Data {
        Data(string.utf8)
    }

    static func rtf(_ string: String) throws -> Data {
        try NSAttributedString(string: string).data(from: NSRange(location: 0, length: string.utf16.count), documentAttributes: [
            .documentType: NSAttributedString.DocumentType.rtf
        ])
    }

    /// A 2×2 image encoded as `type`.
    static func image(_ type: UTType) throws -> Data {
        let representation = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let fileType: NSBitmapImageRep.FileType = type == .tiff ? .tiff : .png
        return try #require(representation.representation(using: fileType, properties: [:]))
    }

    static let imageAddress = "https://example.com/photo.png"

    @Test func `copied files are attached in item order, not pasted as their names`() {
        let board = Board()
        let first = URL(fileURLWithPath: "/tmp/first.txt")
        let second = URL(fileURLWithPath: "/tmp/second.pdf")
        board.write([
            [.fileURL: Self.text(first.absoluteString), .string: Self.text("first.txt")],
            [.fileURL: Self.text(second.absoluteString), .string: Self.text("second.pdf")]
        ])

        #expect(ComposerPasteboard.paste(on: board.pasteboard) == .attachment(.files([first, second])))
        #expect(ComposerPasteboard.files(on: board.pasteboard) == [first, second])
    }

    @Test func `text that comes with an image is pasted as text`() throws {
        let board = Board()
        try board.write([[.string: Self.text("Look at this"), .png: Self.image(.png)]])

        #expect(ComposerPasteboard.paste(on: board.pasteboard) == .text("Look at this"))
    }

    @Test func `an image carrying its own address, as a browser copies one, is attached`() throws {
        let board = Board()
        let image = try Self.image(.png)
        board.write([[.png: image, .URL: Self.text(Self.imageAddress), .string: Self.text(Self.imageAddress)]])

        #expect(ComposerPasteboard.paste(on: board.pasteboard) == .attachment(.image(image, name: "Pasted Image")))
    }

    @Test func `an image item with empty text is attached`() throws {
        let board = Board()
        let image = try Self.image(.png)
        board.write([[.png: image, .string: Self.text(" \n")]])

        #expect(ComposerPasteboard.paste(on: board.pasteboard) == .attachment(.image(image, name: "Pasted Image")))
    }

    @Test(arguments: [false, true])
    func `an address or a caption on an item of its own beside an image is pasted as text`(isRichText: Bool) throws {
        let board = Board()
        let text: [NSPasteboard.PasteboardType: Data] = isRichText ? try [.rtf: Self.rtf("A caption")] : [.URL: Self.text(Self.imageAddress)]
        try board.write([text, [.png: Self.image(.png)]])

        #expect(ComposerPasteboard.paste(on: board.pasteboard) == .text(isRichText ? "A caption" : Self.imageAddress))
    }

    @Test func `an address alone is pasted as text`() {
        let board = Board()
        board.write([[.URL: Self.text(Self.imageAddress)]])

        #expect(ComposerPasteboard.paste(on: board.pasteboard) == .text(Self.imageAddress))
    }

    @Test func `text that is only whitespace is pasted when nothing else is`() {
        let board = Board()
        board.write([[.string: Self.text("\t \n")]])

        #expect(ComposerPasteboard.paste(on: board.pasteboard) == .text("\t \n"))
    }

    @Test(arguments: ["", "\u{FFFC}", " \u{FFFC} "])
    func `empty text, or text that only holds an attachment, pastes nothing`(text: String) {
        let board = Board()
        board.write([[.string: Self.text(text)]])

        #expect(ComposerPasteboard.paste(on: board.pasteboard) == nil)
    }

    @Test func `an image type whose data cannot be read is reported as unreadable`() {
        let board = Board()
        board.pasteboard.clearContents()
        board.pasteboard.declareTypes([.png], owner: nil)

        #expect(ComposerPasteboard.paste(on: board.pasteboard) == .attachment(.unreadableImage))
    }

    @Test func `a file or an image offers an attachment, and text alone does not`() throws {
        let board = Board()
        board.write([[.fileURL: Self.text(URL(fileURLWithPath: "/tmp/a.txt").absoluteString)]])
        #expect(ComposerPasteboard.offersAttachment(board.pasteboard))

        try board.write([[.tiff: Self.image(.tiff)]])
        #expect(ComposerPasteboard.offersAttachment(board.pasteboard))

        board.write([[.string: Self.text("hello")]])
        #expect(!ComposerPasteboard.offersAttachment(board.pasteboard))
    }

    @Test(arguments: [(UTType.tiff, "tiff", "image/tiff"), (.png, "png", "image/png")])
    func `a pasted image is saved under the extension and type of its format`(type: UTType, fileExtension: String, mimeType: String) async throws {
        try await withTemporaryDirectory { folder in
            let url = try ComposerPasteboard.writeImage(Self.image(type), named: "Pasted Image", in: SessionFiles(root: folder))
            let fixture = try await ChatWindowFixture.make()

            fixture.windowState.addAttachment(url: url)

            #expect(url.lastPathComponent == "Pasted Image.\(fileExtension)")
            #expect(fixture.windowState.pendingAttachments.first?.mimeType == mimeType)
        }
    }

    /// An image from the web can be made to keep ImageIO busy. It is attached as it is.
    @Test func `an image made to keep ImageIO busy is saved at once`() throws {
        try withTemporaryDirectory { folder in
            for (data, pathExtension) in try [(CraftedPictures.pngWithSlowMetadata(), "png"), (CraftedPictures.tiff(pages: 100_000), "tiff")] {
                let file = try CraftedPictures.expectAtOnce {
                    try ComposerPasteboard.writeImage(data, named: "Pasted Image", in: SessionFiles(root: folder))
                }
                #expect(file.pathExtension == pathExtension)
                #expect(try Data(contentsOf: file) == data)
            }
        }
    }

    @Test(arguments: [Data("not an image".utf8), Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])])
    func `data that is no decodable image is not saved`(data: Data) throws {
        try withTemporaryDirectory { folder in
            #expect(throws: ComposerPasteboard.ImageError.self) {
                try ComposerPasteboard.writeImage(data, named: "Pasted Image", in: SessionFiles(root: folder))
            }
            let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            #expect(files.isEmpty)
        }
    }
}
