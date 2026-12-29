import DuckoCore
import Foundation
import Logging

private let log = Logger(label: "im.ducko.ui.chatwindow")

/// What a paste or a drop into the chat adds to the pending attachments.
extension ChatWindowState {
    /// Queues each file where it is, except one another app may remove at any time, of which a copy is queued. The copy is
    /// made at once, while the other app still keeps the file. Files another app promises and an image's data are written
    /// to files of their own first. The send error lists what could not be attached.
    func addPastedContent(_ attachment: ComposerPasteboard.Attachment) {
        switch attachment {
        case let .files(urls):
            addFiles(urls.map { ($0.lastPathComponent, .success($0)) })
        case let .promises(receivers):
            do {
                try PromisedFileReceipt.receive(receivers, into: environment.sessionFiles.makeFolder()) { [weak self] in self?.addFiles($0) }
            } catch {
                // The error's own words name a folder that means nothing to the user.
                lastSendError = "The dragged files could not be saved for sending"
                logAttachFailure(error)
            }
        case let .image(data, name):
            let sessionFiles = environment.sessionFiles
            Task {
                do {
                    let url = try await Task.detached {
                        try ComposerPasteboard.writeImage(data, named: name, in: sessionFiles)
                    }.value
                    addAttachment(url: url)
                } catch {
                    reportImageFailure(error)
                }
            }
        case .unreadableImage:
            reportImageFailure(ComposerPasteboard.ImageError.unreadable)
        }
    }

    /// Queues each file, or the copy of one another app may remove at any time. The send error lists those that failed, one
    /// per line.
    func addFiles(_ files: [(name: String?, outcome: Result<URL, any Error>)]) {
        var failures: [String] = []
        for (name, outcome) in files {
            do {
                try addAttachment(url: environment.sessionFiles.keepingTemporaryFile(outcome.get()))
            } catch {
                failures.append(attachFailureText(fileName: name, error))
                logAttachFailure(error)
            }
        }
        if !failures.isEmpty {
            lastSendError = failures.joined(separator: "\n")
        }
    }

    private func reportImageFailure(_ error: any Error) {
        lastSendError = error.localizedDescription
        logAttachFailure(error)
    }

    func logAttachFailure(_ error: any Error) {
        log.warning("A file or an image could not be attached")
        log.debug("Attaching a file or an image failed with: \(error)")
    }
}

/// The send error's line for a file that could not be attached.
private func attachFailureText(fileName: String?, _ error: any Error) -> String {
    "Could not attach \(fileName ?? "a file"): \(error.shownReason)"
}
