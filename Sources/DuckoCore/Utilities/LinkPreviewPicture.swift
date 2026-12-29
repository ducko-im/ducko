import Foundation

/// Scales a web page's picture down to what a link preview shows. The page is untrusted, so what is decoded here is
/// bounded first. LinkPresentation has by then decoded the page's picture itself, at its full size.
package enum LinkPreviewPicture {
    /// The longest side of a preview's picture, which fills the end of a two-line card on Retina.
    package static let maxPixelSize = 240
    static let maxBytes = AvatarLimits.maxBytes
    /// Decoding takes time in proportion to the pixels, and a few megabytes of PNG can hold billions of them.
    static let maxSourcePixels = 50_000_000

    /// The picture in `data` as PNG of at most ``maxPixelSize`` on its longest side, or nil when it is over a bound or
    /// is no picture ImageIO can read.
    package static func scaledDown(_ data: Data) -> Data? {
        guard data.count <= maxBytes else { return nil }
        return PNGEncoder.encode(data, maxPixelSize: maxPixelSize, maxSourcePixels: maxSourcePixels)?.data
    }
}
