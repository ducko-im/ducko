import DuckoTestSupport
import Foundation
import SwiftData
import Testing
@testable import DuckoCore
@testable import DuckoData

extension SwiftDataPersistenceStoreTests {
    struct LinkPreviews {
        @Test
        func `A preview's picture is kept on disk`() async throws {
            try await withTemporaryDirectory { directory in
                let picture = Data((0 ..< 200_000).map { UInt8(truncatingIfNeeded: $0) })
                let preview = LinkPreview(
                    url: "https://example.com/page", title: "Example", imageData: picture, fetchedAt: Date(timeIntervalSince1970: 1_700_000_000)
                )
                let written = try SwiftDataPersistenceStore(modelContainer: ModelContainerFactory.makeContainer(at: directory))
                try await written.upsertLinkPreview(preview)

                let reopened = try SwiftDataPersistenceStore(modelContainer: ModelContainerFactory.makeContainer(at: directory))
                let stored = try await reopened.fetchLinkPreview(for: preview.url)

                #expect(stored == preview)
            }
        }

        @Test
        func `Storing a preview again replaces its picture`() async throws {
            let store = try SwiftDataPersistenceStoreTests().makeStore()
            var preview = LinkPreview(url: "https://example.com/page", title: "Example", imageData: Data([1]), fetchedAt: Date())
            try await store.upsertLinkPreview(preview)

            preview.imageData = Data([2])
            try await store.upsertLinkPreview(preview)

            #expect(try await store.fetchLinkPreview(for: preview.url)?.imageData == Data([2]))
        }

        @Test
        func `A store written before previews held a picture opens and keeps its previews and accounts`() async throws {
            try await withTemporaryDirectory { directory in
                let accountID = UUID()
                let fetchedAt = Date(timeIntervalSince1970: 1_700_000_000)
                do {
                    let container = try ModelContainer(
                        for: Schema([PicturelessSchema.LinkPreviewRecord.self, AccountRecord.self]),
                        configurations: [ModelConfiguration(url: directory.appendingPathComponent("default.store"))]
                    )
                    let context = ModelContext(container)
                    context.insert(PicturelessSchema.LinkPreviewRecord(
                        url: "https://example.com/page", title: "Example", descriptionText: "A page",
                        imageURL: "https://example.com/image.png", siteName: "example.com", fetchedAt: fetchedAt
                    ))
                    context.insert(AccountRecord(id: accountID, jid: "alice@example.com"))
                    try context.save()
                }

                let store = try SwiftDataPersistenceStore(modelContainer: ModelContainerFactory.makeContainer(at: directory))

                let preview = try await store.fetchLinkPreview(for: "https://example.com/page")
                #expect(preview == LinkPreview(url: "https://example.com/page", title: "Example", fetchedAt: fetchedAt))
                #expect(try await store.fetchAccounts().map(\.id) == [accountID])
            }
        }
    }
}

/// The link preview record as it stood before it held the page's picture.
private enum PicturelessSchema {
    @Model
    final class LinkPreviewRecord {
        @Attribute(.unique) var url: String
        var title: String?
        var descriptionText: String?
        var imageURL: String?
        var siteName: String?
        var fetchedAt: Date

        init(url: String, title: String?, descriptionText: String?, imageURL: String?, siteName: String?, fetchedAt: Date) {
            self.url = url
            self.title = title
            self.descriptionText = descriptionText
            self.imageURL = imageURL
            self.siteName = siteName
            self.fetchedAt = fetchedAt
        }
    }
}
