import AppKit
import DuckoCore
import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoUI

/// The list in a window that is never shown, which gives the table real geometry.
@MainActor
private final class ListHarness {
    let coordinator = TranscriptListCoordinator()
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 400, height: 500),
        styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: true
    )
    let environment = AppEnvironment(store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
    let consent = TranscriptAttachments()
    var restsShortContentAtEnd = true
    var bottomPadding: CGFloat = 0
    var showsJumpToNewest = true
    var context = TranscriptRowContext.history
    private(set) var nearOldestCalls = 0

    init() {
        window.contentView = coordinator.container
    }

    func show(_ rows: [TranscriptRow], scroller: TranscriptScroller) {
        coordinator.update(TranscriptListInputs(
            rows: rows, scroller: scroller, context: context, transcriptAttachments: consent, environment: environment,
            accessibilityIdentifier: "message-list", restsShortContentAtEnd: restsShortContentAtEnd, bottomPadding: bottomPadding, showsJumpToNewest: showsJumpToNewest,
            onNearOldest: { [unowned self] in nearOldestCalls += 1 }
        ))
        window.layoutIfNeeded()
    }

    var scrollView: NSScrollView {
        coordinator.container.subviews.compactMap { $0 as? NSScrollView }[0]
    }

    var table: NSTableView {
        guard let table = scrollView.documentView as? NSTableView else { preconditionFailure("The list's document view is its table") }
        return table
    }

    var showsJumpButton: Bool {
        coordinator.container.subviews.contains { $0 is JumpButtonHost && !$0.isHidden }
    }

    var viewport: CGRect {
        scrollView.contentView.bounds
    }

    var contentHeight: CGFloat {
        table.numberOfRows > 0 ? table.rect(ofRow: table.numberOfRows - 1).maxY : 0
    }

    var distanceFromNewest: CGFloat {
        contentHeight - viewport.maxY
    }

    /// How far the row's top sits below the top of the viewport.
    func offset(ofRow index: Int) -> CGFloat {
        table.rect(ofRow: index).minY - viewport.minY
    }

    /// Stands in for the reader's own scroll.
    func scroll(toY y: CGFloat) {
        scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    func resize(width: CGFloat = 400, height: CGFloat = 500) {
        window.setContentSize(NSSize(width: width, height: height))
        window.layoutIfNeeded()
    }

    var showsScrollBar: Bool {
        scrollView.verticalScroller?.isHidden == false
    }

    var contentFits: Bool {
        contentHeight + bottomPadding <= viewport.height
    }

    /// Whether the rows have the viewport's width and those on screen the heights their content has at it, with a scroll
    /// bar if the rows need one.
    func isSettled(_ scroller: TranscriptScroller) -> Bool {
        let visible = table.rows(in: table.visibleRect)
        return table.bounds.width == viewport.width && scroller.heights.width == viewport.width
            && (showsScrollBar || contentFits)
            && (visible.location ..< visible.location + visible.length).allSatisfy { index in
                guard let cell = cell(ofRow: index) else { return false }
                return table.rect(ofRow: index).height == TranscriptRowMeasurer().height(of: cell.content, width: viewport.width)
            }
    }

    /// The realized cell of a row.
    func cell(ofRow index: Int) -> TranscriptListCell? {
        table.view(atColumn: 0, row: index, makeIfNecessary: false) as? TranscriptListCell
    }
}

@MainActor
struct TranscriptListCoordinatorTests {
    private func rows(_ count: Int) -> [TranscriptRow] {
        (0 ..< count).map { makeTranscriptRow(body: "Message \($0) " + String(repeating: "with some more words ", count: $0 % 7)) }
    }

    /// A row with a photo for each message ID. Its own ID is the first message's.
    private func makeGridRow(ids: [UUID]) -> TranscriptRow {
        let tiles = ids.compactMap { id -> TranscriptRow.ImageGrid.Tile? in
            let image = Attachment(id: UUID(), url: "https://upload.example.com/\(id).png", mimeType: "image/png")
            guard case let .message(message) = makeTranscriptRow(id: id, body: "", attachments: [image]).kind else { return nil }
            return .message(message)
        }
        return TranscriptRow(id: ids[0], kind: .imageGrid(TranscriptRow.ImageGrid(tiles: tiles)))
    }

    /// A harness showing `count` rows, scrolled up so that its scroller holds a reading position.
    private func scrolledUp(_ count: Int = 200) throws -> ScrolledUpList {
        let harness = ListHarness()
        let scroller = TranscriptScroller()
        let rows = rows(count)
        harness.show(rows, scroller: scroller)
        harness.scroll(toY: harness.viewport.minY - 2000)
        guard case let .reading(id, _) = scroller.position else {
            throw ListError.notReading
        }
        return try ScrolledUpList(harness: harness, scroller: scroller, rows: rows, held: #require(rows.firstIndex { $0.id == id }))
    }

    private struct ScrolledUpList {
        let harness: ListHarness
        let scroller: TranscriptScroller
        var rows: [TranscriptRow]
        /// The index of the row the scroller's position names.
        var held: Int
    }

    private enum ListError: Error {
        case notReading
    }

    private final class ChangeAtRest {
        var hasRun = false
    }

    @Test func `at the newest message an append and a growing last row keep the end in view`() {
        let harness = ListHarness()
        let scroller = TranscriptScroller()
        var rows = rows(120)
        harness.show(rows, scroller: scroller)
        // Armed: there is more than fits, and the view is at its end.
        #expect(harness.contentHeight > 2 * harness.viewport.height)
        #expect(abs(harness.distanceFromNewest) < 0.5)
        #expect(scroller.isAtNewest)

        rows.append(makeTranscriptRow(body: "One more"))
        harness.show(rows, scroller: scroller)
        #expect(abs(harness.distanceFromNewest) < 0.5)

        let last = rows[rows.count - 1]
        rows[rows.count - 1] = makeTranscriptRow(id: last.id, body: String(repeating: "This one grew a lot. ", count: 30))
        harness.show(rows, scroller: scroller)
        #expect(abs(harness.distanceFromNewest) < 0.5)
        #expect(scroller.isAtNewest)
    }

    /// With one row or none, the inset that rests the content at the end takes up nearly all of the viewport, which
    /// still has to get shorter.
    @Test(arguments: [120, 1, 0])
    func `at the newest message a viewport that changes height keeps the end in view`(count: Int) {
        let harness = ListHarness()
        let scroller = TranscriptScroller()
        harness.show(rows(count), scroller: scroller)

        for height: CGFloat in [380, 560] {
            harness.resize(height: height)
            #expect(harness.viewport.height == height)
            #expect(abs(harness.distanceFromNewest) < 0.5)
            #expect(scroller.isAtNewest)
        }
    }

    @Test(arguments: [(3, true), (40, false)])
    func `new messages are shown from their line on, or to the newest one when they all fit`(count: Int, fits: Bool) {
        let harness = ListHarness()
        let scroller = TranscriptScroller()
        let seen = (0 ..< 30).map { _ in makeTranscriptRow() }
        let new = (0 ..< count).map { _ in makeTranscriptRow() }
        harness.show(seen + new, scroller: scroller)

        scroller.showNewMessages(from: new[0].id)
        #expect(!scroller.isAtNewest)
        harness.show(seen + [makeTranscriptRow(id: new[0].id, startsNewMessages: true)] + new.dropFirst(), scroller: scroller)

        #expect(scroller.isAtNewest == fits)
        #expect(harness.showsJumpButton == !fits)
        if fits {
            #expect(abs(harness.distanceFromNewest) < 1)
        } else {
            #expect(abs(harness.offset(ofRow: seen.count)) < 1)
        }
    }

    @Test func `the view stays with the line as more new messages arrive, until they were read`() {
        let harness = ListHarness()
        let scroller = TranscriptScroller()
        let seen = (0 ..< 30).map { _ in makeTranscriptRow() }
        var rows = seen + [makeTranscriptRow(startsNewMessages: true)]
        scroller.showNewMessages(from: rows[seen.count].id)
        harness.show(rows, scroller: scroller)
        #expect(scroller.isAtNewest)

        for _ in 0 ..< 40 {
            rows.append(makeTranscriptRow())
            harness.show(rows, scroller: scroller)
        }
        #expect(!scroller.isAtNewest)
        #expect(abs(harness.offset(ofRow: seen.count)) < 1)

        scroller.scrollToNewest()
        rows.append(makeTranscriptRow())
        harness.show(rows, scroller: scroller)
        #expect(scroller.isAtNewest)
    }

    @Test func `the view stays with the line when a narrower window leaves no room for all the new messages`() {
        let harness = ListHarness()
        let scroller = TranscriptScroller()
        let seen = (0 ..< 30).map { _ in makeTranscriptRow() }
        let new = (0 ..< 6).map { makeTranscriptRow(body: String(repeating: "with some more words ", count: 3), startsNewMessages: $0 == 0) }
        scroller.showNewMessages(from: new[0].id)
        harness.show(seen + new, scroller: scroller)
        #expect(scroller.isAtNewest)

        harness.resize(width: 160)

        #expect(!scroller.isAtNewest)
        #expect(abs(harness.offset(ofRow: seen.count)) < 1)
    }

    @Test func `new messages that were read no longer hold the view, and neither do ones the reader scrolled away from`() {
        for reads in [true, false] {
            let harness = ListHarness()
            let scroller = TranscriptScroller()
            var rows = (0 ..< 30).map { _ in makeTranscriptRow() } + [makeTranscriptRow(startsNewMessages: true)]
            scroller.showNewMessages(from: rows[30].id)
            harness.show(rows, scroller: scroller)

            if reads {
                scroller.releaseNewMessages()
            } else {
                harness.scroll(toY: harness.viewport.minY - 200)
                harness.scroll(toY: harness.contentHeight - harness.viewport.height)
            }
            for _ in 0 ..< 40 {
                rows.append(makeTranscriptRow())
                harness.show(rows, scroller: scroller)
            }

            #expect(scroller.isAtNewest)
        }
    }

    @Test func `a cell on screen shows its row's new value`() throws {
        let harness = ListHarness()
        let scroller = TranscriptScroller()
        var rows = rows(10)
        harness.show(rows, scroller: scroller)
        let last = rows.count - 1

        rows[last] = makeTranscriptRow(id: rows[last].id, body: "Corrected")
        harness.show(rows, scroller: scroller)

        #expect(try #require(harness.cell(ofRow: last)).content.row == rows[last])
    }

    @Test func `at a reading position a prepend, a change above, and a width change leave the held row where it is`() throws {
        let list = try scrolledUp()
        let (harness, scroller) = (list.harness, list.scroller)
        var (rows, held) = (list.rows, list.held)
        let offset = harness.offset(ofRow: held)
        #expect(!scroller.isAtNewest)

        let older = self.rows(50)
        rows = older + rows
        held += older.count
        harness.show(rows, scroller: scroller)
        #expect(abs(harness.offset(ofRow: held) - offset) < 0.5)

        let above = held - 3
        rows[above] = makeTranscriptRow(id: rows[above].id, body: String(repeating: "Corrected to something longer. ", count: 20))
        harness.show(rows, scroller: scroller)
        #expect(abs(harness.offset(ofRow: held) - offset) < 0.5)

        harness.resize(width: 320)
        #expect(abs(harness.offset(ofRow: held) - offset) < 0.5)
    }

    /// That the view is not put back after such a scroll matters only during elastic overscroll past either end, which
    /// no test can produce: there the clip view clamps a programmatic scroll.
    @Test func `the reader's own scroll becomes the position when nothing was measured`() {
        let harness = ListHarness()
        let scroller = TranscriptScroller()
        harness.show(rows(10), scroller: scroller)
        // The list's first layout measured only what is on screen. A settle measures the whole reach around it, which
        // with this few rows is all of them, so the scroll below brings no unmeasured row into reach.
        scroller.reset(to: .newest)
        let target = harness.viewport.minY - 37

        harness.scroll(toY: target)

        #expect(harness.viewport.minY == target)
        #expect(!scroller.isAtNewest)
    }

    @Test func `a change waiting for rest runs once a scroll without a gesture has been quiet`() async throws {
        let harness = ListHarness()
        let scroller = TranscriptScroller()
        harness.show(rows(120), scroller: scroller)
        // Armed: the change is handed over right after a scroll, while the list is not at rest. On a machine too busy
        // to get there within the quiet interval, the change runs at once, and the scroll is made again.
        var waiting: ChangeAtRest?
        for _ in 0 ..< 10 where waiting == nil {
            harness.scroll(toY: harness.viewport.minY - 30)
            let change = ChangeAtRest()
            scroller.performWhenAtRest { change.hasRun = true }
            if !change.hasRun {
                waiting = change
            }
        }
        let change = try #require(waiting)

        try await eventually { change.hasRun }
    }

    @Test func `another tab's rows and back restores the position`() throws {
        let list = try scrolledUp()
        let (harness, scroller, rows, held) = (list.harness, list.scroller, list.rows, list.held)
        let offset = harness.offset(ofRow: held)
        let other = TranscriptScroller()

        harness.show(self.rows(80), scroller: other)
        #expect(abs(harness.distanceFromNewest) < 0.5)
        harness.resize(width: 360)
        harness.show(rows, scroller: scroller)

        #expect(abs(harness.offset(ofRow: held) - offset) < 0.5)
        #expect(other.isAtNewest)
        #expect(!scroller.isAtNewest)
    }

    @Test func `content shorter than the viewport rests at the end in a chat and at the top in History`() {
        let harness = ListHarness()
        let rows = rows(3)
        harness.show(rows, scroller: TranscriptScroller())
        // Armed: the rows are shorter than the viewport.
        #expect(harness.contentHeight < harness.viewport.height)
        #expect(abs(harness.distanceFromNewest) < 0.5)

        let history = ListHarness()
        history.restsShortContentAtEnd = false
        history.show(rows, scroller: TranscriptScroller())
        #expect(abs(history.offset(ofRow: 0)) < 0.5)
    }

    @Test func `the newest row keeps its padding from the bottom edge, with more than fits and with less`() {
        for count in [120, 3] {
            let harness = ListHarness()
            harness.bottomPadding = 8
            let scroller = TranscriptScroller()
            var rows = rows(count)
            harness.show(rows, scroller: scroller)
            #expect(abs(harness.distanceFromNewest + 8) < 0.5)
            #expect(scroller.isAtNewest)

            rows.append(makeTranscriptRow(body: "One more"))
            harness.show(rows, scroller: scroller)
            #expect(abs(harness.distanceFromNewest + 8) < 0.5)
        }
    }

    /// With scroll bars set to always show, the bar takes its width from the rows.
    @Test func `an always shown scroll bar is there only while there is more than fits, and the rows fit the width it leaves`() {
        let harness = ListHarness()
        harness.scrollView.scrollerStyle = .legacy
        harness.bottomPadding = 8
        let scroller = TranscriptScroller()
        let rows = rows(12)
        for count in Array(3 ... 12) + (3 ... 11).reversed() {
            harness.show(Array(rows.prefix(count)), scroller: scroller)
            #expect(harness.showsScrollBar != harness.contentFits, "\(count) rows")
            #expect((harness.viewport.width == 400) == harness.contentFits, "\(count) rows")
            #expect(scroller.heights.width == harness.viewport.width, "\(count) rows")
            #expect(abs(harness.distanceFromNewest + 8) < 0.5, "\(count) rows")
        }
    }

    /// A chat's list with scroll bars set to always show, and two rows of photos that just fill it. Photos get shorter with
    /// the width the bar takes, so at some heights they fit beside it and not without it.
    private func photosBesideScrollBar() async throws -> (harness: ListHarness, grids: [TranscriptRow]) {
        let harness = ListHarness()
        harness.context = try await .chat(ChatWindowFixture.make().windowState)
        harness.scrollView.scrollerStyle = .legacy
        harness.bottomPadding = 8
        return (harness, (0 ..< 2).map { _ in makeGridRow(ids: (0 ..< 4).map { _ in UUID() }) })
    }

    @Test func `photos keep heights that fit their width while an always shown scroll bar comes and goes`() async throws {
        let (harness, grids) = try await photosBesideScrollBar()
        let scroller = TranscriptScroller()
        harness.show(grids, scroller: scroller)
        var barsBesideFittingPhotos = 0
        for height in Array(stride(from: 560.0, through: 440, by: -10)) + Array(stride(from: 440.0, through: 560, by: 10)) {
            harness.resize(height: height)

            #expect(harness.isSettled(scroller), "\(height)")
            if harness.showsScrollBar, harness.contentFits { barsBesideFittingPhotos += 1 }
        }
        #expect(barsBesideFittingPhotos > 0)
        #expect(!harness.showsScrollBar)
    }

    @Test func `a scroll bar kept beside photos goes once there is less to show`() async throws {
        let (harness, grids) = try await photosBesideScrollBar()
        harness.resize(height: 495)
        let scroller = TranscriptScroller()
        harness.show(grids, scroller: scroller)
        #expect(harness.showsScrollBar)

        harness.show([grids[0]], scroller: scroller)

        #expect(!harness.showsScrollBar)
        #expect(harness.isSettled(scroller))
    }

    /// Each step's new width makes an always shown scroll bar come or go while the window is still resizing its views.
    @Test(arguments: [true, false], [true, false])
    func `rows fit the width again once a resize that brought or took the scroll bar is over`(
        restsShortContentAtEnd: Bool, waitsForNewMessages: Bool
    ) async throws {
        let harness = ListHarness()
        harness.scrollView.scrollerStyle = .legacy
        harness.restsShortContentAtEnd = restsShortContentAtEnd
        let scroller = TranscriptScroller()
        harness.resize(width: 700, height: 2000)
        harness.show((0 ..< 6).map { makeTranscriptRow(body: "\($0) " + String(repeating: "with some more words ", count: 6)) }, scroller: scroller)
        if waitsForNewMessages { scroller.showNewMessages(from: UUID()) }
        let height = (harness.contentHeight / 10).rounded(.up) * 10 + 10
        for width in [500.0, 700, 500, 700] {
            harness.resize(width: width, height: height)

            try await eventually { harness.isSettled(scroller) }
            #expect(harness.showsScrollBar == (width == 500), "\(width)")
        }
    }

    /// The rows were tall before, so each measuring pass brings only the next of them into reach.
    @Test func `photos fit their width after so many changed rows that measuring them takes another round`() async throws {
        let (harness, grids) = try await photosBesideScrollBar()
        harness.resize(height: 1000)
        let scroller = TranscriptScroller()
        let ids = (0 ..< 16).map { _ in UUID() }
        let long = String(repeating: "Many lines\n", count: 120)
        harness.show(ids.map { makeTranscriptRow(id: $0, body: long) } + [grids[0]], scroller: scroller)
        for id in ids.reversed() {
            scroller.reveal(id)
        }
        scroller.scrollToNewest()

        harness.show(ids.map { makeTranscriptRow(id: $0, body: "Short") } + [grids[0]], scroller: scroller)

        try await eventually { !harness.showsScrollBar && harness.isSettled(scroller) }
    }

    @Test func `older messages are asked for once measuring many changed rows shows that all of them fit`() async throws {
        let harness = ListHarness()
        harness.resize(height: 1000)
        let scroller = TranscriptScroller()
        let ids = (0 ..< 16).map { _ in UUID() }
        harness.show(ids.map { makeTranscriptRow(id: $0, body: String(repeating: "Many lines\n", count: 120)) }, scroller: scroller)
        for id in ids.reversed() {
            scroller.reveal(id)
        }
        scroller.scrollToNewest()
        let calls = harness.nearOldestCalls

        harness.show(ids.map { makeTranscriptRow(id: $0, body: "Short") } + [makeTranscriptRow()], scroller: scroller)

        try await eventually { harness.nearOldestCalls > calls }
        #expect(harness.contentFits)
        #expect(harness.nearOldestCalls == calls + 1)
    }

    @Test func `a scroll before the changed rows are measured leaves the older messages asked for`() async throws {
        let harness = ListHarness()
        harness.resize(height: 1000)
        let scroller = TranscriptScroller()
        let ids = (0 ..< 16).map { _ in UUID() }
        harness.show(ids.map { makeTranscriptRow(id: $0, body: String(repeating: "Many lines\n", count: 120)) }, scroller: scroller)
        for id in ids {
            scroller.reveal(id)
        }
        harness.scroll(toY: 20)
        let calls = harness.nearOldestCalls
        try #require(calls > 0)

        harness.show([makeTranscriptRow()] + ids.map { makeTranscriptRow(id: $0, body: "Short") }, scroller: scroller)
        try #require(harness.nearOldestCalls == calls)
        harness.scroll(toY: harness.viewport.minY + 5)

        try await eventually { harness.nearOldestCalls > calls }
        #expect(harness.nearOldestCalls == calls + 1)
    }

    /// Whether all rows within one viewport of those on screen are measured. A new width has only those on screen measured
    /// at once.
    private func isRestMeasured(_ list: ScrolledUpList) -> Bool {
        let viewport = list.harness.viewport
        let reach = list.harness.table.rows(in: viewport.insetBy(dx: 0, dy: -viewport.height))
        return list.rows[reach.location ..< reach.location + reach.length].allSatisfy { list.scroller.heights.isMeasured($0) }
    }

    @Test func `the row being read stays in place while the rest is measured after a resize, which then ends`() async throws {
        let list = try scrolledUp()
        let harness = list.harness
        harness.resize(width: 320)
        #expect(!isRestMeasured(list))
        let offset = harness.offset(ofRow: list.held)

        try await eventually { isRestMeasured(list) }
        #expect(abs(harness.offset(ofRow: list.held) - offset) < 0.5)
        #expect(!list.scroller.isAtNewest)

        // A settle would turn this back on, so it stays off only when no more of them follow.
        harness.scrollView.autohidesScrollers = false
        try await Task.sleep(for: .seconds(0.35))
        #expect(!harness.scrollView.autohidesScrollers)
    }

    @Test func `the rest is not measured after a resize before the reader's scroll is over`() async throws {
        let list = try scrolledUp()
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: list.harness.scrollView)
        list.harness.resize(width: 320)

        try await Task.sleep(for: .seconds(0.35))
        #expect(!isRestMeasured(list))

        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: list.harness.scrollView)
        try await eventually { isRestMeasured(list) }
    }

    @Test func `a day that shares no row with the one before shows from its top`() {
        let harness = ListHarness()
        harness.restsShortContentAtEnd = false
        let scroller = TranscriptScroller()
        harness.show(rows(150), scroller: scroller)
        harness.scroll(toY: 900)
        #expect(scroller.position != .oldest)

        scroller.reset(to: .oldest)
        harness.show(rows(150), scroller: scroller)

        #expect(abs(harness.offset(ofRow: 0)) < 0.5)
        #expect(!scroller.isAtNewest)
    }

    @Test func `a page is asked for after a row change that leaves a scrolled-up view near the top`() {
        let harness = ListHarness()
        let scroller = TranscriptScroller()
        var rows = rows(120)
        harness.show(rows, scroller: scroller)
        // At the newest message with more than fits, nothing is near, however little there is above.
        #expect(harness.nearOldestCalls == 0)

        harness.scroll(toY: 40)
        #expect(harness.nearOldestCalls == 1)
        // Further scrolling near the top asks no second time while nothing changed.
        harness.scroll(toY: 20)
        harness.scroll(toY: 60)
        #expect(harness.nearOldestCalls == 1)

        // A page of two rows leaves the view within one viewport of the top.
        rows = self.rows(2) + rows
        harness.show(rows, scroller: scroller)
        #expect(harness.nearOldestCalls == 2)
    }

    @Test func `a page is asked for when the content is shorter than the viewport`() {
        let harness = ListHarness()

        harness.show(rows(3), scroller: TranscriptScroller())

        #expect(harness.nearOldestCalls == 1)
    }

    @Test func `a change to the top slot alone asks for no page`() {
        let harness = ListHarness()
        let scroller = TranscriptScroller()
        let messages = rows(120)
        let topSlot = { TranscriptRow(id: TranscriptRow.topSlotID, kind: .topSlot(isLoading: $0)) }
        harness.show([topSlot(false)] + messages, scroller: scroller)
        harness.scroll(toY: 40)
        #expect(harness.nearOldestCalls == 1)

        // What a load that fails does: the spinner comes and goes, and nothing else changes.
        harness.show([topSlot(true)] + messages, scroller: scroller)
        harness.show([topSlot(false)] + messages, scroller: scroller)

        #expect(harness.nearOldestCalls == 1)
    }

    @Test func `a reset to the newest message moves a scrolled-up list there and reports it`() throws {
        let list = try scrolledUp()
        let (harness, scroller) = (list.harness, list.scroller)

        #expect(harness.showsJumpButton)

        scroller.reset(to: .newest)

        #expect(abs(harness.distanceFromNewest) < 0.5)
        #expect(scroller.isAtNewest)
        #expect(scroller.position == .newest)
        #expect(!harness.showsJumpButton)
    }

    @Test func `rows that go away leave the others in place, and the row being read going away keeps the view where it is`() throws {
        let list = try scrolledUp()
        let (harness, scroller) = (list.harness, list.scroller)
        var (rows, held) = (list.rows, list.held)
        let topSlot = TranscriptRow(id: TranscriptRow.topSlotID, kind: .topSlot(isLoading: false))
        harness.show([topSlot] + rows, scroller: scroller)
        let offset = harness.offset(ofRow: held + 1)

        // The top slot goes when history has ended.
        harness.show(rows, scroller: scroller)
        #expect(harness.table.numberOfRows == rows.count)
        #expect(abs(harness.offset(ofRow: held) - offset) < 0.5)

        // The row being read goes: what is on screen then is the place to keep, also through what comes in above.
        rows.remove(at: held)
        harness.show(rows, scroller: scroller)
        let kept = harness.offset(ofRow: held)
        #expect(abs(kept - offset) < 0.5)
        #expect(!scroller.isAtNewest)
        let older = self.rows(20)
        harness.show(older + rows, scroller: scroller)
        #expect(abs(harness.offset(ofRow: held + older.count) - kept) < 0.5)
    }

    @Test func `a list that shows no jump button has none when scrolled up`() {
        let harness = ListHarness()
        harness.showsJumpToNewest = false
        let scroller = TranscriptScroller()
        harness.show(rows(120), scroller: scroller)

        harness.scroll(toY: harness.viewport.minY - 300)

        #expect(!scroller.isAtNewest)
        #expect(!harness.showsJumpButton)
    }

    @Test func `a request for the newest message moves a scrolled-up list there`() throws {
        let list = try scrolledUp()

        list.scroller.scrollToNewest()

        #expect(abs(list.harness.distanceFromNewest) < 0.5)
        #expect(list.scroller.isAtNewest)
    }

    @Test func `revealing a row centers it, and a row the list does not have moves nothing`() throws {
        let list = try scrolledUp()
        let (harness, scroller, rows) = (list.harness, list.scroller, list.rows)
        let before = harness.viewport.minY

        scroller.reveal(UUID())
        #expect(harness.viewport.minY == before)

        scroller.reveal(rows[20].id)
        let frame = harness.table.rect(ofRow: 20)
        #expect(abs(frame.midY - harness.viewport.midY) < 1)
    }

    @Test func `revealing a message drawn as a tile of a grid centers the grid's row`() async throws {
        var rows = rows(200)
        let secondTile = UUID()
        rows[20] = makeGridRow(ids: [rows[20].id, secondTile])
        let harness = ListHarness()
        // Only a chat draws grids.
        harness.context = try await .chat(ChatWindowFixture.make().windowState)
        let scroller = TranscriptScroller()
        harness.show(rows, scroller: scroller)

        scroller.reveal(secondTile)

        let frame = harness.table.rect(ofRow: 20)
        #expect(abs(frame.midY - harness.viewport.midY) < 1)
    }

    @Test func `a reveal that waits for its row moves nothing until the rows that hold it arrive, and then centers it`() throws {
        let list = try scrolledUp()
        let (harness, scroller) = (list.harness, list.scroller)
        let before = harness.viewport.minY
        let arriving = (0 ..< 40).map { _ in makeTranscriptRow() }

        scroller.revealWhenShown(arriving[20].id)
        #expect(harness.viewport.minY == before)

        harness.show(arriving, scroller: scroller)
        let frame = harness.table.rect(ofRow: 20)
        #expect(abs(frame.midY - harness.viewport.midY) < 1)
    }
}
