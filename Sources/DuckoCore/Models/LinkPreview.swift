import Foundation

public struct LinkPreview: Sendable, Equatable {
    public var url: String
    public var title: String?
    /// The page's picture as PNG, scaled down to the size a preview shows.
    public var imageData: Data?
    public var fetchedAt: Date

    public init(
        url: String,
        title: String? = nil,
        imageData: Data? = nil,
        fetchedAt: Date
    ) {
        self.url = url
        self.title = title
        self.imageData = imageData
        self.fetchedAt = fetchedAt
    }
}
