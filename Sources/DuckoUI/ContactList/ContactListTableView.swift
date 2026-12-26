import AppKit
import DuckoCore
import QuartzCore
import SwiftUI

/// The inputs the SwiftUI `ContactListTableView` pushes into its coordinator on
/// each `updateNSView`, bundled into one value so the push is a single
/// assignment rather than a property-by-property triple-touch (declare, assign,
/// read). `@MainActor` because the ref/closure inputs never leave the main
/// actor.
@MainActor
struct ContactListTableInputs {
    var environment: AppEnvironment?
    var openChat = OpenChatAction { _, _ in }
    var openWindow: OpenWindowAction?
    var transcriptScope: TranscriptScope?
    var presentRowAction: (ContactListRowAction) -> Void = { _ in }
    var requestRemoval: (Contact) -> Void = { _ in }
    var requestBlock: (Contact) -> Void = { _ in }
    var unblock: (Contact) -> Void = { _ in }
    var requestRoomRemoval: (Conversation) -> Void = { _ in }
    var runRoomAction: RoomActionRunner = { _, _, _ in }
    var regroup: (Contact, RosterGroupChange) -> Void = { _, _ in }
    var openNewGroup: (NewGroupRef) -> Void = { _ in }
    var onSelectionChange: (ContactListRow?) -> Void = { _ in }
    var selectedRowID: String?
    var preferences: ContactListPreferences?
    var incomingRows: [ContactListRow] = []
    var chromeHeight: CGFloat = 0
    var autoSizeVertical = true
    var autoSizeHorizontal = true
    var maxWidthPreference = ContactListSizingDefaults.defaultMaxWidth
    var isCompact = false
    var reducesMotion = false
    var connectivity = ContactListConnectivity.offline
}

/// AppKit contact list: a view-based `NSTableView` whose cells host the
/// SwiftUI rows, owning both the animated row diff and a top-left-anchored
/// `NSWindow` frame resize so the two co-animate in one transaction.
@MainActor
struct ContactListTableView: NSViewRepresentable {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.openChat) private var openChat
    @Environment(\.openWindow) private var openWindow
    @Environment(TranscriptScope.self) private var transcriptScope

    let rows: [ContactListRow]
    let preferences: ContactListPreferences
    let chromeHeight: CGFloat
    let autoSizeVertical: Bool
    let autoSizeHorizontal: Bool
    let maxWidthPreference: Double
    let isCompact: Bool
    let reducesMotion: Bool
    let connectivity: ContactListConnectivity
    let presentRowAction: (ContactListRowAction) -> Void
    let requestRemoval: (Contact) -> Void
    let requestBlock: (Contact) -> Void
    let unblock: (Contact) -> Void
    let requestRoomRemoval: (Conversation) -> Void
    let runRoomAction: RoomActionRunner
    let regroup: (Contact, RosterGroupChange) -> Void
    let openNewGroup: (NewGroupRef) -> Void
    let onSelectionChange: (ContactListRow?) -> Void
    /// The selected row's ID as the window state holds it.
    let selectedRowID: String?

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.makeContainer()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.inputs = ContactListTableInputs(
            environment: environment,
            openChat: openChat,
            openWindow: openWindow,
            transcriptScope: transcriptScope,
            presentRowAction: presentRowAction,
            requestRemoval: requestRemoval,
            requestBlock: requestBlock,
            unblock: unblock,
            requestRoomRemoval: requestRoomRemoval,
            runRoomAction: runRoomAction,
            regroup: regroup,
            openNewGroup: openNewGroup,
            onSelectionChange: onSelectionChange,
            selectedRowID: selectedRowID,
            preferences: preferences,
            incomingRows: rows,
            chromeHeight: chromeHeight,
            autoSizeVertical: autoSizeVertical,
            autoSizeHorizontal: autoSizeHorizontal,
            maxWidthPreference: maxWidthPreference,
            isCompact: isCompact,
            reducesMotion: reducesMotion,
            connectivity: connectivity
        )
        coordinator.reconcile()
    }

    /// Owns the table, the row diff, selection-to-open routing, name/height
    /// measurement, and the co-animated window-frame resize. Subclasses
    /// `NSObject` solely to adopt the AppKit table/menu delegate protocols.
    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        fileprivate var inputs = ContactListTableInputs()

        private var rows: [ContactListRow] = []
        private var rowHeights: [CGFloat] = []
        private var lastReportedRowID: String?
        private var lastAppliedKey: ContactListResize.LayoutKey?
        private var pendingInitialApply = true
        /// The least width the rows lay out at. It is `ContactListSizing.resizeRowWidth` while an animated resize is in
        /// flight and zero otherwise, so at rest the rows take the cell's width, and a later change to that width, such
        /// as a scroller appearing, needs no update here.
        private var layoutWidth: CGFloat = 0
        /// Counts the layout passes, so the completion of an animated resize that a later pass replaced ends nothing.
        private var resizeGeneration = 0
        private let measurement = ContactListMeasurement()
        private let resizeGate = ContactListResizeGate()
        private var didInstallGate = false

        isolated deinit {
            // Restore SwiftUI's original window delegate if we proxied it.
            if didInstallGate, let window = tableView?.window, window.delegate === resizeGate {
                window.delegate = resizeGate.downstream
            }
        }

        private weak var container: NSView?
        private weak var scrollView: NSScrollView?
        private weak var tableView: ContactListTableControl?

        private static let cellIdentifier = NSUserInterfaceItemIdentifier("contact-cell")
        private static let rowViewIdentifier = NSUserInterfaceItemIdentifier("contact-row-view")
        /// What a drag of a pinned row carries: the id of the conversation that holds the pin.
        private static let pinnedRowType = NSPasteboard.PasteboardType("im.ducko.contact-list.pinned-row")
        /// What a drag of a contact row in a group's section carries: a marker alone. The dragged contact stays in
        /// `draggedContact`.
        private static let contactRowType = NSPasteboard.PasteboardType("im.ducko.contact-list.contact-row")
        /// The contact being dragged from a group's section, as the row showed them, and that group.
        private var draggedContact: (contact: Contact, sourceGroup: String)?

        // MARK: - View construction

        func makeContainer() -> NSView {
            let table = ContactListTableControl()
            table.headerView = nil
            table.style = .plain
            table.backgroundColor = .clear
            table.selectionHighlightStyle = .regular
            table.allowsEmptySelection = true
            table.allowsMultipleSelection = false
            table.intercellSpacing = NSSize(width: 0, height: 0)
            table.usesAutomaticRowHeights = false
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("contact"))
            column.resizingMask = .autoresizingMask
            table.addTableColumn(column)
            table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            table.dataSource = self
            table.delegate = self
            table.onOpenRow = { [weak self] in self?.openRow($0) }
            table.onReturn = { [weak self] in self?.openSelectedRow() }
            // Setting the table's own menu (populated per-row by the delegate)
            // lets NSTableView's default contextual-menu path draw the native
            // rounded emphasis on the clicked row.
            let contextMenu = NSMenu()
            contextMenu.delegate = self
            table.menu = contextMenu
            // Pinned rows reorder by dragging them within the Pinned section, and a contact row dropped on another
            // group's section moves to that group, or with Option joins it.
            table.registerForDraggedTypes([Self.pinnedRowType, Self.contactRowType])
            table.setDraggingSourceOperationMask([.move, .copy], forLocal: true)

            let scrollView = NSScrollView()
            scrollView.documentView = table
            scrollView.hasVerticalScroller = false
            scrollView.hasHorizontalScroller = false
            scrollView.autohidesScrollers = true
            scrollView.drawsBackground = false
            scrollView.automaticallyAdjustsContentInsets = false

            let container = NSView()
            container.addSubview(scrollView)
            scrollView.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                scrollView.topAnchor.constraint(equalTo: container.topAnchor),
                scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
            // The `contact-list` element the integration harness polls: its value
            // is the `ContactListConnectivity` gate, and its descendants are the
            // table's rows.
            container.setAccessibilityElement(true)
            container.setAccessibilityRole(.group)
            container.setAccessibilityIdentifier("contact-list")
            container.setAccessibilityValue(inputs.connectivity.rawValue)

            self.container = container
            self.scrollView = scrollView
            tableView = table
            return container
        }

        // MARK: - Reconciliation

        func reconcile() {
            guard inputs.environment != nil, inputs.preferences != nil,
                  let tableView, let scrollView else { return }
            defer { reportSelection() }

            // The window state drops its selection when the Contacts window closes, while this table outlives the
            // closed window with its row still selected. Follow it, so the row can be selected and reported again.
            if inputs.selectedRowID == nil, lastReportedRowID != nil {
                lastReportedRowID = nil
                tableView.deselectAll(nil)
            }

            container?.setAccessibilityValue(inputs.connectivity.rawValue)

            // Window policy (the resize-gate axis locks) must track the auto-size
            // prefs on every pass, before the layout-key bail below: a pure
            // preference toggle doesn't change the key, so applying it only in
            // `applyLayout` would leave the gate stale until an unrelated reconcile.
            updateResizeGateLocks()

            let contentWidth = measurement.contentWidth(inputs: inputs, manualWidth: manualContentWidth())
            let geometry = measurement.heights(
                inputs: inputs, contentWidth: contentWidth, maxListHeight: maxListHeight, cellContent: cellContent
            )
            let newHeights = geometry.newHeights
            let listHeight = geometry.listHeight

            // Auto-size mode fits the window to the roster, so a scroller is only
            // needed when the roster exceeds the screen cap; keeping it off
            // otherwise avoids the overlay scroller flashing over the rows'
            // trailing edge while rows insert/remove during a resize. Manual mode lets
            // the user shrink the window below the roster, so the scroller must
            // stay available there.
            scrollView.hasVerticalScroller = !inputs.autoSizeVertical || listHeight >= maxListHeight

            let window = tableView.window
            let targetContentSize = targetContentSize(window: window, contentWidth: contentWidth, listHeight: listHeight)
            let resizeLayoutWidth = ContactListSizing.resizeRowWidth(
                contentWidth: contentWidth,
                autoSizeHorizontal: inputs.autoSizeHorizontal,
                legacyScrollerWidth: legacyScrollerWidth(of: scrollView),
                rowsHeight: newHeights.reduce(0, +),
                visibleListHeight: inputs.autoSizeVertical
                    ? maxListHeight
                    : ContactListSizing.visibleListHeight(
                        contentHeight: targetContentSize.height, chromeHeight: inputs.chromeHeight, titlebarInset: titlebarInset(window)
                    )
            )
            let scale = window?.backingScaleFactor ?? scrollView.window?.backingScaleFactor ?? 2
            let key = ContactListResize.LayoutKey(
                rowIDs: inputs.incomingRows.map(\.id),
                contentSize: targetContentSize,
                scale: scale
            )
            // A matching key means the row set and the window's content size are
            // unchanged. Row heights can still differ, because a window sized by
            // hand or held at the screen cap does not follow them, and that needs
            // the layout pass. Otherwise only a value-passed field (not read
            // reactively) like a group header's online count can differ, so re-host
            // the visible cells. `rowIDs` are part of the key, so they're identical
            // on a bail and swapping rows is safe.
            if key == lastAppliedKey, newHeights == rowHeights {
                refreshPersistingCells(newRows: inputs.incomingRows)
                rows = inputs.incomingRows
                return
            }

            applyLayout(
                geometry: geometry, targetContentSize: targetContentSize, resizeLayoutWidth: resizeLayoutWidth, key: key,
                tableView: tableView
            )
        }

        /// Measures the AppKit terms — the title-bar inset and the window's
        /// current content size — and delegates the per-axis composition to
        /// `ContactListSizing.targetContentSize`, which owns that contract.
        private func targetContentSize(window: NSWindow?, contentWidth: CGFloat, listHeight: CGFloat) -> CGSize {
            ContactListSizing.targetContentSize(
                autoSizeHorizontal: inputs.autoSizeHorizontal,
                autoSizeVertical: inputs.autoSizeVertical,
                contentWidth: contentWidth,
                listHeight: listHeight,
                chromeHeight: inputs.chromeHeight,
                titlebarInset: titlebarInset(window),
                floorWidth: ContactListWidthMetrics.floor,
                maxWidth: clampedMaxWidth,
                currentContentSize: window.map { $0.contentRect(forFrameRect: $0.frame).size }
            )
        }

        /// Strip the full-size-content title bar reserves above SwiftUI's safe
        /// area. Constant for a given window regardless of its size.
        private func titlebarInset(_ window: NSWindow?) -> CGFloat {
            guard let window, let contentView = window.contentView else { return 0 }
            return max(0, contentView.frame.height - window.contentLayoutRect.height)
        }

        /// Applies the new rows and target frame. The first pass (and Reduce
        /// Motion) applies non-animated; every later pass co-animates the row
        /// diff and the top-left-anchored frame in one `NSAnimationContext`.
        private func applyLayout(
            geometry: MeasuredGeometry,
            targetContentSize: CGSize,
            resizeLayoutWidth: CGFloat,
            key: ContactListResize.LayoutKey,
            tableView: ContactListTableControl
        ) {
            let oldRows = rows
            let idsChanged = rows.map(\.id) != inputs.incomingRows.map(\.id)
            let heightsChanged = geometry.newHeights != rowHeights
            resizeGeneration &+= 1

            guard let window = tableView.window else {
                reload(geometry, in: tableView)
                return
            }
            lastAppliedKey = key
            installResizeGate(on: window)

            let drivesFrame = inputs.autoSizeVertical || inputs.autoSizeHorizontal
            let targetFrame: CGRect? = drivesFrame ? frame(for: targetContentSize, window: window) : nil
            let animate = !pendingInitialApply && !inputs.reducesMotion
            pendingInitialApply = false

            guard animate else {
                reload(geometry, in: tableView)
                if let targetFrame { setFrameAllowingResize(window, targetFrame) }
                return
            }

            // Co-animate the row changes and the window frame in one
            // transaction (same duration), so the child rows slide up into the
            // group header on collapse and down out of it on expand, in lockstep
            // with the window edge. `allowProgrammaticResize` lets the gate's
            // `windowWillResize` pass this through while still vetoing user drags.
            layoutWidth = resizeLayoutWidth
            let generation = resizeGeneration
            refreshPersistingCells(newRows: inputs.incomingRows)
            rows = inputs.incomingRows
            rowHeights = geometry.newHeights
            resizeGate.allowProgrammaticResize = true
            NSAnimationContext.runAnimationGroup { context in
                context.duration = targetFrame.map { window.animationResizeTime($0) } ?? 0.2
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                tableView.resizedVisibleHeight = inputs.autoSizeVertical ? geometry.listHeight : nil
                if idsChanged {
                    applyRowChanges(ContactListRowChanges(old: oldRows, new: rows))
                }
                // The row changes ask only for the heights of rows that arrive, so a row that stays would keep its old one.
                // Asking for all rows also places those still moving from an earlier resize.
                if idsChanged || heightsChanged {
                    tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0 ..< rows.count))
                }
                tableView.resizedVisibleHeight = nil
                if let targetFrame {
                    window.animator().setFrame(targetFrame, display: true)
                }
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated { self?.finishResize(generation) }
            }
        }

        private func reload(_ geometry: MeasuredGeometry, in tableView: ContactListTableControl) {
            endResize()
            rows = inputs.incomingRows
            rowHeights = geometry.newHeights
            tableView.reloadData()
        }

        private func finishResize(_ generation: Int) {
            guard generation == resizeGeneration else { return }
            let heldLayoutWidth = layoutWidth != 0
            endResize()
            // The table takes its rows' new height at once, and then grows with the window as well, which leaves empty space to
            // scroll into. Tiling takes that second growth back.
            tableView?.tile()
            if heldLayoutWidth { refreshPersistingCells(newRows: rows) }
        }

        /// Lets the rows take the cell's width again, and the gate veto user drags.
        private func endResize() {
            resizeGate.allowProgrammaticResize = false
            layoutWidth = 0
        }

        /// `setFrame` with the resize gate temporarily allowing it (the gate
        /// otherwise pins a locked axis, so a programmatic set would be vetoed).
        private func setFrameAllowingResize(_ window: NSWindow, _ frame: CGRect) {
            resizeGate.allowProgrammaticResize = true
            window.setFrame(frame, display: true)
            resizeGate.allowProgrammaticResize = false
        }

        /// Syncs the resize gate's per-axis veto with the current auto-size prefs.
        private func updateResizeGateLocks() {
            resizeGate.lockWidth = inputs.autoSizeHorizontal
            resizeGate.lockHeight = inputs.autoSizeVertical
        }

        /// Installs the window-delegate proxy that vetoes user resize on the
        /// auto-size axes. SwiftUI re-asserts `.resizable` / `contentMaxSize` /
        /// `styleMask`, so `windowWillResize` is the only hook that holds; the
        /// proxy forwards every other delegate message to SwiftUI's delegate. The
        /// axis locks themselves are kept current by `updateResizeGateLocks`.
        private func installResizeGate(on window: NSWindow) {
            guard !didInstallGate else { return }
            if window.delegate !== resizeGate {
                resizeGate.downstream = window.delegate
                window.delegate = resizeGate
            }
            didInstallGate = true
        }

        private func applyRowChanges(_ changes: ContactListRowChanges) {
            guard let tableView else { return }
            // Slide vertically so children move into/out of the group header
            // (collapse slides up, expand slides down), the standard disclosure
            // motion — in lockstep with the window edge via the shared context.
            // A row that only changes place, such as a contact being pinned,
            // travels there instead.
            tableView.beginUpdates()
            if !changes.removals.isEmpty { tableView.removeRows(at: changes.removals, withAnimation: .slideUp) }
            for move in changes.moves {
                tableView.moveRow(at: move.from, to: move.to)
            }
            if !changes.insertions.isEmpty { tableView.insertRows(at: changes.insertions, withAnimation: .slideDown) }
            tableView.endUpdates()
            // A moved cell still holds the row it had in its old section, whose identity its menu action names.
            for index in changes.changedSections {
                guard let cell = tableView.view(atColumn: 0, row: index, makeIfNecessary: false) as? ContactListCellView,
                      let content = cellContent(for: rows[index]) else { continue }
                cell.update(content: content)
            }
        }

        /// Re-host cells whose backing row kept its identity but changed content
        /// — a group header's chevron and count on collapse/expand. The row diff
        /// only (re)builds inserted rows, so a header that stays put would keep
        /// its stale `isExpanded`. Matches each realized view by its current
        /// (pre-swap) index to the new row of the same id, so it must run before
        /// `rows` is replaced.
        private func refreshPersistingCells(newRows: [ContactListRow]) {
            guard let tableView else { return }
            let newByID = Dictionary(newRows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            tableView.enumerateAvailableRowViews { _, index in
                guard rows.indices.contains(index),
                      let newRow = newByID[rows[index].id],
                      let cell = tableView.view(atColumn: 0, row: index, makeIfNecessary: false) as? ContactListCellView,
                      let content = cellContent(for: newRow) else { return }
                cell.update(content: content)
            }
        }

        private func frame(for contentSize: CGSize, window: NSWindow) -> CGRect {
            let frameSize = window.frameRect(forContentRect: CGRect(origin: .zero, size: contentSize)).size
            return ContactListResize.topLeftAnchoredFrame(current: window.frame, targetSize: frameSize)
        }

        // MARK: - Measurement

        private var clampedMaxWidth: CGFloat {
            CGFloat(ContactListSizing.clampMaxWidth(inputs.maxWidthPreference))
        }

        private var maxListHeight: CGFloat {
            (NSScreen.main?.visibleFrame.height ?? 800) - 160
        }

        /// The width an enabled vertical scroller takes from the rows when it shows: a legacy one's, as an overlay
        /// scroller takes none.
        private func legacyScrollerWidth(of scrollView: NSScrollView) -> CGFloat {
            guard scrollView.hasVerticalScroller, scrollView.scrollerStyle == .legacy else { return 0 }
            return NSScroller.scrollerWidth(for: scrollView.verticalScroller?.controlSize ?? .regular, scrollerStyle: .legacy)
        }

        private func manualContentWidth() -> CGFloat {
            if let window = tableView?.window {
                return window.contentRect(forFrameRect: window.frame).width
            }
            return scrollView?.bounds.width ?? ContactListWidthMetrics.floor
        }

        // MARK: - Cell content

        private func cellContent(for row: ContactListRow) -> ContactListCellContent? {
            guard let environment = inputs.environment else { return nil }
            return ContactListCellContent(
                row: row,
                environment: environment,
                isCompact: inputs.isCompact,
                layoutWidth: layoutWidth,
                openChat: inputs.openChat,
                toggle: { [weak self] section in self?.inputs.preferences?.toggleExpanded(section) },
                showMenu: { [weak self] in self?.showAccessibilityMenu(forRowID: row.id) }
            )
        }

        /// Opens the row's context menu in response to an AX/VoiceOver show-menu
        /// action (the mouse path is the table-owned `NSMenu`, which draws the
        /// native emphasis; the SwiftUI element carrying `contact-row-*` can't
        /// reach that menu, so this bridges it). Deferred to the next runloop
        /// tick: `NSMenu.popUp` runs a modal tracking loop, so opening it inline
        /// would block the out-of-process AX action call until dismissal and the
        /// menu would never be observed.
        private func showAccessibilityMenu(forRowID id: String) {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.presentRowMenu(forRowID: id) }
            }
        }

        private func presentRowMenu(forRowID id: String) {
            guard let tableView, let index = rows.firstIndex(where: { $0.id == id }),
                  let menu = contextMenu(forRow: index) else { return }
            let rowRect = tableView.rect(ofRow: index)
            menu.popUp(positioning: nil, at: NSPoint(x: rowRect.midX, y: rowRect.midY), in: tableView)
        }

        // MARK: - Selection / open

        private func openRow(_ index: Int) {
            guard rows.indices.contains(index), let key = rows[index].selectionKey else { return }
            inputs.openChat(key.jid, accountID: key.accountID)
        }

        private func openSelectedRow() {
            guard let tableView, tableView.selectedRow >= 0 else { return }
            openRow(tableView.selectedRow)
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            reportSelection()
        }

        /// Publishes the selected row for the menu-bar commands. `reconcile()` reports too, because `reloadData()` and
        /// the row diff move the selection without posting a selection change. It reports only when the row identity
        /// changes. `reconcile()` runs on every `updateNSView`, and the App body reads the published row, so an
        /// unconditional write would loop into another `updateNSView`.
        private func reportSelection() {
            guard let tableView else { return }
            let index = tableView.selectedRow
            let row = rows.indices.contains(index) ? rows[index] : nil
            guard row?.id != lastReportedRowID else { return }
            lastReportedRowID = row?.id
            inputs.onSelectionChange(row)
        }

        // MARK: - Context menu (NSMenuDelegate)

        /// Populates the table-owned menu for the right-clicked row just before
        /// it opens. Because the menu is table-owned, `NSTableView`'s default
        /// contextual path draws the native rounded emphasis on `clickedRow`.
        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let tableView else { return }
            let clickedRow = tableView.clickedRow
            guard let built = contextMenu(forRow: clickedRow) else { return }
            let items = built.items
            built.removeAllItems()
            for item in items {
                menu.addItem(item)
            }
        }

        /// Builds the row's right-click menu as an AppKit `NSMenu`. Item titles
        /// and AX identifiers must stay in sync with the integration suite that
        /// polls them.
        private func contextMenu(forRow index: Int) -> NSMenu? {
            guard rows.indices.contains(index), let environment = inputs.environment else { return nil }
            return ContactListMenuBuilder(
                openChat: inputs.openChat, openWindow: inputs.openWindow, transcriptScope: inputs.transcriptScope,
                presentRowAction: inputs.presentRowAction, requestRemoval: inputs.requestRemoval, requestBlock: inputs.requestBlock,
                unblock: inputs.unblock, requestRoomRemoval: inputs.requestRoomRemoval, runRoomAction: inputs.runRoomAction,
                regroup: inputs.regroup, openNewGroup: inputs.openNewGroup, target: self, action: #selector(performMenuItem(_:))
            )
            .menu(for: rows[index], pinnedMove: PinnedMove.make(rows: rows, index: index), environment: environment)
        }

        @objc private func performMenuItem(_ sender: NSMenuItem) {
            (sender.representedObject as? MenuCommand)?.run()
        }

        // MARK: - NSTableViewDataSource

        func numberOfRows(in tableView: NSTableView) -> Int {
            rows.count
        }

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            guard rows.indices.contains(row) else { return nil }
            let item = NSPasteboardItem()
            if let conversationID = rows[row].pinnedConversationID {
                item.setString(conversationID.uuidString, forType: Self.pinnedRowType)
            } else if case .contact(.group, _, nil) = rows[row] {
                item.setString("contact", forType: Self.contactRowType)
            } else {
                return nil
            }
            return item
        }

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
            draggedContact = nil
            guard let index = rowIndexes.first, rows.indices.contains(index),
                  case let .contact(.group(name), contact, nil) = rows[index] else { return }
            draggedContact = (contact, name)
        }

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            draggedContact = nil
            self.tableView?.showDropOutline(around: nil)
        }

        func tableView(
            _ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
            proposedDropOperation dropOperation: NSTableView.DropOperation
        ) -> NSDragOperation {
            guard info.draggingSource as? NSTableView === tableView else { return [] }
            if info.draggingPasteboard.availableType(from: [Self.contactRowType]) != nil {
                let drop = groupDrop(info, tableView: tableView)
                self.tableView?.showDropOutline(around: drop.flatMap { ContactGroupDrop.contactRows(inSection: $0.sectionRows) })
                guard let drop else { return [] }
                tableView.setDropRow(drop.sectionRows.lowerBound, dropOperation: .on)
                return drop.operation
            }
            guard dropOperation == .above, PinnedOrder.slot(forDropRow: row, in: rows) != nil else { return [] }
            return .move
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
            if info.draggingPasteboard.availableType(from: [Self.contactRowType]) != nil {
                guard let drop = groupDrop(info, tableView: tableView) else { return false }
                inputs.regroup(drop.contact, drop.change)
                return true
            }
            guard let slot = PinnedOrder.slot(forDropRow: row, in: rows),
                  let idString = info.draggingPasteboard.string(forType: Self.pinnedRowType),
                  let conversationID = UUID(uuidString: idString),
                  let chatService = inputs.environment?.chatService else { return false }
            let order = PinnedOrder.moving(conversationID, to: slot, in: rows.compactMap(\.pinnedConversationID))
            Task { try? await chatService.reorderPinned(visibleOrder: order) }
            return true
        }

        /// An allowed drop of a dragged contact row on a group's section. `sectionRows` starts at the section's header.
        private struct GroupDrop {
            let sectionRows: ClosedRange<Int>
            let operation: NSDragOperation
            let contact: Contact
            let change: RosterGroupChange
        }

        /// The drop on the section under the pointer during a drag of a contact row. Nil when no drop is allowed there.
        private func groupDrop(_ info: any NSDraggingInfo, tableView: NSTableView) -> GroupDrop? {
            guard let draggedContact else { return nil }
            let row = tableView.row(at: tableView.convert(info.draggingLocation, from: nil))
            // Option leaves only `.copy` in the mask, which adds the contact to the group instead of moving them.
            let mask = info.draggingSourceOperationMask
            let operation: NSDragOperation
            if mask.contains(.move) {
                operation = .move
            } else if mask.contains(.copy) {
                operation = .copy
            } else {
                return nil
            }
            guard let target = ContactGroupDrop.target(at: row, in: rows),
                  let sectionRows = ContactGroupDrop.sectionRows(at: row, in: rows),
                  let change = ContactGroupDrop.change(
                      contact: draggedContact.contact, sourceGroup: draggedContact.sourceGroup, target: target, isCopy: operation == .copy
                  ) else { return nil }
            return GroupDrop(sectionRows: sectionRows, operation: operation, contact: draggedContact.contact, change: change)
        }

        // MARK: - NSTableViewDelegate

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard rows.indices.contains(row), let content = cellContent(for: rows[row]) else { return nil }
            if let reused = tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? ContactListCellView {
                reused.update(content: content)
                return reused
            }
            let cell = ContactListCellView(content: content)
            cell.identifier = Self.cellIdentifier
            return cell
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            if let reused = tableView.makeView(withIdentifier: Self.rowViewIdentifier, owner: self) as? ContactListRowView {
                return reused
            }
            let rowView = ContactListRowView()
            rowView.identifier = Self.rowViewIdentifier
            return rowView
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            rowHeights.indices.contains(row) ? rowHeights[row] : tableView.rowHeight
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            rows.indices.contains(row) ? rows[row].isSelectable : false
        }

        func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
            rows.indices.contains(row) ? rows[row].typeSelectString : nil
        }

        func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
            false
        }
    }
}

/// View-based `NSTableView` that owns keyboard (Return-to-open),
/// double-click-to-open, and the per-row right-click menu. Keyboard and
/// double-click stay selector-free closures; the menu is a table-owned
/// `NSMenu` so `NSTableView` draws its native rounded context emphasis.
final class ContactListTableControl: NSTableView {
    var onOpenRow: ((Int) -> Void)?
    var onReturn: (() -> Void)?
    /// The height that shows once the animated resize ends, set only while the rows change for it.
    var resizedVisibleHeight: CGFloat?
    private let dropOutline = ContactListDropOutline()

    /// The table sends a row pushed out of view only as far as the visible bottom edge. When the list is about to grow
    /// with the window, that edge would be the old one, where the row can end up over other rows.
    override var visibleRect: NSRect {
        guard let resizedVisibleHeight, let superview else { return super.visibleRect }
        return NSRect(
            x: bounds.minX, y: superview.bounds.minY, width: bounds.width, height: max(super.visibleRect.height, resizedVisibleHeight)
        )
    }

    /// Outlines the contacts of the group a dragged contact would be dropped in, below the group's highlighted header, or
    /// removes the outline for nil.
    func showDropOutline(around section: ClosedRange<Int>?) {
        guard let section else {
            dropOutline.removeFromSuperview()
            return
        }
        dropOutline.frame = rect(ofRow: section.lowerBound).union(rect(ofRow: section.upperBound))
        // Above the row views, which the table adds as it lays out rows.
        addSubview(dropOutline, positioned: .above, relativeTo: nil)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        super.draggingExited(sender)
        showDropOutline(around: nil)
    }

    override var acceptsFirstResponder: Bool {
        true
    }

    override func keyDown(with event: NSEvent) {
        // Return / keypad Enter opens the selected row's chat; arrows and
        // type-select stay the table's own.
        if event.keyCode == 36 || event.keyCode == 76 {
            onReturn?()
            return
        }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard event.clickCount == 2 else { return }
        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point)
        if clickedRow >= 0 { onOpenRow?(clickedRow) }
    }
}

/// Boxes a `@MainActor` closure so it can ride an `NSMenuItem.representedObject`
/// and be invoked by the coordinator's single `@objc` action trampoline.
@MainActor
final class MenuCommand {
    let run: @MainActor () -> Void

    init(_ run: @escaping @MainActor () -> Void) {
        self.run = run
    }
}

/// Window-delegate proxy that vetoes a USER resize on each locked (auto-size)
/// axis via `windowWillResize`, while letting the coordinator's own animated
/// `setFrame` through (`allowProgrammaticResize`). This is the only hook that
/// actually holds — SwiftUI re-asserts `.windowResizability` / `styleMask` /
/// `contentMaxSize`. Every other delegate message is forwarded to SwiftUI's
/// original delegate so scene behavior (close, restoration, etc.) is preserved.
@MainActor
final class ContactListResizeGate: NSObject, NSWindowDelegate {
    /// Set on the main actor. The nonisolated `responds(to:)` and `forwardingTarget(for:)` overrides read it, and AppKit calls
    /// them on the main thread.
    nonisolated(unsafe) weak var downstream: NSWindowDelegate?
    var lockWidth = false
    var lockHeight = false
    var allowProgrammaticResize = false

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard !allowProgrammaticResize else { return frameSize }
        var size = frameSize
        if lockWidth { size.width = sender.frame.width }
        if lockHeight { size.height = sender.frame.height }
        return size
    }

    /// Keep the edge resize affordance in sync with the axis locks. When both
    /// axes are locked, suppress the misleading resize cursor: SwiftUI keeps
    /// re-adding `.resizable` (a one-time removal doesn't hold), so re-remove it
    /// whenever it reappears (`windowWillResize` already vetoes the drag, and
    /// programmatic `setFrame` works without `.resizable`). Otherwise restore
    /// `.resizable` if it's missing, so unlocking an axis at runtime brings the
    /// handle back immediately rather than waiting for SwiftUI's next re-assert.
    /// Mixed auto/manual modes keep `.resizable` and rely on the per-axis veto.
    func windowDidUpdate(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if lockWidth, lockHeight {
            if window.styleMask.contains(.resizable) { window.styleMask.remove(.resizable) }
        } else if !window.styleMask.contains(.resizable) {
            window.styleMask.insert(.resizable)
        }
    }

    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || (downstream?.responds(to: aSelector) ?? false)
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        super.responds(to: aSelector) ? self : downstream
    }
}

/// The cell hosting one contact-list row. The hosting view keeps its own sizing, so the table's measured row height
/// and the SwiftUI fitting size agree.
typealias ContactListCellView = HostingTableCellView<ContactListCellContent>

/// The single concrete SwiftUI view a hosted cell renders, switching on the row
/// kind and re-injecting the environments the hosted wrappers depend on. One
/// type keeps `NSHostingView<ContactListCellContent>` concrete (no `AnyView`).
struct ContactListCellContent: View {
    let row: ContactListRow
    let environment: AppEnvironment
    let isCompact: Bool
    /// While the window grows, the row lays out at the width it grows to, and the growing edge reveals it. Otherwise
    /// each width the window passes would truncate a name that the final width fits.
    var layoutWidth: CGFloat = 0
    let openChat: OpenChatAction
    let toggle: (ContactListSection) -> Void
    let showMenu: () -> Void
    var measuresHeightOnly = false

    var body: some View {
        rowView
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .frame(minWidth: layoutWidth, alignment: .leading)
            // The hosting view centers a root wider than itself, so the root keeps the cell's width and the wider row
            // runs past its trailing edge.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .environment(environment)
            .environment(\.openChat, openChat)
            .environment(\.measuresHeightOnly, measuresHeightOnly)
    }

    private static func headerIdentifier(_ section: ContactListSection) -> String? {
        switch section {
        case let .group(name): "contact-list-group-header-\(name)"
        case .pinned: "contact-list-pinned-header"
        case .rooms: nil
        }
    }

    @ViewBuilder
    private var rowView: some View {
        switch row {
        case let .header(header):
            GroupHeaderRow(
                name: header.title,
                online: header.online,
                total: header.total,
                showCount: header.showCount,
                isExpanded: header.isExpanded,
                accessibilityIdentifier: Self.headerIdentifier(header.section)
            ) {
                toggle(header.section)
            }
            .padding(.vertical, 4)
        case let .contact(_, contact, _):
            ContactRow(contact: contact, isCompact: isCompact)
                // AX-only show-menu (not `.contextMenu`, which would claim the
                // mouse path and suppress the table's native emphasis). Bridges
                // VoiceOver's show-menu on the row to the table-owned menu.
                .accessibilityAction(.showMenu, showMenu)
                .padding(.vertical, 2)
        case let .room(_, room):
            RoomRow(conversation: room, isCompact: isCompact)
                .accessibilityAction(.showMenu, showMenu)
                .padding(.vertical, 2)
        }
    }
}
