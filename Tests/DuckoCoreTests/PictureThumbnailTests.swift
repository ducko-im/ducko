import CoreGraphics
import DuckoTestSupport
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import DuckoCore

struct PictureThumbnailTests {
    /// A blank picture whose pixels are stored `width` by `height`, encoded with `orientation`.
    private static func encoded(
        as type: UTType = .jpeg, width: Int, height: Int, orientation: Int = 1, dpi: Int = 72, verticalDPI: Int? = nil
    ) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [
            kCGImagePropertyOrientation: orientation, kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: verticalDPI ?? dpi
        ] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test(arguments: [1, 6], [UTType.jpeg, .png, .tiff, .heic])
    func `the size is asked for with the upright sides of the source, and the thumbnail is upright`(orientation: Int, type: UTType) throws {
        let isTurned = orientation == 6
        let data = try Self.encoded(as: type, width: 80, height: 40, orientation: orientation)
        var sourceSize: [Int] = []

        let image = try PictureThumbnail.image(in: data) { width, height in
            sourceSize = [width, height]
            return 20
        }

        #expect(sourceSize == (isTurned ? [40, 80] : [80, 40]))
        #expect(image.width == (isTurned ? 10 : 20) && image.height == (isTurned ? 20 : 10))
    }

    @Test func `a source is never enlarged, and one with too many pixels is refused from its header`() throws {
        let data = try Self.encoded(width: 80, height: 40)

        let image = try PictureThumbnail.image(in: data) { _, _ in 500 }
        #expect(image.width == 80 && image.height == 40)

        let error = #expect(throws: PictureThumbnail.Failure.self) {
            try PictureThumbnail.image(in: data, maxSourcePixels: 80 * 40 - 1) { _, _ in
                Issue.record("Asked for a size")
                return 20
            }
        }
        #expect(error == .tooManyPixels)
    }

    /// The thumbnail is cropped to a frame of this size, so both sides follow one resolution. One that is out of range is
    /// brought back into it.
    @Test(arguments: [
        (orientation: 1, dpi: 72, verticalDPI: 72, size: CGSize(width: 80, height: 40)), (6, 144, 144, CGSize(width: 20, height: 40)),
        (1, 144, 72, CGSize(width: 40, height: 20)), (1, 1, 1, CGSize(width: 80, height: 40)), (1, 60000, 60000, CGSize(width: 9.6, height: 4.8))
    ])
    func `the size in points follows the picture's resolution and orientation`(orientation: Int, dpi: Int, verticalDPI: Int, size: CGSize) throws {
        try withTemporaryDirectory { directory in
            let file = directory.appending(path: "photo.jpg")
            try Self.encoded(width: 80, height: 40, orientation: orientation, dpi: dpi, verticalDPI: verticalDPI).write(to: file)

            #expect(PictureThumbnail.size(ofPictureAt: file) == size)
        }
    }

    /// ImageIO goes by the PICT header after 512 bytes. AppKit goes by the name's extension and would draw the SVG, which can
    /// hang even at a few bytes.
    @Test func `a file that is a PICT and an SVG at once is sized as the PICT`() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appending(path: "photo.svg")
            var bytes = Array("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\" height=\"30\"/>".utf8)
            bytes += Array(repeating: UInt8(ascii: " "), count: 511 - bytes.count) + [0]
            bytes += [
                0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03, 0x00, 0x04, 0x00, 0x11, 0x02, 0xFF, 0x0C, 0x00, 0xFF, 0xFE, 0x00, 0x00, 0x00,
                0x48, 0x00, 0x00, 0x00, 0x48, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF
            ]
            try Data(bytes).write(to: file)

            #expect(PictureThumbnail.size(ofPictureAt: file) == CGSize(width: 4, height: 3))
        }
    }

    @Test func `an SVG has no size`() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appending(path: "logo.svg")
            try Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"4\" height=\"3\"/>".utf8).write(to: file)

            #expect(PictureThumbnail.size(ofPictureAt: file) == nil)
        }
    }

    /// Read without protection, each takes ImageIO several seconds.
    @Test func `a picture made to keep ImageIO busy is sized and decoded at once`() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appending(path: "photo.png")
            let slowMetadata = try CraftedPictures.pngWithSlowMetadata()
            try slowMetadata.write(to: file)
            let manyPages = CraftedPictures.tiff(pages: 100_000)

            #expect(CraftedPictures.expectAtOnce { PictureThumbnail.size(ofPictureAt: file) } == CGSize(width: 1, height: 1))
            try manyPages.write(to: file)
            #expect(CraftedPictures.expectAtOnce { PictureThumbnail.size(ofPictureAt: file) } == CGSize(width: 1, height: 1))
            for data in [slowMetadata, manyPages] {
                #expect(CraftedPictures.expectAtOnce { PictureThumbnail.isPicture(data) })
                #expect(try CraftedPictures.expectAtOnce { try PictureThumbnail.image(in: data) { _, _ in 1 } }.width == 1)
            }
        }
    }

    @Test(arguments: [true, false], [true, false])
    func `a TIFF of many pages is read as its first, in either byte order and format`(isLittleEndian: Bool, isBigTIFF: Bool) throws {
        let data = CraftedPictures.tiff(pages: 100_000, isLittleEndian: isLittleEndian, isBigTIFF: isBigTIFF)

        #expect(try CraftedPictures.expectAtOnce { try PictureThumbnail.image(in: data) { _, _ in 1 } }.width == 1)
    }

    @Test func `an animated WebP is read as its first frame`() throws {
        for frames in [1, 2, 80000] {
            let data = CraftedPictures.webP(frames: frames)
            #expect(try CraftedPictures.expectAtOnce { try PictureThumbnail.image(in: data) { _, _ in 2 } }.width == 2)
        }
    }

    @Test func `a size is taken from the start of a large file`() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appending(path: "photo.jpg")
            try (Self.encoded(width: 80, height: 40) + Data(count: 1_000_000)).write(to: file)

            #expect(PictureThumbnail.size(ofPictureAt: file) == CGSize(width: 80, height: 40))
        }
    }

    /// ImageIO writes the directory of a TIFF, which has the size, at its end.
    @Test(arguments: [(side: 400, isSized: true), (2500, false)])
    func `a file whose start doesn't tell the size is looked through unless it is very large`(side: Int, isSized: Bool) throws {
        try withTemporaryDirectory { directory in
            let file = directory.appending(path: "photo.tiff")
            try Self.encoded(as: .tiff, width: side, height: side).write(to: file)

            #expect(PictureThumbnail.size(ofPictureAt: file) == (isSized ? CGSize(width: side, height: side) : nil))
        }
    }

    /// ImageIO would look through all that comes before the picture.
    @Test func `a PNG and a GIF tell their size however much comes before the picture`() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appending(path: "photo")
            let png = try Self.encoded(as: .png, width: 300, height: 200)
            try (png.prefix(33) + [0, 16, 0, 0] + Data("tEXt".utf8) + Data(count: 1 << 20)).write(to: file)
            #expect(PictureThumbnail.size(ofPictureAt: file) == CGSize(width: 300, height: 200))

            let gif = try Self.encoded(as: .gif, width: 300, height: 200)
            let block: [UInt8] = [255] + Array(repeating: UInt8(ascii: "a"), count: 255)
            let comment: [UInt8] = [0x21, 0xFE] + Array(repeating: block, count: 1200).joined() + [0]
            // After the header and the colors, of which the header gives the number.
            let picture = 13 + 3 << (Int(gif[10] & 7) + 1)
            try (gif.prefix(picture) + comment + gif.dropFirst(picture)).write(to: file)
            #expect(PictureThumbnail.size(ofPictureAt: file) == CGSize(width: 300, height: 200))
        }
    }

    @Test func `data of no picture type is unreadable`() {
        let error = #expect(throws: PictureThumbnail.Failure.self) { try PictureThumbnail.image(in: Data("<html>".utf8)) { _, _ in 20 } }
        #expect(error == .unreadable)
    }
}
