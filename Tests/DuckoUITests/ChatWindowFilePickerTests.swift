import DuckoCore
import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoUI

/// What the chat's file picker adds to the pending attachments.
@MainActor
struct ChatWindowFilePickerTests {
    @Test func `picked files that cannot be read show as a send error with a line for each, and the others are queued where they are`() async throws {
        try await withTemporaryDirectory { directory in
            let fixture = try await ChatWindowFixture.make(sessionFiles: SessionFiles(root: directory.appending(path: "tmp")))
            let windowState = fixture.windowState
            let file = directory.appendingPathComponent("picked.txt")
            try Data("picked".utf8).write(to: file)
            let unreadable = directory.appendingPathComponent("unreadable.txt")
            try Data("secret".utf8).write(to: unreadable)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable.path)
            let missing = directory.appendingPathComponent("missing.txt")

            windowState.addPickedFiles(.success([missing, file, unreadable]))

            let lines = try #require(windowState.lastSendError).split(separator: "\n")
            #expect(lines.count == 2)
            #expect(lines.first?.hasPrefix("Could not attach missing.txt: ") == true)
            let reason = try #require((CocoaError(.fileReadNoPermission) as NSError).localizedFailureReason)
            #expect(lines.last.map(String.init) == "Could not attach unreadable.txt: \(reason)")
            #expect(windowState.pendingAttachments.map(\.url) == [file])
        }
    }

    @Test func `a file picked from a temporary folder is queued as a copy`() async throws {
        try await withTemporaryDirectory { directory in
            let fixture = try await ChatWindowFixture.make(sessionFiles: SessionFiles(root: directory))
            let file = directory.appending(path: "picked.txt")
            try Data("picked".utf8).write(to: file)

            fixture.windowState.addPickedFiles(.success([file]))

            let queued = try #require(fixture.windowState.pendingAttachments.first?.url)
            #expect(queued != file && SessionFiles.contains(queued))
            #expect(try Data(contentsOf: queued) == Data("picked".utf8))
        }
    }

    @Test func `a file picker that failed shows as a send error`() async throws {
        let fixture = try await ChatWindowFixture.make()
        let failure = CocoaError(.fileReadNoPermission)

        fixture.windowState.addPickedFiles(.failure(failure))

        #expect(fixture.windowState.lastSendError == failure.localizedDescription)
        #expect(fixture.windowState.pendingAttachments.isEmpty)
    }
}
