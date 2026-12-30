import AppKit
import os
import QuickLookUI
import SwiftUI

/// Shows `fileURL` in the system Quick Look panel — the same panel Finder opens, with its share and "Open with…"
/// controls — while there is a `request`. Held in place before there is a file to show, so the panel finds it in the
/// responder chain the moment one is.
struct QuickLookPreview: NSViewRepresentable {
    @Environment(\.quickLookGroup) private var group
    let id: UUID
    let fileURL: URL?
    /// What the panel calls the file while there is none to show yet.
    let fileName: String
    /// The user's latest wish to see this file, a new one each time, since the panel can have gone on to another file of its
    /// group. Nil while the panel is closed.
    @Binding var request: UUID?
    /// Whether the arrow keys reach this file from others of its group, which they don't at first. Nil leaves that as it was,
    /// such as while a picture is loaded again, so that the panel stays at it.
    let isReachable: Bool?
    /// Gets the file ready once the panel comes to it.
    let prepare: () -> Void

    func makeNSView(context _: Context) -> QuickLookHostView {
        QuickLookHostView()
    }

    func updateNSView(_ view: QuickLookHostView, context _: Context) {
        view.prepare = prepare
        view.onPanelClosed = { request = nil }
        view.join(group, as: id)
        view.show(fileURL, named: fileName, isReachable: isReachable)
        view.follow(request)
    }

    /// The panel holds its data source unowned, so a view SwiftUI takes out of the hierarchy has to hand control back
    /// itself: the panel only re-searches the responder chain when the key or main window changes, which removing a
    /// view does not do.
    static func dismantleNSView(_ view: QuickLookHostView, coordinator _: ()) {
        view.closePanel()
    }
}

// MARK: - QuickLookItem

/// One file in the panel. Its address is nil until the file is ready, and the panel shows the file once told to refresh.
/// Quick Look also asks for the files on either side of the one it shows, so being asked for a file does not get it ready.
/// The lock is there because Quick Look reads the address from threads of its own too.
final class QuickLookItem: NSObject, QLPreviewItem, Sendable {
    private let state = OSAllocatedUnfairLock<(url: URL?, title: String)>(initialState: (nil, ""))

    var url: URL? {
        get { state.withLock(\.url) }
        set { state.withLock { $0.url = newValue } }
    }

    var previewItemURL: URL? {
        url
    }

    /// The file's name while it has no address. With one, the panel names it by that.
    var previewItemTitle: String? {
        state.withLock { $0.url == nil ? $0.title : nil }
    }

    func setTitle(_ title: String) {
        state.withLock { $0.title = title }
    }
}

// MARK: - QuickLookHostView

/// The responder Quick Look talks to. `QLPreviewPanel` takes its data source from the responder chain, so a view in
/// the chain has to answer for the panel; it also gives the panel the frame to zoom the preview from. The view whose file
/// the user opened answers for the other files of its group too.
final class QuickLookHostView: NSView, @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    private(set) var item = QuickLookItem()
    private(set) var id: UUID?
    private var group: QuickLookGroup?
    var prepare: (() -> Void)?
    var onPanelClosed: (() -> Void)?
    private var isReachable = false
    private var shownRequest: UUID?
    /// The files the panel goes through while this view answers for it, which stay as they are until the next reload.
    private var files: [(id: UUID?, item: QuickLookItem)] = []
    /// The file the panel shows.
    private var shownID: UUID?
    private var selection: NSKeyValueObservation?
    private var windowClosing: (any NSObjectProtocol)?

    override var acceptsFirstResponder: Bool {
        true
    }

    /// Closes the panel once the view is out of the window, since a row that leaves the chat can keep its views until another
    /// row needs them. The task gives a view that is put right back the time to return.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window == nil else { return }
        Task { if window == nil { closePanel() } }
    }

    /// The views of this file and those of its group that can be reached.
    var hosts: [QuickLookHostView] {
        guard let group else { return [self] }
        let hosts = group.ids.compactMap { group.hosts[$0] }.filter { $0 === self || $0.isReachable }
        return hosts.contains(self) ? hosts : [self]
    }

    func show(_ fileURL: URL?, named fileName: String, isReachable newReach: Bool?) {
        let isReachable = newReach ?? isReachable
        let hasNewReach = self.isReachable != isReachable
        let hadFile = item.url != nil
        let hasNewFile = item.url != fileURL
        // The panel goes on showing what it drew of an item, whatever its address becomes.
        if hasNewFile, hadFile { item = QuickLookItem() }
        item.setTitle(fileName)
        item.url = fileURL
        self.isReachable = isReachable
        guard hasNewFile || hasNewReach, let panel = Self.existingPanel, let controller = panel.dataSource as? QuickLookHostView,
              controller === self || (group != nil && controller.group?.hosts === group?.hosts) else { return }
        if hasNewReach || hadFile {
            controller.reload(panel)
        } else if controller.shownID == id {
            panel.refreshCurrentPreviewItem()
        }
    }

    /// Shows this file in the panel, once for each `request`, so that the panel stays at the file the user went on to. Closes the
    /// panel once the request is gone.
    func follow(_ request: UUID?) {
        guard let window, request != shownRequest else { return }
        shownRequest = request
        guard request != nil else { return closePanel() }
        window.makeFirstResponder(self)
        // The panel zooms out of this view, so there is none for a view that is not on screen.
        guard window.isVisible, let panel = QLPreviewPanel.shared() else { return }
        guard panel.isVisible else {
            panel.makeKeyAndOrderFront(nil)
            return
        }
        if panel.dataSource === self {
            shownID = id
            reload(panel)
        } else {
            // Taking over an open panel changes the responder chain without changing the key window, which is the one
            // case the panel does not notice by itself.
            panel.updateController()
        }
        // The click took the keyboard to the chat, where the arrow keys would do nothing.
        panel.makeKey()
    }

    /// The panel once there is one, also while it is closed. `shared()` alone would create it, and this is asked for every
    /// attachment in every chat, including ones nobody previews.
    private static var existingPanel: QLPreviewPanel? {
        guard QLPreviewPanel.sharedPreviewPanelExists() else { return nil }
        return QLPreviewPanel.shared()
    }

    /// Closes the panel if this view answers for it, also before the view goes away, so that the panel never reads a data source
    /// that no longer exists.
    func closePanel() {
        guard let panel = Self.existingPanel, panel.dataSource === self else { return }
        panel.orderOut(nil)
        letGo(of: panel)
        // SwiftUI can be updating the view right now, and this changes its state.
        Task { onPanelClosed?() }
    }

    // MARK: - Going through a group

    /// Takes the view's place in `group`. When another file is gone from the group, such as a retracted picture's, the panel
    /// goes on without it, or closes if it shows that one.
    func join(_ group: QuickLookGroup?, as id: UUID) {
        let oldIDs = self.group?.ids ?? []
        self.id = id
        self.group = group
        group?.hosts[id] = self
        guard let panel = Self.existingPanel, panel.dataSource === self, oldIDs != group?.ids ?? [] else { return }
        if isShownFileGone { closePanel() } else { reload(panel) }
    }

    private var isShownFileGone: Bool {
        guard let shownID, let group else { return false }
        return !group.ids.contains(shownID) || group.hosts[shownID] == nil
    }

    /// Gets the file ready that the panel came to, also when it comes back to one, whose file can have changed meanwhile.
    private func cameTo(_ index: Int) {
        guard files.indices.contains(index) else { return }
        shownID = files[index].id
        // Without a group, the file was made ready for opening it.
        if group != nil { host(of: files[index].item)?.prepare?() }
    }

    private func host(of item: QuickLookItem) -> QuickLookHostView? {
        hosts.first { $0.item === item }
    }

    /// Takes over which files there are now and keeps the panel at the one it shows. If that one can't be reached any more, the
    /// panel shows another. If it is gone, nothing happens here, since the panel closes once this view joins the changed group.
    private func reload(_ panel: QLPreviewPanel) {
        guard !isShownFileGone else { return }
        files = hosts.map { ($0.id, $0.item) }
        // The panel can pass by the first file as it reloads, which must not get that one ready.
        selection = nil
        panel.reloadData()
        if let index = files.firstIndex(where: { $0.id == shownID }), panel.currentPreviewItemIndex != index {
            panel.currentPreviewItemIndex = index
        }
        selection = panel.observe(\.currentPreviewItemIndex) { [weak self] panel, _ in
            MainActor.assumeIsolated { self?.cameTo(panel.currentPreviewItemIndex) }
        }
        cameTo(panel.currentPreviewItemIndex)
    }

    private func letGo(of panel: QLPreviewPanel) {
        selection = nil
        files = []
        shownID = nil
        windowClosing.map(NotificationCenter.default.removeObserver)
        windowClosing = nil
        panel.dataSource = nil
        panel.delegate = nil
    }

    // MARK: - Panel control

    // Quick Look drives these on the main thread, but the `NSResponder` category declares them outside the main actor.

    override func acceptsPreviewPanelControl(_: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { item.url != nil }
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.delegate = self
            windowClosing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.closePanel() }
            }
            shownID = id
            reload(panel)
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            // Quick Look also says so late, when another view can already answer for the panel.
            guard panel.dataSource === self else { return }
            letGo(of: panel)
            onPanelClosed?()
        }
    }

    // MARK: - QLPreviewPanelDataSource

    // Quick Look calls these on the main thread too. `MainActor.assumeIsolated` states that assumption, so a violation
    // traps and names itself rather than racing.

    func numberOfPreviewItems(in _: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { files.count }
    }

    func previewPanel(_: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let item: QuickLookItem? = MainActor.assumeIsolated {
            files.indices.contains(index) ? files[index].item : nil
        }
        return item
    }

    // MARK: - QLPreviewPanelDelegate

    /// Zooms the preview out of the attachment the file belongs to.
    func previewPanel(_: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        MainActor.assumeIsolated {
            guard let item = item as? QuickLookItem, let host = host(of: item), let window = host.window else { return .zero }
            return window.convertToScreen(host.convert(host.bounds, to: nil))
        }
    }
}
