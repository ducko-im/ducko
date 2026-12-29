import Foundation

extension ChatWindowState {
    /// Queues each file chosen in the file picker as a dropped one is. The send error lists the files that can't be read,
    /// one per line, or says why the picker failed.
    func addPickedFiles(_ result: Result<[URL], any Error>) {
        switch result {
        case let .success(urls):
            addFiles(urls.map { url in
                (url.lastPathComponent, Result {
                    try FileHandle(forReadingFrom: url).close()
                    return url
                })
            })
        case let .failure(error):
            lastSendError = error.localizedDescription
            logAttachFailure(error)
        }
    }
}
