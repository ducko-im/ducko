import DuckoCore
import Foundation
import LinkPresentation
import UniformTypeIdentifiers

struct LPLinkPreviewFetcher: LinkPreviewFetcher {
    func fetchPreview(for url: URL) async throws -> LinkPreview? {
        // The picture was downloaded together with the metadata, so handing it over takes next to no time.
        try await Self.preview(of: loadPage(at: url), at: url, pictureDeadline: .seconds(5))
    }

    /// The preview of `page`, without a picture when none that can be shown arrives before the deadline.
    static func preview(of page: LinkedPage, at url: URL, pictureDeadline: Duration) async -> LinkPreview {
        let picture = await runBounded(within: pictureDeadline, orElse: nil) {
            await page.pictures.first { _ in true }
        }

        return LinkPreview(
            url: url.absoluteString,
            title: page.title,
            imageData: picture.flatMap(LinkPreviewPicture.scaledDown),
            fetchedAt: Date()
        )
    }

    /// Runs on the main actor because `LPMetadataProvider` only keeps to its timeout when the fetch starts on a thread
    /// with a running run loop. A fetch started elsewhere holds the title back for a minute when a picture never arrives.
    @MainActor
    private func loadPage(at url: URL) async throws -> LinkedPage {
        try await withCheckedThrowingContinuation { continuation in
            let provider = LPMetadataProvider()
            provider.startFetchingMetadata(for: url) { metadata, error in
                continuation.resume(with: Result { try LinkedPage(metadata: metadata, error: error) })
            }
        }
    }
}

/// What a preview takes from a page's metadata, in Sendable form (unlike `LPLinkMetadata` itself).
struct LinkedPage {
    let title: String?
    /// Delivers the bytes of the page's picture once they are loaded, and finishes empty when there are none.
    let pictures: AsyncStream<Data>

    /// Throws `error` only when the page's title is missing too. When a picture takes too long to download, the fetch
    /// times out but still delivers the title along with the error.
    init(metadata: LPLinkMetadata?, error: (any Error)?) throws {
        guard let metadata, error == nil || metadata.title != nil else {
            throw error ?? URLError(.badServerResponse)
        }
        self.title = metadata.title

        let (pictures, continuation) = AsyncStream<Data>.makeStream()
        self.pictures = pictures
        guard let imageProvider = metadata.imageProvider else {
            continuation.finish()
            return
        }
        _ = imageProvider.loadDataRepresentation(for: .image) { data, _ in
            if let data { continuation.yield(data) }
            continuation.finish()
        }
    }
}
