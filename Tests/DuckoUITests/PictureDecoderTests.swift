import AppKit
import DuckoCore
import Testing
@testable import DuckoUI

struct PictureDecoderTests {
    /// A blank PNG with one bit per pixel, so a large one is quick to make and to read.
    static func png(width: Int, height: Int) throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 1, samplesPerPixel: 1, hasAlpha: false, isPlanar: false,
            colorSpaceName: .deviceWhite, bytesPerRow: 0, bitsPerPixel: 0
        ))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    private static func size(of data: Data) throws -> [Int]? {
        guard case let .image(image) = try PictureDecoder.decode(data) else { return nil }
        return [Int(image.size.width), Int(image.size.height)]
    }

    /// Chat pictures fill a frame of 240×180 points and are cropped to it.
    @Test(arguments: [
        (source: [4000, 1000], thumbnail: [1440, 360]),
        (source: [1170, 2532], thumbnail: [480, 1039]),
        (source: [1000, 100_000], thumbnail: [20, 2048]),
        (source: [100, 50], thumbnail: [100, 50])
    ])
    func `a thumbnail covers the frame, within a longest side and never beyond its source`(source: [Int], thumbnail: [Int]) throws {
        let size = try #require(try Self.size(of: Self.png(width: source[0], height: source[1])))

        #expect(zip(size, thumbnail).allSatisfy { abs($0 - $1) <= 1 }, "\(size)")
    }

    @Test func `a picture with too many pixels is too large to show`() throws {
        #expect(try Self.size(of: Self.png(width: 20000, height: 5001)) == nil)
    }

    /// An SVG can come under the name of another format, and would be drawn by AppKit, however long that takes.
    @Test(arguments: [
        "<!DOCTYPE html><html><body>Not found</body></html>", "",
        "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1e30\" height=\"30\"><rect width=\"40\" height=\"30\" fill=\"red\"/></svg>"
    ])
    func `an error page and an SVG are no pictures`(text: String) {
        #expect(throws: PictureStore.PictureError.self) { try PictureDecoder.decode(Data(text.utf8)) }
    }
}
