import SwiftUI

/// The Bookmarks window: every enabled account's room bookmarks, with Add Bookmark as a sheet on it.
public struct BookmarksWindow: View {
    public init() {}

    public var body: some View {
        NavigationStack {
            BookmarkListView()
        }
        .frame(minWidth: 400, minHeight: 300)
    }
}
