import AppKit
import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct ContactListTableLayoutTests {
    private let environment = AppEnvironment(store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
    private let accountID = UUID()

    private func table(rows: [ContactListRow], isCompact: Bool = false, connectivity: ContactListConnectivity = .connected) -> some View {
        ContactListTableView(
            rows: rows, preferences: ContactListPreferences(), chromeHeight: 0, autoSizeVertical: true, autoSizeHorizontal: true,
            maxWidthPreference: ContactListSizingDefaults.defaultMaxWidth, isCompact: isCompact, reducesMotion: false, connectivity: connectivity,
            presentRowAction: { _ in }, requestRemoval: { _ in }, requestBlock: { _ in }, unblock: { _ in }, requestRoomRemoval: { _ in },
            runRoomAction: { _, _, _ in }, regroup: { _, _ in }, openNewGroup: { _ in }, onSelectionChange: { _ in }, selectedRowID: nil
        )
        .environment(environment)
        .environment(TranscriptScope())
    }

    private func contact(_ name: String) throws -> ContactListRow {
        try .contact(section: .group("Friends"), contact: Contact(
            id: UUID(), accountID: accountID, jid: #require(BareJID.parse("\(name)@example.com")), name: nil, subscription: .both,
            groups: [], isBlocked: false, createdAt: Date()
        ), conversationID: nil)
    }

    private func room(_ name: String) throws -> ContactListRow {
        try .room(section: .rooms, room: Conversation(
            id: UUID(), accountID: accountID, jid: #require(BareJID.parse("\(name)@conference.example.com")), type: .groupchat,
            isMuted: false, unreadCount: 0, createdAt: Date()
        ))
    }

    private func header(_ title: String, _ section: ContactListSection) -> ContactListRow {
        .header(ContactListSectionHeader(section: section, title: title, online: 0, total: 0, showCount: false, isExpanded: true))
    }

    /// A contact list in a window that is never on screen.
    private struct ShownList {
        let window: NSWindow
        let host: NSView
        let table: ContactListTableControl
        let update: (_ rows: [ContactListRow], _ isCompact: Bool) -> Void

        func change(to rows: [ContactListRow], isCompact: Bool = false) {
            update(rows, isCompact)
        }
    }

    private func descendant<View: NSView>(_ type: View.Type, of view: NSView?) -> View? {
        guard let view else { return nil }
        return view as? View ?? view.subviews.lazy.compactMap { descendant(type, of: $0) }.first
    }

    /// Shows `rows`, so that each later change to the rows is animated.
    private func list(showing rows: [ContactListRow]) throws -> ShownList {
        let host = NSHostingView(rootView: table(rows: rows, connectivity: .offline))
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.layoutIfNeeded()
        // The table's first pass ran before it had a window, and its first one in a window is not animated either.
        host.rootView = table(rows: rows, connectivity: .connected)
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        return try ShownList(window: window, host: host, table: #require(descendant(ContactListTableControl.self, of: host))) { rows, isCompact in
            host.rootView = table(rows: rows, isCompact: isCompact)
            host.layoutSubtreeIfNeeded()
        }
    }

    @Test func `rows that stay are sent straight to their place when others arrive around them`() throws {
        let staying = try [header("Friends", .group("Friends")), contact("alice"), header("Rooms", .rooms), room("lobby")]
        let list = try list(showing: staying)

        let contacts = try (0 ..< 4).map { try contact("contact\($0)") }
        let rooms = try (0 ..< 3).map { try room("room\($0)") }
        let rows = staying[..<1] + contacts + staying[1 ... 2] + rooms + staying[3...]
        list.change(to: Array(rows))

        try #require(list.table.numberOfRows == rows.count)
        let stayingIDs = Set(staying.map(\.id))
        for index in rows.indices where stayingIDs.contains(rows[index].id) {
            let rowView = try #require(list.table.rowView(atRow: index, makeIfNecessary: false))
            #expect(rowView.frame.minY == list.table.rect(ofRow: index).minY)
        }
    }

    @Test func `a row that stays takes its new height when other rows arrive in the same update`() throws {
        let room = try room("lobby")
        let list = try list(showing: [room])

        try list.change(to: [contact("bob"), room], isCompact: true)

        try #require(list.table.numberOfRows == 2)
        #expect(list.table.rect(ofRow: 1).height == list.table.rect(ofRow: 0).height)
    }

    @Test(.animatesWindows) func `the window stays free to grow until the last of two overlapping resizes ends`() async throws {
        let room = try room("lobby")
        let list = try list(showing: [room])
        let gate = try #require(list.window.delegate as? ContactListResizeGate)

        let first = try contact("alice")
        list.change(to: [first, room])
        #expect(gate.allowProgrammaticResize)
        try list.change(to: [first] + (0 ..< 4).map { try contact("contact\($0)") } + [room])

        try await eventually { !gate.allowProgrammaticResize }
        #expect(list.host.frame.height == list.table.rect(ofRow: 5).maxY)
        // What the table takes for visible is what shows again.
        list.window.setContentSize(NSSize(width: list.host.frame.width, height: 80))
        list.window.layoutIfNeeded()
        #expect(list.table.visibleRect.height == 80)
    }

    @Test(.animatesWindows) func `a list that grew with its window has nothing to scroll`() async throws {
        let first = try contact("alice")
        let list = try list(showing: [first])
        let gate = try #require(list.window.delegate as? ContactListResizeGate)
        let clipView = try #require(list.table.superview)

        // A list that has already grown once is likelier to grow too far.
        for count in [2, 5] {
            try list.change(to: [first] + (0 ..< count).map { try contact("contact\($0)") })
            try await eventually { !gate.allowProgrammaticResize }
            list.window.layoutIfNeeded()
            #expect(clipView.bounds.height == list.table.rect(ofRow: count).maxY)
            #expect(list.table.frame.height == clipView.bounds.height)
        }
    }
}

private extension Trait where Self == ConditionTrait {
    static var animatesWindows: Self {
        .enabled(if: NSScreen.main != nil && CGDisplayIsAsleep(CGMainDisplayID()) == 0, "Window animations need a display that is awake")
    }
}
