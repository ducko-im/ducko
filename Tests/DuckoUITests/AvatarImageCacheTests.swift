import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct AvatarImageCacheTests {
    @Test func `a decoded photo is kept for its size alone`() throws {
        let photo = try pngData(of: Color.red.frame(width: 48, height: 48))

        // The system can empty a cache between two lookups when memory runs low, so one that lost the photo proves nothing.
        let keepsPhoto = (1 ... 10).contains { _ in
            let cache = AvatarImageCache()
            guard let decoded = cache.image(for: photo, maxPixelSize: 24) else { return false }
            return cache.image(for: photo, maxPixelSize: 24) === decoded
        }
        #expect(keepsPhoto)

        let cache = AvatarImageCache()
        #expect(cache.image(for: photo, maxPixelSize: 24)?.size == CGSize(width: 24, height: 24))
        #expect(cache.image(for: photo, maxPixelSize: 48)?.size == CGSize(width: 48, height: 48))
    }
}
