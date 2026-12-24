import AppKit
import Foundation

/// Keeps decoded avatars, so a new view shows its photo in the first frame without decoding it again. There is one cache
/// per pixel size, since each is keyed by the photo's data alone.
@MainActor
final class AvatarImageCache {
    private final class Entry {
        let image: NSImage?

        init(_ image: NSImage?) {
            self.image = image
        }
    }

    static let shared = AvatarImageCache()

    /// The bytes kept at each size. Photos come from other people and can be megabytes each.
    private static let totalCostLimit = 32 * 1024 * 1024

    private var entriesByPixelSize: [Int: NSCache<NSData, Entry>] = [:]

    /// The photo in `data`, decoded at `maxPixelSize` unless it is kept already. Nil when it cannot be decoded, which is
    /// kept too.
    func image(for data: Data, maxPixelSize: Int) -> NSImage? {
        let entries = entries(at: maxPixelSize)
        if let kept = entries.object(forKey: data as NSData) { return kept.image }
        let entry = Entry(AvatarImageDecoder.decode(data, maxPixelSize: maxPixelSize))
        entries.setObject(entry, forKey: data as NSData, cost: data.count + maxPixelSize * maxPixelSize * 4)
        return entry.image
    }

    private func entries(at maxPixelSize: Int) -> NSCache<NSData, Entry> {
        if let entries = entriesByPixelSize[maxPixelSize] { return entries }
        let entries = NSCache<NSData, Entry>()
        entries.totalCostLimit = Self.totalCostLimit
        entriesByPixelSize[maxPixelSize] = entries
        return entries
    }
}
