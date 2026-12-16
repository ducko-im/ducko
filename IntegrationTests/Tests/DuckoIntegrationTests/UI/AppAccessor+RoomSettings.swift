import ApplicationServices
import Foundation

/// A room's Settings window, opened from Contacts or by a join that creates the room, and pressing any window's
/// title-bar close button.
extension AppAccessor {
    /// The identifier of `roomJID`'s Settings window for Alice's account. The window always names its account.
    nonisolated static func roomSettingsWindow(_ roomJID: String) -> String {
        "room-settings-window-\(roomJID)|\(TestCredentials.alice.jid)"
    }

    /// Opens `roomJID`'s Settings window from its row's context menu in Contacts, and waits for it to load.
    func openRoomSettings(_ roomJID: String) async throws -> String {
        try await activateWindow(named: "Contacts")
        try await waitForElement(identifier: "room-row-\(roomJID)")
        try await rightClick(identifier: "room-row-\(roomJID)")
        try await contextMenuItem(title: "Room Settings…")
        return try await waitForRoomSettings(roomJID)
    }

    /// Waits for `roomJID`'s Settings window to finish loading, also when the load failed, then brings it to the front
    /// so its controls take presses. Returns the window's identifier.
    func waitForRoomSettings(_ roomJID: String, timeout: Duration = TestTimeout.event) async throws -> String {
        let window = Self.roomSettingsWindow(roomJID)
        try await waitForElement(identifier: window, timeout: timeout)
        try await waitForElement(identifier: "room-settings-content", timeout: timeout)
        try await raiseWindow(containing: window)
        return window
    }

    /// Switches the Settings window `window` to the tab titled `title`. The tabs publish their titles only as their
    /// descriptions, whichever picker style the system draws them in.
    func clickRoomSettingsTab(_ title: String, in window: String) async throws {
        let tabID = "\(window)/tab[\(title)]"
        try await retryOnStaleElement(identifier: window) {
            let container = try self.axDriver.resolveElement(identifier: window)
            guard let tab = self.axDriver.findDescendant(in: container, where: {
                self.axDriver.readAttribute($0, kAXDescriptionAttribute) as? String == title
            }) else {
                throw TestHarnessError.elementNotFound(identifier: tabID)
            }
            try self.axDriver.perform(action: kAXPressAction, on: tab, identifier: tabID)
        }
    }

    /// Presses the title bar's close button of the window holding `identifier`, as the user closing it does.
    func closeWindow(containing identifier: String) async throws {
        let buttonID = "\(identifier)/close-button"
        try await retryOnStaleElement(identifier: identifier) {
            let element = try self.axDriver.resolveElement(identifier: identifier)
            let window = self.axDriver.elementRole(of: element) == kAXWindowRole
                ? element
                : self.axDriver.findAncestor(from: element, role: kAXWindowRole)
            guard let window, let closeButton = self.axDriver.elementAttribute(window, kAXCloseButtonAttribute) else {
                throw TestHarnessError.elementNotFound(identifier: buttonID)
            }
            try self.axDriver.perform(action: kAXPressAction, on: closeButton, identifier: buttonID)
        }
    }
}
