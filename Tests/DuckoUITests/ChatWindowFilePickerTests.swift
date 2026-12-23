import Foundation
import Testing
@testable import DuckoUI

/// What the chat's file picker adds to the pending attachments.
@MainActor
struct ChatWindowFilePickerTests {
    @Test func `picked files that cannot be copied show as a send error with a line for each, and the others are queued`() async throws {
        let fixture = try await ChatWindowFixture.make()
        let windowState = fixture.windowState
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try Data("picked".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        // The system's description of this failure names the folder of the copy, a UUID the user knows nothing of.
        let unreadable = file.appendingPathExtension("unreadable")
        try Data("secret".utf8).write(to: unreadable)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable.path)
        defer { try? FileManager.default.removeItem(at: unreadable) }

        let missing = file.appendingPathExtension("missing")
        windowState.addPickedFiles(.success([missing, file, unreadable]))

        let lines = try #require(windowState.lastSendError).split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines.first?.hasPrefix("Could not attach \(missing.lastPathComponent): ") == true)
        let reason = try #require((CocoaError(.fileReadNoPermission) as NSError).localizedFailureReason)
        #expect(lines.last.map(String.init) == "Could not attach \(unreadable.lastPathComponent): \(reason)")
        #expect(windowState.pendingAttachments.map(\.fileName) == [file.lastPathComponent])
        let copy = try #require(windowState.pendingAttachments.first).url
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        #expect(copy != file)
        #expect(try Data(contentsOf: copy) == Data("picked".utf8))
    }

    @Test func `a file picker that failed shows as a send error`() async throws {
        let fixture = try await ChatWindowFixture.make()
        let failure = CocoaError(.fileReadNoPermission)

        fixture.windowState.addPickedFiles(.failure(failure))

        #expect(fixture.windowState.lastSendError == failure.localizedDescription)
        #expect(fixture.windowState.pendingAttachments.isEmpty)
    }
}
