import Foundation
import Testing

/// Small pictures made to keep ImageIO busy, as a contact might send to hang the app.
public enum CraftedPictures {
    /// A PNG of one pixel whose metadata takes ImageIO several seconds to parse, at a size that is read whole for its header.
    public static func pngWithSlowMetadata() throws -> Data {
        let properties = (0 ..< 40000).map { "<a:p\($0)>1</a:p\($0)>" }.joined()
        let metadata = "<x:xmpmeta xmlns:x='adobe:ns:meta/'><rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'>"
            + "<rdf:Description xmlns:a='http://a/'>\(properties)</rdf:Description></rdf:RDF></x:xmpmeta>"
        // zlib's header, the deflated text, and its checksum.
        let deflated = try Data((Data(metadata.utf8) as NSData).compressed(using: .zlib))
        let compressed = [0x78, 0x9C] + deflated + bytes(adler32(of: metadata.utf8))
        let chunk = Array("iTXt".utf8) + Array("XML:com.adobe.xmp".utf8) + [0, 1, 0, 0, 0] + compressed
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        let headerEnd = png.startIndex + 33
        return png[..<headerEnd] + bytes(UInt32(chunk.count - 4)) + chunk + bytes(checksum(of: chunk)) + png[headerEnd...]
    }

    /// A TIFF of `pages` gray pages of one pixel, in the byte order and the format asked for. ImageIO takes a few seconds to
    /// look through 100,000 of them.
    public static func tiff(pages: Int, isLittleEndian: Bool = true, isBigTIFF: Bool = false) -> Data {
        let offsetSize = isBigTIFF ? 8 : 4
        func integer(_ value: Int, _ size: Int) -> [UInt8] {
            isLittleEndian ? littleEndian(value, size) : littleEndian(value, size).reversed()
        }
        // Width, height, bits, compression, black is zero, where the pixel lies, samples, rows, and bytes. Type 3 has two bytes, 4 has four.
        let tags = [(256, 3, 1), (257, 3, 1), (258, 3, 8), (259, 3, 1), (262, 3, 1), (273, 4, 8), (277, 3, 1), (278, 3, 1), (279, 4, 1)]
        let entries = tags.flatMap { tag, type, value in
            let size = type == 3 ? 2 : 4
            return integer(tag, 2) + integer(type, 2) + integer(1, offsetSize) + integer(value, size) + Array(repeating: 0, count: offsetSize - size)
        }
        let page = integer(tags.count, isBigTIFF ? 8 : 2) + entries
        let header = Array((isLittleEndian ? "II" : "MM").utf8)
            + (isBigTIFF ? integer(43, 2) + integer(8, 2) + integer(0, 2) + integer(16, 8) : integer(42, 2) + integer(8, 4))
        var data = Data(header)
        for number in 1 ... pages {
            data += page
            data += integer(number == pages ? 0 : data.count + offsetSize, offsetSize)
        }
        return data
    }

    /// An animated WebP of `frames` frames of 2 by 2 pixels. ImageIO takes a few seconds to look through 80,000 of them.
    public static func webP(frames: Int) -> Data {
        func chunk(_ name: String, _ content: [UInt8]) -> [UInt8] {
            Array(name.utf8) + littleEndian(content.count, 4) + content + Array(repeating: 0, count: content.count % 2)
        }
        // A lossless picture in one color.
        let picture: [UInt8] = [0x56, 0x50, 0x38, 0x4C, 0x0F, 0x00, 0x00, 0x00, 0x2F, 0x01, 0x40, 0x00, 0x00, 0x07, 0x10, 0xFD, 0x8F, 0xFE, 0x07, 0x22, 0xA2, 0xFF, 0x01, 0x00]
        // The canvas and a frame give their sides less one.
        let sides = littleEndian(1, 3) + littleEndian(1, 3)
        let frame = chunk("ANMF", littleEndian(0, 6) + sides + littleEndian(50, 3) + [0] + picture)
        let start = Array("WEBP".utf8) + chunk("VP8X", [2, 0, 0, 0] + sides) + chunk("ANIM", littleEndian(0, 6))
        var data = Data("RIFF".utf8 + littleEndian(start.count + frames * frame.count, 4) + start)
        for _ in 0 ..< frames { data += frame }
        return data
    }

    private static func littleEndian(_ value: Int, _ size: Int) -> [UInt8] {
        (0 ..< size).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }

    /// Fails unless `body` is done within a second of processor time on this thread, to which other tests running at once
    /// don't add.
    public static func expectAtOnce<T>(sourceLocation: SourceLocation = #_sourceLocation, _ body: () throws -> T) rethrows -> T {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let result = try body()
        let seconds = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1_000_000_000
        #expect(seconds < 1, sourceLocation: sourceLocation)
        return result
    }

    private static func bytes(_ value: UInt32) -> [UInt8] {
        withUnsafeBytes(of: value.bigEndian) { Array($0) }
    }

    private static func adler32(of text: String.UTF8View) -> UInt32 {
        let sums = text.reduce((low: UInt32(1), high: UInt32(0))) { sums, byte in
            let low = (sums.low + UInt32(byte)) % 65521
            return (low, (sums.high + low) % 65521)
        }
        return sums.high << 16 | sums.low
    }

    /// The CRC-32 that ends a PNG chunk.
    private static func checksum(of bytes: [UInt8]) -> UInt32 {
        ~bytes.reduce(0xFFFF_FFFF) { sum, byte in
            (0 ..< 8).reduce(sum ^ UInt32(byte)) { value, _ in value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        }
    }
}
