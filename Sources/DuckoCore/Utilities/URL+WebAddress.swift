import Foundation

public extension URL {
    /// Whether this is a web address — the only kind of peer-supplied link that may reach an image loader, the browser
    /// or a download.
    var isWebAddress: Bool {
        guard let scheme = scheme?.lowercased() else { return false }
        return scheme == "https" || scheme == "http"
    }

    /// Whether this link may be previewed. An encrypted file's link carries the file's key, so a web address that mentions one
    /// is not previewed either.
    var isPreviewable: Bool {
        isWebAddress && !EncryptedFileLink.isMentioned(in: absoluteString)
    }

    internal var withoutFragment: URL {
        guard fragment() != nil, var components = URLComponents(url: self, resolvingAgainstBaseURL: true) else { return self }
        components.fragment = nil
        return components.url ?? self
    }
}
