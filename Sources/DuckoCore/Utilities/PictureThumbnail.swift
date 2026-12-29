import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Reads pictures with ImageIO, which decodes one no larger than needed and never draws an SVG.
package enum PictureThumbnail {
    package enum Failure: Error {
        /// ImageIO knows no type for the data, or can't read it as that type.
        case unreadable
        /// The picture's header declares more pixels than allowed.
        case tooManyPixels
    }

    /// What the header of a picture says about it, upright.
    private struct Header {
        let width: Int
        let height: Int
        /// The size in points the picture is shown at.
        let size: CGSize

        init?(of source: CGImageSource) {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, PictureThumbnail.withoutMetadata as CFDictionary) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
            // Orientations from 5 on turn the picture on its side.
            let isTurned = (properties[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
            self.width = isTurned ? height : width
            self.height = isTurned ? width : height
            // One resolution for both sides, since the thumbnail follows the pixels. A made-up one must not shrink the
            // picture to nothing or blow it up.
            let dpi = min(max(properties[kCGImagePropertyDPIWidth] as? Double ?? 72, 72), 600)
            self.size = CGSize(width: Double(self.width) * 72 / dpi, height: Double(self.height) * 72 / dpi)
        }
    }

    /// Keeps ImageIO from parsing a picture's metadata, which can't be stopped and takes minutes for a small file made for it.
    /// ImageIO exports this key without documenting it, WebKit passes it too, and a format it means nothing to ignores it.
    ///
    /// The orientation is still read. The resolution isn't for a HEIC, or for a JPEG that has it only in its EXIF.
    private static var withoutMetadata: [CFString: Any] {
        ["kCGImageSourceSkipMetadata" as CFString: true]
    }

    /// How much of a file is read for its size at first.
    private static let startLength = 256 * 1024
    /// How much more is read of a TIFF, a WebP, or a JPEG whose start doesn't tell the size.
    private static let maxRestLength = 16 * 1024 * 1024

    /// The size in points of the picture at `url`, upright, or nil when it can't be read or isn't found in what is read of a
    /// large file. Nothing is decoded.
    package static func size(ofPictureAt url: URL) -> CGSize? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let start = try? file.read(upToCount: startLength) else { return nil }
        let startSource = source(of: start)
        if let header = startSource.flatMap(Header.init) { return header.size }
        switch startSource.flatMap(CGImageSourceGetType).flatMap({ UTType($0 as String) }) {
        case .jpeg?, .tiff?, .webP?:
            guard let rest = try? file.read(upToCount: maxRestLength) else { return nil }
            return source(of: start + rest).flatMap(Header.init)?.size
        // These state their size at a fixed place, whatever comes before the picture. ImageIO would look through all that,
        // which takes seconds for a file made for it.
        case .png?:
            return pixelSize(width: start.dropFirst(16).prefix(4), height: start.dropFirst(20).prefix(4))
        case .gif?:
            return pixelSize(width: start.dropFirst(6).prefix(2).reversed(), height: start.dropFirst(8).prefix(2).reversed())
        default:
            return nil
        }
    }

    /// The size whose sides are given by their bytes, the most significant first, or nil for one without an area.
    private static func pixelSize(width: some Sequence<UInt8>, height: some Sequence<UInt8>) -> CGSize? {
        let (width, height) = (width.reduce(0) { $0 << 8 | Int($1) }, height.reduce(0) { $0 << 8 | Int($1) })
        return width > 0 && height > 0 ? CGSize(width: width, height: height) : nil
    }

    /// Whether ImageIO finds a picture in `data`. Nothing is decoded for it.
    package static func isPicture(_ data: Data) -> Bool {
        source(of: data).flatMap { CGImageSourceCreateImageAtIndex($0, 0, withoutMetadata as CFDictionary) } != nil
    }

    /// The first image in `data`, upright. `maxPixelSize` gives its longest side from the upright size of the source, which
    /// it never exceeds. A source of more than `maxSourcePixels` is refused before it is decoded.
    package static func image(
        in data: Data, maxSourcePixels: Int = .max, maxPixelSize: (_ width: Int, _ height: Int) -> Int
    ) throws(Failure) -> CGImage {
        guard let source = source(of: data), let header = Header(of: source) else { throw .unreadable }
        let (width, height) = (header.width, header.height)
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, pixels <= maxSourcePixels else { throw .tooManyPixels }
        // The thumbnail path applies the picture's orientation, which would otherwise be lost.
        let options = withoutMetadata.merging([
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), maxPixelSize(width, height))
        ]) { $1 }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw .unreadable }
        return image
    }

    private static func source(of data: Data) -> CGImageSource? {
        CGImageSourceCreateWithData(firstFrame(of: firstPage(of: data)) as CFData, nil)
    }

    /// An animated WebP cut off after its first frame, and any other data as it is. ImageIO looks through all frames, as it
    /// does through the pages of a TIFF.
    private static func firstFrame(of data: Data) -> Data {
        let start = data.startIndex
        guard data.starts(with: Array("RIFF".utf8)), data.dropFirst(8).starts(with: Array("WEBP".utf8)) else { return data }
        // After the header of 12 bytes come chunks: a name of four bytes, the length of the content, and the content, filled up
        // to an even length.
        var chunk = 12
        while chunk + 8 <= data.count {
            let length = data[(start + chunk + 4) ..< (start + chunk + 8)].reversed().reduce(0) { $0 << 8 | Int($1) }
            let next = chunk + 8 + length + length % 2
            if data[(start + chunk)...].starts(with: Array("ANMF".utf8)) {
                guard next < data.count else { return data }
                var frame = data[..<(start + next)]
                // The header states the length of all that follows its first 8 bytes.
                frame.replaceSubrange((start + 4) ..< (start + 8), with: withUnsafeBytes(of: UInt32(next - 8).littleEndian) { Array($0) })
                return frame
            }
            chunk = next
        }
        return data
    }

    /// A TIFF without the pages after its first, and any other data as it is. ImageIO looks through all pages before it
    /// hands out the first, in a time that grows with the square of their number: minutes for a file within the size limit.
    private static func firstPage(of data: Data) -> Data {
        let start = data.startIndex
        guard data.count >= 16 else { return data }
        let isLittleEndian: Bool
        switch (data[start], data[start + 1]) {
        case (0x49, 0x49): isLittleEndian = true
        case (0x4D, 0x4D): isLittleEndian = false
        default: return data
        }
        func integer(at offset: Int, length: Int) -> Int? {
            guard offset >= 0, offset <= data.count - length else { return nil }
            let bytes = data[(start + offset) ..< (start + offset + length)]
            let value = (isLittleEndian ? Data(bytes.reversed()) : bytes).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            return Int(exactly: value)
        }
        let isBigTIFF: Bool
        switch integer(at: 2, length: 2) {
        case 42: isBigTIFF = false
        case 43: isBigTIFF = true
        default: return data
        }
        let (offsetLength, countLength, entryLength) = isBigTIFF ? (8, 8, 20) : (4, 2, 12)
        // The header ends with the offset of the first page's directory. That holds the number of its entries, the entries,
        // and the offset of the next page's directory.
        guard let directory = integer(at: offsetLength, length: offsetLength),
              let entryCount = integer(at: directory, length: countLength), entryCount < data.count else { return data }
        let nextPage = directory + countLength + entryCount * entryLength
        guard let next = integer(at: nextPage, length: offsetLength), next != 0 else { return data }
        var page = data
        page.resetBytes(in: (start + nextPage) ..< (start + nextPage + offsetLength))
        return page
    }
}
