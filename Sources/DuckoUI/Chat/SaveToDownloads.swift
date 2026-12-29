import DuckoCore
import Foundation
import Logging

private let log = Logger(label: "im.ducko.ui.attachments")

extension ChatMessage {
    /// Those of `files` that belong to this message's attachments, by attachment id.
    func sentFiles(among files: [UUID: SentFile]) -> [UUID: SentFile] {
        guard !files.isEmpty else { return [:] }
        return Dictionary(attachments.compactMap { attachment in
            files[attachment.id].map { (attachment.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Whether Reveal in Finder has a file of this message to show.
    func hasLocalFile(among sentFiles: [UUID: SentFile]) -> Bool {
        attachments.contains { $0.localFileURL != nil || sentFiles[$0.id] != nil }
    }

    /// The message's attachments that Save to Downloads fetches: those shared as links, without a file on this Mac.
    func downloadableAttachments(besides sentFiles: [UUID: SentFile]) -> [(attachment: Attachment, file: RemoteFile)] {
        attachments.compactMap { attachment in
            guard sentFiles[attachment.id] == nil else { return nil }
            return attachment.remoteFile(isInEncryptedMessage: isEncrypted).map { (attachment, $0) }
        }
    }

    /// Saves the message's shared files to the downloads folder. A file that fails does not stop the others. Returns why,
    /// with a line for each file that failed, or nil.
    @MainActor
    func saveSharedFiles(besides sentFiles: [UUID: SentFile], with service: FileTransferService) async -> String? {
        var failures: [String] = []
        for (attachment, file) in downloadableAttachments(besides: sentFiles) {
            do {
                let saved = try await service.saveToDownloads(file, isPicture: attachment.isImage)
                // Has the Downloads stack in the Dock bounce, as it does for a browser's download. Undocumented.
                DistributedNotificationCenter.default().post(name: Notification.Name("com.apple.DownloadFileFinished"), object: saved.path)
            } catch {
                failures.append("\(attachment.displayFileName): \(error.localizedDescription)")
                log.warning("A shared file could not be saved")
                log.debug("Saving a shared file failed with: \(error)")
            }
        }
        return failures.isEmpty ? nil : failures.joined(separator: "\n")
    }
}
