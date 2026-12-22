import DuckoCore
import Foundation

/// Non-blocking link-preview fetcher that records the links it was asked for and returns a fixed preview, for asserting
/// whether a fetch fired.
public actor CountingLinkPreviewFetcher: LinkPreviewFetcher {
    public private(set) var requestedURLs: [String] = []

    public var invocationCount: Int {
        requestedURLs.count
    }

    public init() {}

    public func fetchPreview(for url: URL) async throws -> LinkPreview? {
        requestedURLs.append(url.absoluteString)
        return LinkPreview(
            url: url.absoluteString,
            title: "Counted Title",
            fetchedAt: Date()
        )
    }
}
