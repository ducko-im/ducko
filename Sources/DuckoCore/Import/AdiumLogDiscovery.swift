import Foundation

public struct AdiumServiceAccount: Sendable {
    public let service: String
    public let accountUID: String
    public let directoryURL: URL
    public let contactDirectories: [URL]
    public let fileCount: Int

    /// What the account holds, as in "3 contacts, 12 files".
    public var contentSummary: String {
        "\(contactDirectories.count.counted("contact", "contacts")), \(fileCount.counted("file", "files"))"
    }

    /// What a discovery found across `sources`, as in "2 accounts, 40 log files".
    public static func summary(of sources: [AdiumServiceAccount]) -> String {
        let totalFiles = sources.reduce(0) { $0 + $1.fileCount }
        return "\(sources.count.counted("account", "accounts")), \(totalFiles.counted("log file", "log files"))"
    }
}

/// Scans an Adium logs directory and enumerates available service accounts and log files.
public enum AdiumLogDiscovery {
    /// Default Adium logs path.
    public static let defaultLogsURL = FileManager.default
        .homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Adium 2.0/Users/Default/Logs")

    /// The service and account UID an account's logs folder name (`SERVICE.ACCOUNT_UID`) holds, or nil for any other name.
    static func serviceAccount(fromFolderName name: String) -> (service: String, accountUID: String)? {
        guard let dotIndex = name.firstIndex(of: ".") else { return nil }
        let service = String(name[..<dotIndex])
        let accountUID = String(name[name.index(after: dotIndex)...])
        guard !service.isEmpty, !accountUID.isEmpty else { return nil }
        return (service, accountUID)
    }

    /// Discovers all service accounts under the given Adium logs directory.
    ///
    /// Directory structure: `Logs/SERVICE.ACCOUNT_UID/CONTACT_UID/*.chatlog/*.xml`
    public static func discoverSources(at logsURL: URL) throws -> [AdiumServiceAccount] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: logsURL.path) else {
            return []
        }

        let serviceAccountDirs = try fm.contentsOfDirectory(
            at: logsURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ).filter { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }

        return try serviceAccountDirs.compactMap { serviceAccountURL -> AdiumServiceAccount? in
            guard let (service, accountUID) = serviceAccount(fromFolderName: serviceAccountURL.lastPathComponent) else { return nil }

            let contactDirs = try fm.contentsOfDirectory(
                at: serviceAccountURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ).filter { url in
                (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }

            let fileCount = contactDirs.reduce(0) { total, contactDir in
                total + ((try? logFileURLs(in: contactDir).count) ?? 0)
            }

            return AdiumServiceAccount(
                service: service,
                accountUID: accountUID,
                directoryURL: serviceAccountURL,
                contactDirectories: contactDirs,
                fileCount: fileCount
            )
        }.sorted { $0.service < $1.service || ($0.service == $1.service && $0.accountUID < $1.accountUID) }
    }

    /// Enumerates all log file URLs (XML, HTML, AdiumHTMLLog) within a contact directory.
    public static func logFileURLs(in contactDirectory: URL) throws -> [URL] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: contactDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var urls: [URL] = []
        for case let fileURL as URL in enumerator {
            let ext = fileURL.pathExtension.lowercased()
            if ext == "xml" || ext == "html" || ext == "adiumhtmllog" {
                urls.append(fileURL)
            }
        }
        return urls.sorted { $0.path < $1.path }
    }
}
