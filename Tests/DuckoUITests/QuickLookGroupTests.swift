import AppKit
import DuckoTestSupport
import QuickLookUI
import SwiftUI
import Testing
@testable import DuckoCore
@testable import DuckoUI

private typealias Tile = TranscriptRow.ImageGrid.Tile

@MainActor @Observable
private final class Tiles {
    var all: [Tile]
    var attachments = TranscriptAttachments()

    init(_ all: [Tile]) {
        self.all = all
    }
}

/// Going through the pictures of a grid in Quick Look, which asks the view of the opened picture for them. The tests share the
/// process's one panel, which never comes on screen.
@MainActor
@Suite(.serialized)
struct QuickLookGroupTests {
    /// Gives each tile the file behind an upload as the transcript does, only while it can stand for what was sent.
    private struct ChangingGrid: View {
        let tiles: Tiles
        let windowState: ChatWindowState

        var body: some View {
            ImageGridRow(grid: TranscriptRow.ImageGrid(tiles: tiles.all.map { tile in
                guard case var .message(row) = tile else { return tile }
                row.sentFiles = row.message.sentFiles(among: tiles.attachments.sentFiles)
                return .message(row)
            }), windowState: windowState)
                .environment(tiles.attachments)
        }
    }

    /// A grid in a room. A received picture waits for the reader's click.
    @MainActor
    private struct ShownGrid {
        let pictures: [UUID]
        let server: ScriptedDownload
        let window: NSWindow
        private let tiles: Tiles

        var attachments: TranscriptAttachments {
            tiles.attachments
        }

        init(_ tiles: [Tile], root: URL, server: ScriptedDownload) async {
            self.pictures = tiles.map(\.attachmentID)
            self.server = server
            self.tiles = Tiles(tiles)
            await Self.noteSentFiles(of: tiles, in: self.tiles.attachments)
            let environment = AppEnvironment(
                store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore(),
                sessionFiles: SessionFiles(root: root), uncachedFileDownload: server.download
            )
            let preferences = PreferencesFixture()
            let windowState = ChatWindowState(
                jidString: "room@conference.example.com", accountID: UUID(), environment: environment,
                reactionSuggestions: ReactionSuggestions(defaults: preferences.defaults)
            )
            self.window = showInWindow(
                ChangingGrid(tiles: self.tiles, windowState: windowState)
                    .frame(width: 400, height: 400).environment(environment)
            )
        }

        func load(_ indices: Int...) async throws {
            for index in indices {
                attachments.request(pictures[index])
            }
            try await eventually { indices.allSatisfy { isLoaded($0) } }
        }

        func isLoaded(_ index: Int) -> Bool {
            if case .loaded = attachments.picture(pictures[index]) { true } else { false }
        }

        private static func noteSentFiles(of tiles: [Tile], in attachments: TranscriptAttachments) async {
            let messages = tiles.compactMap { if case let .message(row) = $0 { row.message } else { nil } }
            await attachments.noteSentFiles(messages.currentSentFiles(), of: messages)
        }

        /// Takes a picture out of the grid, as when its message is retracted.
        func remove(_ index: Int) {
            tiles.all.removeAll { $0.attachmentID == pictures[index] }
        }

        /// Gives the pictures the attachments of another chat, where the reader asked for none of them.
        func handOver() {
            tiles.attachments = TranscriptAttachments()
        }

        /// The view that Quick Look asks for the files once the picture is opened.
        func host(_ index: Int) throws -> QuickLookHostView {
            func hosts(in view: NSView) -> [QuickLookHostView] {
                (view as? QuickLookHostView).map { [$0] } ?? view.subviews.flatMap(hosts)
            }
            return try #require(window.contentView.flatMap { hosts(in: $0).first { $0.id == pictures[index] } })
        }

        /// The pictures that the arrow keys go through from the one at `index`, by their places in the grid.
        func reached(from index: Int) throws -> [Int] {
            try host(index).hosts.compactMap { host in pictures.firstIndex { $0 == host.id } }
        }
    }

    private static func received(_ count: Int) -> [Tile] {
        (0 ..< count).map { index in
            message(with: Attachment(
                id: UUID(), url: "https://upload.example.com/\(index)/photo.png", mimeType: "image/png", fileName: "photo-\(index).png"
            ))
        }
    }

    private static func message(with picture: DuckoCore.Attachment) -> Tile {
        .message(makeMessageRow(ChatMessage(
            id: UUID(), conversationID: UUID(), fromJID: "bob", body: "", timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: picture.sentFile != nil, isDelivered: false, isEdited: false, type: "groupchat", attachments: [picture]
        )))
    }

    private static func pictureFile(in root: URL) throws -> URL {
        let file = root.appending(path: "sent.png")
        try PictureDecoderTests.png(width: 4, height: 3).write(to: file)
        return file
    }

    private static func sent(_ file: URL) throws -> Tile {
        try message(with: .uploaded(
            id: UUID(), url: "https://upload.example.com/sent.png", file: FileTransferService.FileInfo(readingAttributesAt: file)
        ))
    }

    private static func sending(_ file: URL) -> Tile {
        .sendingFile(id: UUID(), TranscriptRow.SendingFile(
            fileName: file.lastPathComponent, fileSize: 100, fileURL: file, mimeType: "image/png", startedAt: Date(), status: nil,
            canStop: true, canRetry: false, canRemove: false
        ))
    }

    private static func server() throws -> ScriptedDownload {
        try ScriptedDownload(.success(Array(PictureDecoderTests.png(width: 4, height: 3))))
    }

    // MARK: - Which pictures the arrow keys reach

    @Test func `the arrow keys pass over a picture the reader has not loaded, until it is`() async throws {
        let server = try Self.server()
        try await withTemporaryDirectory { root in
            let grid = await ShownGrid(Self.received(4), root: root, server: server)
            defer { grid.window.close() }

            try await grid.load(0, 2, 3)
            try await eventually { try grid.reached(from: 2) == [0, 2, 3] }
            #expect(server.requestCount == 3)

            try await grid.load(1)
            try await eventually { try grid.reached(from: 2) == [0, 1, 2, 3] }
        }
    }

    @Test func `a picture that could not be loaded is passed over`() async throws {
        let picture = try Array(PictureDecoderTests.png(width: 4, height: 3))
        let server = ScriptedDownload(.success(Array("<html>Not found</html>".utf8)), .success(picture))
        try await withTemporaryDirectory { root in
            let grid = await ShownGrid(Self.received(3), root: root, server: server)
            defer { grid.window.close() }
            grid.attachments.request(grid.pictures[1])
            try await eventually { if case .failed = grid.attachments.picture(grid.pictures[1]) { true } else { false } }

            try await grid.load(0, 2)

            try await eventually { try grid.reached(from: 0) == [0, 2] }
        }
    }

    @Test func `the arrow keys also reach a picture that is still being sent, and one too large to show`() async throws {
        let server = try ScriptedDownload(.success(Array(PictureDecoderTests.png(width: 20000, height: 5001))))
        try await withTemporaryDirectory { root in
            let grid = try await ShownGrid(Self.received(1) + [Self.sending(Self.pictureFile(in: root))], root: root, server: server)
            defer { grid.window.close() }

            grid.attachments.request(grid.pictures[0])

            // The picture that is asked for the others always counts itself.
            try await eventually { try grid.reached(from: 0) == [0, 1] && grid.reached(from: 1) == [0, 1] }
            #expect(grid.isLoaded(1))
            #expect(!grid.isLoaded(0))
        }
    }

    // MARK: - Getting files ready

    /// Quick Look asks for the files on both sides of the one it shows, so being asked must not write a readable copy.
    @Test func `a picture's file is made ready only once Quick Look comes to it`() async throws {
        try await withPanel(at: 0) { grid, panel, opened in
            let neighbors = [1, 2].map { opened.previewPanel(panel, previewItemAt: $0) as? QuickLookItem }
            #expect(neighbors.map { $0?.previewItemURL } == [nil, nil])
            #expect(neighbors.map { $0?.previewItemTitle } == ["photo-1.png", "photo-2.png"])
            await leaveTimeForUnwantedWork()
            #expect(neighbors.map { $0?.previewItemURL } == [nil, nil])

            panel.currentPreviewItemIndex = 1

            try await eventually { neighbors[0]?.previewItemURL?.lastPathComponent == "photo-1.png" }
            #expect(neighbors[1]?.previewItemURL == nil)
            #expect(grid.server.requestCount == 3)
        }
    }

    /// The panel shows a file as soon as it has the address, before the file could be found to be another one.
    @Test(arguments: [false, true])
    func `an uploaded picture's file is checked before Quick Look gets it`(isEdited: Bool) async throws {
        try await withPanel(at: 0, last: .sent) { grid, panel, _ in
            let file = try #require(grid.attachments.sentFiles[grid.pictures[1]]?.url)
            if isEdited { try Data("edited".utf8).write(to: file) }
            await leaveTimeForUnwantedWork()
            #expect(try grid.host(1).item.previewItemURL == nil)
            #expect(grid.server.requestCount == 1)

            panel.currentPreviewItemIndex = 1

            try await eventually { try grid.host(1).item.previewItemURL != nil }
            let shown = try #require(grid.host(1).item.previewItemURL)
            #expect(isEdited ? SessionFiles.contains(shown) : shown == file)
            #expect(grid.server.requestCount == (isEdited ? 2 : 1))
        }
    }

    /// What the user opened from a file's card lies where it was saved.
    @Test func `a file on its own is not made ready again as the panel opens`() throws {
        let panel = try #require(QLPreviewPanel.shared())
        let view = QuickLookHostView()
        var count = 0
        view.prepare = { count += 1 }
        view.show(URL(filePath: "/report.pdf"), named: "report.pdf", isReachable: false)

        view.beginPreviewPanelControl(panel)
        defer { view.closePanel() }
        #expect(panel.dataSource === view)
        #expect(count == 0)
    }

    /// Quick Look loads a file on a thread of its own, and asks for its address there.
    @Test func `a picture's address can be read off the main thread`() async {
        let item = QuickLookItem()
        item.url = URL(filePath: "/photo.png")

        #expect(await Task.detached { item.previewItemURL }.value == URL(filePath: "/photo.png"))
    }

    // MARK: - The panel

    @Test func `the panel opens at the picture the user opened, and is let go of when that picture goes`() async throws {
        let server = try Self.server()
        try await withTemporaryDirectory { root in
            let grid = await ShownGrid(Self.received(3), root: root, server: server)
            defer { grid.window.close() }
            try await grid.load(0, 1, 2)
            try await eventually { try grid.reached(from: 2) == [0, 1, 2] }
            let opened = try grid.host(2)
            let panel = try #require(QLPreviewPanel.shared())

            opened.beginPreviewPanelControl(panel)
            #expect(panel.dataSource === opened)
            #expect(panel.delegate === opened)
            #expect(panel.currentPreviewItemIndex == 2)

            grid.remove(2)
            try await eventually { panel.dataSource == nil }
            #expect(panel.delegate == nil)
        }
    }

    private enum LastPicture {
        case received
        case sent
    }

    /// Three received pictures, or one with the user's own after it.
    private static func pictures(endingWith last: LastPicture, in root: URL) throws -> [Tile] {
        switch last {
        case .received: received(3)
        case .sent: try received(1) + [sent(pictureFile(in: root))]
        }
    }

    /// The panel as the user opens it from the picture at `opened` and goes on to the one at `shown`.
    private func withPanel(
        openedFrom opened: Int = 0, at shown: Int, last: LastPicture = .received, loading: [Int]? = nil, server: ScriptedDownload? = nil,
        _ body: @MainActor (ShownGrid, QLPreviewPanel, QuickLookHostView) async throws -> Void
    ) async throws {
        let server = try server ?? Self.server()
        try await withTemporaryDirectory { root in
            let grid = try await ShownGrid(Self.pictures(endingWith: last, in: root), root: root, server: server)
            defer { grid.window.close() }
            let loaded = loading ?? Array(grid.pictures.indices)
            for index in loaded {
                try await grid.load(index)
            }
            try await eventually { try grid.reached(from: opened) == loaded }
            let host = try grid.host(opened)
            let panel = try #require(QLPreviewPanel.shared())
            host.beginPreviewPanelControl(panel)
            defer { host.closePanel() }
            panel.currentPreviewItemIndex = try #require(loaded.firstIndex(of: shown))
            try await body(grid, panel, host)
        }
    }

    @Test func `the panel stays at its picture when another one goes from the grid`() async throws {
        try await withPanel(at: 2) { grid, panel, opened in
            grid.remove(1)

            try await eventually { panel.currentPreviewItemIndex == 1 }
            #expect(try grid.reached(from: 0) == [0, 2])
            await leaveTimeForUnwantedWork()
            #expect(panel.dataSource === opened)
        }
    }

    @Test func `the panel stays at its picture when one before it is loaded`() async throws {
        try await withPanel(at: 2, loading: [0, 2]) { grid, panel, _ in
            #expect(panel.currentPreviewItemIndex == 1)

            try await grid.load(1)

            try await eventually { panel.currentPreviewItemIndex == 2 }
            #expect(try grid.reached(from: 0) == [0, 1, 2])
        }
    }

    /// The rows of a closing tab get the next chat's attachments before they go.
    @Test func `the panel stays at its picture when the grid gets another chat's attachments`() async throws {
        try await withPanel(at: 2) { grid, panel, opened in
            grid.handOver()

            // The picture loads into the new attachments only once the views have them.
            try await grid.load(0)
            #expect(opened.numberOfPreviewItems(in: panel) == 3)
            #expect(panel.currentPreviewItemIndex == 2)
        }
    }

    /// A contact's pictures load by themselves, until the contact is removed. One can still fail to open after that.
    @Test func `the arrow keys pass over a picture that failed, also when the chat wouldn't load it any more`() async throws {
        try await withPanel(at: 2) { grid, _, _ in
            grid.handOver()

            grid.attachments.failPicture(grid.pictures[1], PictureStore.PictureError.notAPicture)

            try await eventually { try grid.reached(from: 0) == [0, 2] }
        }
    }

    /// The panel passes by the first file as it takes over the files anew, and a file made ready is a readable copy.
    @Test func `no picture is made ready that the panel only passes by`() async throws {
        try await withPanel(openedFrom: 2, at: 2) { grid, panel, opened in
            grid.remove(1)

            try await eventually { panel.currentPreviewItemIndex == 1 && opened.item.previewItemURL != nil }
            await leaveTimeForUnwantedWork()
            #expect(try grid.host(0).item.previewItemURL == nil)
        }
    }

    @Test(arguments: [0, 1])
    func `the panel stays at an uploaded picture that was edited, and gets what was sent`(opened: Int) async throws {
        try await withPanel(openedFrom: opened, at: 1, last: .sent) { grid, panel, _ in
            let uploaded = try grid.host(1)
            try await eventually { uploaded.item.previewItemURL?.lastPathComponent == "sent.png" }
            let (item, file) = try (uploaded.item, #require(uploaded.item.previewItemURL))
            panel.currentPreviewItemIndex = 0
            try Data("edited".utf8).write(to: file)

            panel.currentPreviewItemIndex = 1

            try await eventually { uploaded.item.previewItemURL.map(SessionFiles.contains) == true && grid.isLoaded(1) }
            await leaveTimeForUnwantedWork()
            // The panel would go on showing the edited file as the same item.
            #expect(uploaded.item !== item)
            #expect((panel.dataSource as? QuickLookHostView)?.previewPanel(panel, previewItemAt: 1) as? QuickLookItem === uploaded.item)
            #expect(panel.currentPreviewItemIndex == 1)
            #expect(try grid.reached(from: 0) == [0, 1])
        }
    }

    @Test func `the panel leaves an uploaded picture that was edited and can't be downloaded`() async throws {
        let server = try ScriptedDownload(.success(Array(PictureDecoderTests.png(width: 4, height: 3))), .failure(.fileTooLarge))
        try await withPanel(at: 1, last: .sent, server: server) { grid, panel, opened in
            let file = try #require(grid.attachments.sentFiles[grid.pictures[1]]?.url)
            try await eventually { try grid.host(1).item.previewItemURL == file }
            panel.currentPreviewItemIndex = 0
            try Data("edited".utf8).write(to: file)

            panel.currentPreviewItemIndex = 1

            try await eventually { opened.numberOfPreviewItems(in: panel) == 1 }
            #expect(try grid.reached(from: 0) == [0])
            #expect(panel.currentPreviewItemIndex == 0)
            #expect(panel.dataSource === opened)
        }
    }

    /// The views of a group's pictures, off screen.
    private static func views(of group: QuickLookGroup) -> [QuickLookHostView] {
        group.ids.map { id in
            let view = QuickLookHostView()
            view.join(group, as: id)
            view.show(URL(filePath: "/photo.png"), named: "photo.png", isReachable: true)
            return view
        }
    }

    /// The panel asks for the files at any time, and would go to another one while the views of a closing chat go one by one.
    @Test func `the panel keeps its files until this view takes them over anew`() throws {
        let panel = try #require(QLPreviewPanel.shared())
        let group = QuickLookGroup(ids: [UUID(), UUID()], hosts: QuickLookHosts())
        let views = Self.views(of: group)
        views[1].beginPreviewPanelControl(panel)
        defer { views[1].closePanel() }
        #expect(panel.currentPreviewItemIndex == 1)

        let unreachable = QuickLookHostView()
        group.hosts[group.ids[0]] = unreachable

        #expect(views[1].hosts == [views[1]])
        #expect(views[1].numberOfPreviewItems(in: panel) == 2)
        #expect(views[1].previewPanel(panel, previewItemAt: 1) as? QuickLookItem === views[1].item)
    }

    /// With the panel still open, the arrow keys would lead away from the picture that is gone, and back to it.
    @Test func `the panel closes in the same moment as the picture it shows goes`() throws {
        let panel = try #require(QLPreviewPanel.shared())
        let group = QuickLookGroup(ids: [UUID(), UUID()], hosts: QuickLookHosts())
        let views = Self.views(of: group)
        views[0].beginPreviewPanelControl(panel)
        defer { views[0].closePanel() }
        panel.currentPreviewItemIndex = 1

        views[0].join(QuickLookGroup(ids: [group.ids[0]], hosts: group.hosts), as: group.ids[0])

        #expect(panel.dataSource == nil)
    }

    @Test func `the panel closes when the picture it shows goes from the grid`() async throws {
        try await withPanel(at: 2) { grid, panel, _ in
            grid.remove(2)

            try await eventually { panel.dataSource == nil }
        }
    }

    @Test func `the panel closes with the window of the pictures`() async throws {
        try await withPanel(at: 2) { grid, panel, _ in
            grid.window.close()

            #expect(panel.dataSource == nil)
        }
    }

    /// A row's cell waits outside the window for another row, with its views as they were.
    @Test func `the panel closes once the pictures are out of the window, though their views remain`() async throws {
        try await withPanel(at: 2) { grid, panel, opened in
            let views = try #require(grid.window.contentView)
            grid.window.contentView = nil
            grid.window.contentView = views
            await leaveTimeForUnwantedWork()
            #expect(panel.dataSource === opened)

            grid.window.contentView = nil

            try await eventually { panel.dataSource == nil }
        }
    }

    /// With the wish left, the file could open again by itself. Another view can have taken over the panel by then, and keeps it.
    @Test func `the wish to see a file goes with the panel, and only with the view that had it`() async throws {
        let panel = try #require(QLPreviewPanel.shared())
        let (first, second) = (QuickLookHostView(), QuickLookHostView())
        var closed: [String] = []
        first.onPanelClosed = { closed.append("first") }
        second.onPanelClosed = { closed.append("second") }
        first.beginPreviewPanelControl(panel)
        first.closePanel()
        // SwiftUI can be updating the view as it closes the panel.
        #expect(closed.isEmpty)
        second.beginPreviewPanelControl(panel)

        // Quick Look can say so after another view took over.
        first.endPreviewPanelControl(panel)
        first.closePanel()
        await leaveTimeForUnwantedWork()
        #expect(closed == ["first"])
        #expect(panel.dataSource === second)

        second.endPreviewPanelControl(panel)
        #expect(closed == ["first", "second"])
        #expect(panel.dataSource == nil)
    }

    /// The view is updated for as long as the panel is open, and the user may have gone on to another picture meanwhile.
    @Test func `one click takes the keyboard once`() {
        let view = QuickLookHostView()
        let window = showInWindow(Color.clear)
        defer { window.close() }
        window.contentView?.addSubview(view)
        let (first, second) = (UUID(), UUID())

        view.follow(first)
        #expect(window.firstResponder === view)

        window.makeFirstResponder(nil)
        view.follow(first)
        #expect(window.firstResponder !== view)

        view.follow(second)
        #expect(window.firstResponder === view)
    }
}
