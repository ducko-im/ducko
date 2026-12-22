import DuckoTestSupport
import Foundation
import LinkPresentation
import Testing
import UniformTypeIdentifiers
@testable import DuckoApp

struct LPLinkPreviewFetcherTests {
    /// What becomes of the picture a page names.
    enum Picture: CaseIterable {
        case readable, unreadable, neverArriving
    }

    private func imageProvider(data: Data?) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(for: .png, visibility: .all) { completion in
            completion(data, data == nil ? URLError(.cannotDecodeContentData) : nil)
            return nil
        }
        return provider
    }

    private func imageProvider(for picture: Picture) -> NSItemProvider {
        switch picture {
        case .readable:
            return imageProvider(data: Data(
                base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
            ))
        case .unreadable:
            return imageProvider(data: Data([1, 2, 3]))
        case .neverArriving:
            let provider = NSItemProvider()
            provider.registerDataRepresentation(for: .png, visibility: .all) { _ in nil }
            return provider
        }
    }

    private func pictures(of page: LinkedPage) async -> [Data] {
        await page.pictures.reduce(into: []) { $0.append($1) }
    }

    @Test
    func `A page's title and picture are taken from its metadata`() async throws {
        let metadata = LPLinkMetadata()
        metadata.title = "Example"
        metadata.imageProvider = imageProvider(data: Data([1, 2, 3]))

        let page = try LinkedPage(metadata: metadata, error: nil)

        #expect(page.title == "Example")
        #expect(await pictures(of: page) == [Data([1, 2, 3])])
    }

    @Test
    func `A page without a picture does not fall back to its icon`() async throws {
        let metadata = LPLinkMetadata()
        metadata.title = "Example"
        metadata.iconProvider = imageProvider(data: Data([1, 2, 3]))

        let page = try LinkedPage(metadata: metadata, error: nil)

        #expect(await pictures(of: page).isEmpty)
    }

    @Test
    func `A picture that fails to load leaves the title`() async throws {
        let metadata = LPLinkMetadata()
        metadata.title = "Example"
        metadata.imageProvider = imageProvider(data: nil)

        let page = try LinkedPage(metadata: metadata, error: nil)

        #expect(page.title == "Example")
        #expect(await pictures(of: page).isEmpty)
    }

    @Test(arguments: Picture.allCases)
    func `A preview has the page's title, and its picture only when that arrives in time and can be read`(picture: Picture) async throws {
        let metadata = LPLinkMetadata()
        metadata.title = "Example"
        metadata.imageProvider = imageProvider(for: picture)
        let page = try LinkedPage(metadata: metadata, error: nil)
        let url = try #require(URL(string: "https://example.com/page"))
        let deadline: Duration = picture == .neverArriving ? .milliseconds(50) : arrivalTimeout

        let loading = Task { await LPLinkPreviewFetcher.preview(of: page, at: url, pictureDeadline: deadline) }

        let preview = try #require(await boundedResult(of: loading, timeout: arrivalTimeout)).get()
        #expect(preview.title == "Example")
        #expect((preview.imageData != nil) == (picture == .readable))
    }

    @Test
    func `A fetch that timed out on the picture keeps the title`() async throws {
        let metadata = LPLinkMetadata()
        metadata.title = "Example"

        let page = try LinkedPage(metadata: metadata, error: LPError(.metadataFetchTimedOut))

        #expect(page.title == "Example")
        #expect(await pictures(of: page).isEmpty)
    }

    @Test(arguments: [true, false])
    func `A fetch that failed without a title throws its error`(hasMetadata: Bool) {
        let error = #expect(throws: LPError.self) {
            try LinkedPage(metadata: hasMetadata ? LPLinkMetadata() : nil, error: LPError(.metadataFetchTimedOut))
        }
        #expect(error?.code == .metadataFetchTimedOut)
    }
}
