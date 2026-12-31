import AppKit
import DuckoXMPP
import SwiftUI
import Testing
@testable import DuckoCore
@testable import DuckoUI

@MainActor
struct BookmarkListViewTests {
    /// The list stays in the window behind the notes, so nothing but its state keeps it from showing along with one.
    @Test func `the window shows either its bookmarks or the note that says why there are none`() async throws {
        let fixture = try await ChatWindowFixture.make()
        let environment = fixture.environment
        let bookmark = RoomBookmark(jidString: "room@conference.example.com")
        let window = showInWindow(BookmarkListView().environment(environment))
        let content = try #require(window.contentView)
        let tree = AccessibilityTree(of: window)
        defer { tree.close() }

        for (isConnected, bookmarks) in [(false, []), (true, []), (true, [bookmark]), (true, []), (false, [])] {
            environment.accountService.connectionStates[fixture.accountID] = isConnected
                ? try .connected(#require(FullJID.parse("alice@example.com/mac"))) : .disconnected
            environment.bookmarksService.setBookmarksForTesting(bookmarks, accountID: fixture.accountID)
            window.layoutIfNeeded()
            window.displayIfNeeded()

            let table = try #require(descendants(of: content, as: NSTableView.self).first)
            #expect(tree.holds("bookmarks-offline") == !isConnected)
            #expect(tree.holds("bookmarks-empty-add-button") == (isConnected && bookmarks.isEmpty))
            #expect(table.numberOfRows == bookmarks.count)
            #expect(tree.holds(.outline) == !bookmarks.isEmpty)
        }
    }
}
