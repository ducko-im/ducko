import DuckoCore
import SwiftUI

/// SwiftUI host for the AppKit contact list. Computes the filtered, sorted
/// visible rows here — reading the roster, presence, open conversations, and
/// expand state inside `body` so a change in any of them re-renders and feeds
/// fresh rows to `ContactListTableView`, which owns the diff, measurement, and
/// the co-animated window resize.
struct ContactListView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let windowState: ContactListWindowState
    let chromeHeight: CGFloat
    @AppStorage(ContactListSizingDefaults.autoSizeVerticalKey, store: PreferencesDefaults.store)
    private var autoSizeVertical = true
    @AppStorage(ContactListSizingDefaults.autoSizeHorizontalKey, store: PreferencesDefaults.store)
    private var autoSizeHorizontal = true
    @AppStorage(ContactListSizingDefaults.maxWidthKey, store: PreferencesDefaults.store)
    private var maxWidthPreference = ContactListSizingDefaults.defaultMaxWidth
    @AppStorage(ContactListSizingDefaults.compactKey, store: PreferencesDefaults.store)
    private var isCompact = false

    private var preferences: ContactListPreferences {
        windowState.preferences
    }

    var body: some View {
        // Presence is read per contact (account-scoped) rather than from a merged
        // map, so a same-JID peer on two accounts counts under the right account.
        let presenceService = environment.presenceService
        let unfilteredGroups = environment.rosterService.groups
        let rows = ContactListRows.build(
            ContactListRows.Inputs(
                conversations: environment.chatService.shownConversations,
                groups: unfilteredGroups,
                searchText: windowState.searchText,
                hideOffline: preferences.hideOffline,
                sortMode: preferences.sortMode,
                isOnline: { presenceService.presence(for: $0.jid, accountID: $0.accountID) != nil },
                statusPriority: { statusPriority(of: presenceService.presence(for: $0.jid, accountID: $0.accountID)) }
            ),
            isExpanded: { preferences.isExpanded($0) }
        )

        ContactListTableView(
            rows: rows,
            preferences: preferences,
            chromeHeight: chromeHeight,
            autoSizeVertical: autoSizeVertical,
            autoSizeHorizontal: autoSizeHorizontal,
            maxWidthPreference: maxWidthPreference,
            isCompact: isCompact,
            reducesMotion: reduceMotion,
            connectivity: ContactListConnectivity(states: environment.accountService.connectionStates),
            presentRowAction: presentRowAction,
            requestRemoval: { windowState.requestRemoval(of: $0) },
            requestBlock: { windowState.requestBlock(of: $0) },
            unblock: { contact in
                Task { await windowState.setBlocked(false, contact: contact, environment: environment) }
            },
            requestRoomRemoval: { windowState.requestRoomRemoval(of: $0) },
            runRoomAction: { room, accountID, action in
                Task { await windowState.runRoomAction(on: room, accountID: accountID, environment: environment, action) }
            },
            regroup: { contact, change in
                Task { await windowState.regroupReporting(contact, change: change, environment: environment) }
            },
            openNewGroup: { openWindow(id: "new-group", value: $0) },
            onSelectionChange: { windowState.selectedRow = $0 },
            selectedRowID: windowState.selectedRow?.id
        )
    }

    private func presentRowAction(_ action: ContactListRowAction) {
        switch action {
        case let .rename(contact):
            let ref = ContactInfoRef(accountID: contact.accountID, jid: contact.jid.description)
            windowState.pendingEdit = ref
            openWindow(id: "contact-info", value: ref)
        case let .roomSettings(conversation):
            guard let accountID = conversation.accountID else { return }
            openWindow(id: "room-settings", value: RoomSettingsRef(accountID: accountID, roomJID: conversation.jid.description))
        }
    }

    private func statusPriority(of status: PresenceService.PresenceStatus?) -> Int {
        guard let status else { return 4 }
        return switch status {
        case .available: 0
        case .away: 1
        case .dnd: 2
        case .xa: 3
        case .offline: 4
        }
    }
}
