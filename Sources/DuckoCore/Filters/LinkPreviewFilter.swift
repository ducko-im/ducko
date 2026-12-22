import Logging

private let log = Logger(label: "im.ducko.core.linkpreviewfilter")

/// Fetches the preview of an incoming message's first previewable link, the only one a chat previews. Does not block the filter
/// pipeline — the preview is fetched in the background.
struct LinkPreviewFilter: MessageFilter {
    let priority = 200
    private let previewService: LinkPreviewService

    init(previewService: LinkPreviewService) {
        self.previewService = previewService
    }

    func filter(_ content: MessageContent, direction: FilterDirection, context: FilterContext) async -> MessageContent {
        guard direction == .incoming, context.allowLinkPreviewFetches,
              let url = content.detectedURLs.first(where: \.isPreviewable) else { return content }

        let service = previewService
        Task.detached {
            do {
                _ = try await service.fetchPreview(for: url)
            } catch {
                log.debug("Link preview fetch failed for \(url): \(error)")
            }
        }

        return content
    }
}
