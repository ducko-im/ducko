import Foundation
import Logging

private let log = Logger(label: "im.ducko.ui.chatwindow")

extension ChatWindowState {
    /// Queues a copy of each file chosen in the file picker. The send error lists the files that could not be copied,
    /// one per line, or says why the picker failed.
    func addPickedFiles(_ result: Result<[URL], any Error>) {
        switch result {
        case let .success(urls):
            var failures: [String] = []
            for url in urls {
                do {
                    try addAttachment(url: Self.temporaryCopy(of: url))
                } catch {
                    // The error's description can name the folder of the copy, which means nothing to the user.
                    let reason = (error as NSError).localizedFailureReason ?? error.localizedDescription
                    failures.append("Could not attach \(url.lastPathComponent): \(reason)")
                    logPickFailure(error)
                }
            }
            if !failures.isEmpty {
                lastSendError = failures.joined(separator: "\n")
            }
        case let .failure(error):
            lastSendError = error.localizedDescription
            logPickFailure(error)
        }
    }

    /// Copies a picked file, so its security scope isn't needed later. The copy keeps the file's own name, in a folder
    /// of its own, because that name is what the recipient is shown.
    private static func temporaryCopy(of url: URL) throws -> URL {
        let isAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if isAccessing { url.stopAccessingSecurityScopedResource() }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let copy = folder.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: url, to: copy)
        return copy
    }

    private func logPickFailure(_ error: any Error) {
        log.warning("A picked file could not be attached")
        log.debug("Attaching the picked file failed with: \(error)")
    }
}
