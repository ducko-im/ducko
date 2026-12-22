import DuckoCore
import Foundation

extension LinkPreviewRecord {
    func toDomain() -> LinkPreview {
        LinkPreview(
            url: url,
            title: title,
            imageData: imageData,
            fetchedAt: fetchedAt
        )
    }

    func update(from preview: LinkPreview) {
        title = preview.title
        imageData = preview.imageData
        fetchedAt = preview.fetchedAt
    }
}
