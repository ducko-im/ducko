import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import DuckoCore

struct LinkPreviewPictureTests {
    @Test
    func `A page's picture is scaled down to 240 pixels on its longest side`() throws {
        let picture = try #require(try LinkPreviewPicture.scaledDown(imageData(width: 1200, height: 600, type: .jpeg)))

        let png = try #require(PNGEncoder.encode(picture))
        #expect(picture.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        #expect(png.width == 240)
        #expect(png.height == 120)
    }

    @Test
    func `A small picture keeps its size`() throws {
        let picture = try #require(try LinkPreviewPicture.scaledDown(imageData(width: 60, height: 40, type: .png)))

        let png = try #require(PNGEncoder.encode(picture))
        #expect(png.width == 60)
        #expect(png.height == 40)
    }

    @Test(arguments: [Data(), Data("<html></html>".utf8)])
    func `Data that is no picture gives none`(data: Data) {
        #expect(LinkPreviewPicture.scaledDown(data) == nil)
    }

    @Test
    func `A readable picture over the byte cap gives none`() throws {
        // Bytes after the end of a PNG are ignored, so padding makes the file large without making it unreadable.
        let png = try imageData(width: 60, height: 40, type: .png)
        let atCap = png + Data(count: LinkPreviewPicture.maxBytes - png.count)

        #expect(LinkPreviewPicture.scaledDown(atCap) != nil)
        #expect(LinkPreviewPicture.scaledDown(atCap + [0]) == nil)
    }

    @Test
    func `A small file with too many pixels gives none`() throws {
        let side = 7100
        let context = try #require(CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(alpha: .none)
        ))
        let image = try #require(context.makeImage())
        let png = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        try #require(png.length < LinkPreviewPicture.maxBytes)

        #expect(LinkPreviewPicture.scaledDown(png as Data) == nil)
    }
}
