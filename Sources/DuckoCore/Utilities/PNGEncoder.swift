import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Re-encodes a picture as PNG, the form XEP-0084 identifies an avatar by, scaled down where it is larger than needed.
enum PNGEncoder {
    struct Image {
        let data: Data
        let width: Int
        let height: Int
    }

    /// The longest side a published avatar keeps when its PNG is small enough: sharp at avatar sizes on Retina.
    static let maxPixelSize = 512
    /// The longest sides tried in turn for an avatar whose PNG is too large. At the last one even noise stays near the
    /// byte limit.
    private static let smallerAvatarPixelSizes = [384, 256, 192, 128]

    /// The first image in `data` as the PNG to publish as an avatar, or nil when `data` is not a picture ImageIO can
    /// read. A PNG over `AvatarLimits.maxPublishedBytes` is scaled down until it fits or no smaller size is left.
    @concurrent
    static func encodeAvatar(_ data: Data) async -> Image? {
        guard let largest = encode(data) else { return nil }
        var image = largest
        for size in smallerAvatarPixelSizes where image.data.count > AvatarLimits.maxPublishedBytes {
            guard let smaller = encode(largest.data, maxPixelSize: size) else { return nil }
            image = smaller
        }
        return image
    }

    /// The first image in `data` as PNG, upright and with its longest side scaled down to `maxPixelSize`, or nil when
    /// `data` is not a picture ImageIO can read or holds more than `maxSourcePixels`.
    static func encode(_ data: Data, maxPixelSize: Int = PNGEncoder.maxPixelSize, maxSourcePixels: Int = .max) -> Image? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, pixels <= maxSourcePixels else { return nil }
        // The thumbnail path applies the picture's orientation, which the PNG would otherwise lose.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(width, height, 1), maxPixelSize)
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }

        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return Image(data: png as Data, width: image.width, height: image.height)
    }
}
