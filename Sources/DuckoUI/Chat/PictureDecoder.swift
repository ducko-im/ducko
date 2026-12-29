import AppKit
import DuckoCore

/// Decodes a chat's pictures no larger than the largest frame a chat draws needs. They come from other people, so what is
/// decoded is bounded first. Decoding can take long, so call it off the main actor, as `PictureStore` does.
enum PictureDecoder {
    enum Outcome {
        /// Its size is its pixel size.
        case image(NSImage)
        /// A picture that is too large to decode here. It can still be opened.
        case tooLargeToShow
    }

    /// The frame a picture fills, cropped: the widest a chat draws one, on Retina.
    private static let frame = (width: 480.0, height: 360.0)
    /// Keeps a very long picture, whose short side alone fills the frame, from being decoded almost whole.
    private static let maxPixelSize = 2048
    private static let maxSourcePixels = 100_000_000

    /// The picture in `data`, or that it is too large to show. Throws `notAPicture` for anything ImageIO can't read, which
    /// includes an SVG.
    @Sendable
    static func decode(_ data: Data) throws -> Outcome {
        do {
            let image = try PictureThumbnail.image(in: data, maxSourcePixels: maxSourcePixels, maxPixelSize: thumbnailSize)
            return .image(NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)))
        } catch {
            switch error {
            case .unreadable: throw PictureStore.PictureError.notAPicture
            case .tooManyPixels: return .tooLargeToShow
            }
        }
    }

    /// The length of the longest side at which a picture of this size just covers the frame, up to `maxPixelSize`.
    private static func thumbnailSize(width: Int, height: Int) -> Int {
        let scale = max(frame.width / Double(width), frame.height / Double(height))
        return min(Int((Double(max(width, height)) * scale).rounded(.up)), maxPixelSize)
    }
}
