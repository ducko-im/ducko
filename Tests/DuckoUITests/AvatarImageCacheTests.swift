import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct AvatarImageCacheTests {
    @Test func `a decoded photo is kept for its size alone`() throws {
        let cache = AvatarImageCache()
        let photo = try pngData(of: Color.red.frame(width: 48, height: 48))

        let decoded = try #require(cache.image(for: photo, maxPixelSize: 24))

        #expect(cache.image(for: photo, maxPixelSize: 24) === decoded)
        #expect(cache.image(for: photo, maxPixelSize: 48)?.size == CGSize(width: 48, height: 48))
    }
}
