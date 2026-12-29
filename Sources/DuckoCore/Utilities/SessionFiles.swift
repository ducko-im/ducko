import Darwin
import Foundation

/// The files Ducko needs only while it runs, such as downloaded pictures and pasted ones not sent yet. They lie in one
/// folder per run, which only the user can read. It goes when Ducko quits, and at a later launch when the run ended
/// without quitting.
public struct SessionFiles: Sendable {
    /// Where the session folders of all runs lie.
    private let root: URL
    /// This run's folder, which is made once a file needs it.
    private let folder: URL

    private static let prefix = "ducko-files-"

    public init(root: URL = FileManager.default.temporaryDirectory) {
        self.root = root
        self.folder = root.appending(path: "\(Self.prefix)\(getpid())-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    /// A new folder within the session folder, so a file in it can have any name.
    public func makeFolder() throws -> URL {
        try FileManager.default.createOwnerOnlyDirectory(at: folder)
        let subfolder = folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createOwnerOnlyDirectory(at: subfolder)
        return subfolder
    }

    /// The file to use in place of `url`, which another app may remove at any time when it lies among the temporary
    /// files: a copy of it in the session folder. Any other file, and one in a session folder already, is used where it
    /// is.
    public func keepingTemporaryFile(_ url: URL) throws -> URL {
        let rootPath = root.resolvingSymlinksInPath().path + "/"
        guard Self.locations(of: url).contains(where: { $0.path.hasPrefix(rootPath) }), !Self.contains(url),
              try url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]).isDirectory != true else { return url }
        let copy = try makeFolder().appending(path: url.lastPathComponent, directoryHint: .notDirectory)
        // Copied from what a link points at, since the link would go on pointing at the temporary file.
        try FileManager.default.copyItem(at: url.resolvingSymlinksInPath(), to: copy)
        return copy
    }

    /// Removes this run's folder.
    public func removeAll() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Removes the session folders in `root` whose process no longer runs.
    public static func sweepAbandoned(in root: URL = FileManager.default.temporaryDirectory) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for name in names {
            guard let pid = processID(ofFolderNamed: name), kill(pid, 0) == -1, errno == ESRCH else { continue }
            try? FileManager.default.removeItem(at: root.appending(path: name, directoryHint: .isDirectory))
        }
    }

    /// Whether `url` lies in the session folder of any run, this one or another.
    public static func contains(_ url: URL) -> Bool {
        locations(of: url).contains { location in
            location.deletingLastPathComponent().pathComponents.contains { processID(ofFolderNamed: $0) != nil }
        }
    }

    /// Where `url` lies, and where the file it points at does when it is a symbolic link.
    private static func locations(of url: URL) -> [URL] {
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
        return [parent.appending(path: url.lastPathComponent, directoryHint: .notDirectory), url.resolvingSymlinksInPath()]
    }

    /// The process a session folder belongs to, or nil for a name that is no session folder's.
    private static func processID(ofFolderNamed name: String) -> pid_t? {
        guard name.hasPrefix(prefix) else { return nil }
        let parts = name.dropFirst(prefix.count).split(separator: "-", maxSplits: 1)
        guard parts.count == 2, let pid = pid_t(parts[0]), pid > 0, UUID(uuidString: String(parts[1])) != nil else { return nil }
        return pid
    }
}
