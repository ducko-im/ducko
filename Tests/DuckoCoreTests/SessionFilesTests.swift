import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore

struct SessionFilesTests {
    @Test func `a folder is made on first use, for the user alone, and goes with all others`() throws {
        try withTemporaryDirectory { root in
            let files = SessionFiles(root: root)
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)

            let first = try files.makeFolder()
            let second = try files.makeFolder()

            #expect(first != second)
            #expect(try posixMode(of: first) == 0o700)
            #expect(try posixMode(of: first.deletingLastPathComponent()) == 0o700)
            files.removeAll()
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        }
    }

    @Test func `a sweep removes the folder of an ended process, and no running one's and no other name's`() throws {
        try withTemporaryDirectory { root in
            let ended = Process()
            ended.executableURL = URL(filePath: "/usr/bin/true")
            try ended.run()
            ended.waitUntilExit()
            let running = Process()
            running.executableURL = URL(filePath: "/bin/sleep")
            running.arguments = ["60"]
            try running.run()
            defer { running.terminate() }
            let kept = [
                "ducko-files-\(running.processIdentifier)-\(UUID().uuidString)",
                "ducko-files-\(ended.processIdentifier)",
                "ducko-files-\(ended.processIdentifier)-notes",
                "other-\(ended.processIdentifier)-\(UUID().uuidString)"
            ]
            for name in kept + ["ducko-files-\(ended.processIdentifier)-\(UUID().uuidString)"] {
                try FileManager.default.createDirectory(at: root.appending(path: name), withIntermediateDirectories: false)
            }
            let own = try SessionFiles(root: root).makeFolder().deletingLastPathComponent().lastPathComponent

            SessionFiles.sweepAbandoned(in: root)

            #expect(try Set(FileManager.default.contentsOfDirectory(atPath: root.path)) == Set(kept + [own]))
        }
    }

    @Test func `a file in any session folder is told by where it lies, also through a link`() throws {
        try withTemporaryDirectory { root in
            let file = try SessionFiles(root: root).makeFolder().appending(path: "photo.png")
            try Data("png".utf8).write(to: file)
            let link = root.appending(path: "link.png")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)

            #expect(SessionFiles.contains(file))
            #expect(SessionFiles.contains(link))
            #expect(!SessionFiles.contains(root.appending(path: "photo.png")))
        }
    }

    @Test func `a temporary file is copied, and one elsewhere or in a session folder is used where it is`() throws {
        try withTemporaryDirectory { directory in
            let root = directory.appending(path: "tmp")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            let files = SessionFiles(root: root)
            let temporary = root.appending(path: "Screenshot.png")
            let elsewhere = directory.appending(path: "photo.png")
            let link = root.appending(path: "link.png")
            try Data("shot".utf8).write(to: temporary)
            try Data("photo".utf8).write(to: elsewhere)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: temporary)

            let copy = try files.keepingTemporaryFile(temporary)
            let linkCopy = try files.keepingTemporaryFile(link)
            try FileManager.default.removeItem(at: temporary)

            #expect(copy.lastPathComponent == "Screenshot.png")
            #expect(try Data(contentsOf: copy) == Data("shot".utf8))
            #expect(linkCopy.lastPathComponent == "link.png")
            #expect(try Data(contentsOf: linkCopy) == Data("shot".utf8))
            #expect(try files.keepingTemporaryFile(elsewhere) == elsewhere)
            #expect(try files.keepingTemporaryFile(copy) == copy)
        }
    }
}
