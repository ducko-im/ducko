import Foundation
import Logging

private let log = Logger(label: "im.ducko.ui.chatwindow")

/// What a paste or a drop into the chat's text adds to the pending attachments.
extension ChatWindowState {
    /// Queues each file where it is, without a copy, as a drop elsewhere in the chat does. A pasted image is saved to a
    /// file of its own first. An image that cannot be read or saved shows as a send error.
    func addPastedContent(_ attachment: ComposerPasteboard.Attachment) {
        switch attachment {
        case let .files(urls):
            for url in urls {
                addAttachment(url: url)
            }
        case let .image(data):
            Task {
                do {
                    let url = try await Task.detached { try ComposerPasteboard.writeImage(data) }.value
                    addAttachment(url: url)
                } catch {
                    reportPasteFailure(error)
                }
            }
        case .unreadableImage:
            reportPasteFailure(ComposerPasteboard.ImageError.unreadable)
        }
    }

    private func reportPasteFailure(_ error: any Error) {
        lastSendError = error.localizedDescription
        log.warning("A pasted image could not be attached")
        log.debug("Attaching the pasted image failed with: \(error)")
    }
}
