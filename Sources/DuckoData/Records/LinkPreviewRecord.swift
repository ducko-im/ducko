import Foundation
import SwiftData

@Model
final class LinkPreviewRecord {
    @Attribute(.unique) var url: String
    var title: String?
    var imageData: Data?
    var fetchedAt: Date

    init(
        url: String,
        title: String? = nil,
        imageData: Data? = nil,
        fetchedAt: Date = Date()
    ) {
        self.url = url
        self.title = title
        self.imageData = imageData
        self.fetchedAt = fetchedAt
    }
}
