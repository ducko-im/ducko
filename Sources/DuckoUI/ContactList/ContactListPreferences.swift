import DuckoCore
import Foundation
import SwiftUI

@MainActor @Observable
final class ContactListPreferences {
    private enum Keys {
        static let sortMode = "contactListSortMode"
        static let hideOffline = "contactListHideOffline"
        static let collapsedGroups = "contactListCollapsedGroups"
        static let pinnedCollapsed = "contactListPinnedCollapsed"
        static let roomsCollapsed = "contactListRoomsCollapsed"
    }

    private static let defaults = PreferencesDefaults.store

    var sortMode: ContactListSortMode {
        didSet { sortModeStorage = sortMode.rawValue }
    }

    var hideOffline: Bool {
        didSet { hideOfflineStorage = hideOffline }
    }

    /// The roster groups the user collapsed, by name.
    var collapsedGroups: Set<String> {
        didSet { saveCollapsedGroups() }
    }

    var isPinnedCollapsed: Bool {
        didSet { pinnedCollapsedStorage = isPinnedCollapsed }
    }

    var isRoomsCollapsed: Bool {
        didSet { roomsCollapsedStorage = isRoomsCollapsed }
    }

    @ObservationIgnored
    @AppStorage(Keys.sortMode, store: ContactListPreferences.defaults) private var sortModeStorage = ContactListSortMode.alphabetical.rawValue

    @ObservationIgnored
    @AppStorage(Keys.hideOffline, store: ContactListPreferences.defaults) private var hideOfflineStorage = false

    @ObservationIgnored
    @AppStorage(Keys.collapsedGroups, store: ContactListPreferences.defaults) private var collapsedGroupsStorage = "[]"

    @ObservationIgnored
    @AppStorage(Keys.pinnedCollapsed, store: ContactListPreferences.defaults) private var pinnedCollapsedStorage = false

    @ObservationIgnored
    @AppStorage(Keys.roomsCollapsed, store: ContactListPreferences.defaults) private var roomsCollapsedStorage = false

    init() {
        self.sortMode = ContactListSortMode(rawValue: ContactListPreferences.defaults.string(forKey: Keys.sortMode) ?? "") ?? .alphabetical
        self.hideOffline = ContactListPreferences.defaults.bool(forKey: Keys.hideOffline)
        self.collapsedGroups = Self.loadCollapsedGroups()
        self.isPinnedCollapsed = ContactListPreferences.defaults.bool(forKey: Keys.pinnedCollapsed)
        self.isRoomsCollapsed = ContactListPreferences.defaults.bool(forKey: Keys.roomsCollapsed)
    }

    func isExpanded(_ section: ContactListSection) -> Bool {
        switch section {
        case let .group(name): !collapsedGroups.contains(name)
        case .pinned: !isPinnedCollapsed
        case .rooms: !isRoomsCollapsed
        }
    }

    func toggleExpanded(_ section: ContactListSection) {
        switch section {
        case let .group(name):
            if collapsedGroups.contains(name) {
                collapsedGroups.remove(name)
            } else {
                collapsedGroups.insert(name)
            }
        case .pinned:
            isPinnedCollapsed.toggle()
        case .rooms:
            isRoomsCollapsed.toggle()
        }
    }

    private func saveCollapsedGroups() {
        collapsedGroupsStorage = collapsedGroups.jsonArray
    }

    private static func loadCollapsedGroups() -> Set<String> {
        Set(jsonArray: defaults.string(forKey: Keys.collapsedGroups) ?? "[]")
    }
}
