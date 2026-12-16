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
    @Bindable var windowState: ContactListWindowState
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

    private var roomConversations: [Conversation] {
        environment.chatService.openConversations.filter(\.isListedRoom)
    }

    /// The room a just-completed create flow marked, so its settings sheet can
    /// auto-open.
    private var newlyCreatedRoom: Conversation? {
        roomConversations.first { room in
            guard let accountID = room.accountID else { return false }
            return environment.chatService.isRoomNewlyCreated(jidString: room.jid.description, accountID: accountID)
        }
    }

    var body: some View {
        // Presence is read per contact (account-scoped) rather than from a merged
        // map, so a same-JID peer on two accounts counts under the right account.
        let presenceService = environment.presenceService
        let unfilteredGroups = environment.rosterService.groups
        let rows = ContactListRows.build(
            ContactListRows.Inputs(
                conversations: environment.chatService.openConversations,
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
            connectivity: ContactListConnectivity(states: environment.accountService.connectionStates),
            presentSheet: present,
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
        // The table-owned AppKit context menu routes sheet presentation back
        // here, where SwiftUI owns it. Only a room's settings become a sheet.
        .sheet(item: $windowState.activeRowSheet) { sheet in
            if case let .roomSettings(conversation) = sheet, let accountID = conversation.accountID {
                RoomSettingsView(roomJIDString: conversation.jid.description, accountID: accountID)
            }
        }
        // Auto-open a freshly-created room's settings once, then clear the flag
        // so it doesn't re-trigger. `initial: true` covers a room already marked
        // newly-created before this view mounts (e.g. created while the window
        // was closed).
        .onChange(of: newlyCreatedRoom?.id, initial: true) { _, newID in
            guard let newID, let room = roomConversations.first(where: { $0.id == newID }),
                  let accountID = room.accountID else { return }
            windowState.activeRowSheet = .roomSettings(room)
            environment.chatService.clearNewlyCreatedRoom(room.jid.description, accountID: accountID)
        }
    }

    private func present(_ sheet: ContactListRowSheet) {
        switch sheet {
        case let .rename(contact):
            let ref = ContactInfoRef(accountID: contact.accountID, jid: contact.jid.description)
            windowState.pendingEdit = ref
            openWindow(id: "contact-info", value: ref)
        case .roomSettings:
            windowState.activeRowSheet = sheet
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
