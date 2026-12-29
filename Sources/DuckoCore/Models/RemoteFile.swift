import Foundation

/// A file shared in a chat that is not on this Mac.
public struct RemoteFile: Sendable {
    public enum Source: Sendable, Hashable {
        case web(URL)
        /// A file shared in an encrypted message as an `aesgcm://` link (XEP-0454).
        case encrypted(EncryptedFileLink)
    }

    public let source: Source
    /// The name the file is shown and saved under.
    public let name: String
}

public extension Attachment {
    /// The attachment as a file to fetch, or nil for one on this Mac and for one whose link leads nowhere. Only a message
    /// that came encrypted can share an encrypted file: the same link sent in the clear is inert, since the server could
    /// read its key.
    func remoteFile(isInEncryptedMessage: Bool) -> RemoteFile? {
        if isInEncryptedMessage, let link = EncryptedFileLink(link: url) {
            return RemoteFile(source: .encrypted(link), name: displayFileName)
        }
        return remoteURL.map { RemoteFile(source: .web($0), name: displayFileName) }
    }
}
