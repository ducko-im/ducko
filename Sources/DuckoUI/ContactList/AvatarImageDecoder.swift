import AppKit
import DuckoCore
import Foundation

/// Bounded decode for avatar image data, extracted from `AvatarView` so the
/// byte-cap and decode-failure paths are unit-testable. Image bytes arrive from
/// peer vCard photos and PEP avatars and are therefore untrusted: oversized or
/// decompression-heavy payloads must not hang the decode or exhaust memory.
enum AvatarImageDecoder {
    static let maxBytes = AvatarLimits.maxBytes
    /// Decoding takes time in proportion to the pixels, and a few kilobytes can hold billions of them.
    private static let maxSourcePixels = 50_000_000

    /// Decode `data` at a bounded pixel size, returning `nil` for payloads over
    /// `maxBytes`, pictures of too many pixels, or data that can't be decoded. The retained result is bounded to
    /// `maxPixelSize` rather than the source's full resolution.
    static func decode(_ data: Data, maxPixelSize: Int) -> NSImage? {
        guard data.count <= maxBytes,
              let cgImage = try? PictureThumbnail.image(in: data, maxSourcePixels: maxSourcePixels, maxPixelSize: { _, _ in max(maxPixelSize, 1) }) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}
