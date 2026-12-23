import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics

/// The chat window, any window's title-bar close button, and whether controls and menu-bar items are enabled, read and
/// driven through Accessibility.
extension AppAccessor {
    /// Whether a menu-bar item exists and can be chosen.
    enum MenuBarItemState {
        case missing
        case disabled
        case enabled
    }

    /// Opens the chat window through New Chat and cancels the sheet, which leaves the chat window key. Its title is
    /// "Chat" only while it holds no tab.
    func makeChatWindowKey() async throws {
        try await pressKey(CGKeyCode(kVK_ANSI_N), modifiers: .maskCommand)
        try await waitForElement(identifier: "new-chat-jid-field")
        try await pressKey(CGKeyCode(kVK_Escape), modifiers: [])
        try await waitForSheetDismissed()
        try await pollUntil(timeout: TestTimeout.uiElement) { self.focusedWindowTitle() == "Chat" }
    }

    /// Opens a chat with `jid` through New Chat and waits for its tab.
    func openNewChat(with jid: String) async throws {
        try await pressKey(CGKeyCode(kVK_ANSI_N), modifiers: .maskCommand)
        try await waitForElement(identifier: "new-chat-jid-field")
        try await type(jid, intoIdentifier: "new-chat-jid-field")
        try await click(identifier: "start-chat-button")
        try await waitForElement(identifier: "chat-tab-\(jid)")
        try await waitForAbsence(identifier: "new-chat-jid-field")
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

    /// Whether the menu-bar item at `path`, its menu's title and then item titles, exists and is enabled. Only reads,
    /// like `windowTitles()`: it neither presses the item nor opens its menu. Retries and throws like
    /// `isEnabled(identifier:)`, so an item whose enabled state can't be read never reads as disabled.
    func menuBarItemState(path: [String]) async throws -> MenuBarItemState {
        let label = path.joined(separator: " ▸ ")
        return try await retryOnStaleElement(identifier: label) {
            guard let item = self.axDriver.findMenuBarItem(path: path) else { return .missing }
            return try self.readEnabled(item, identifier: label) ? .enabled : .disabled
        }
    }

    /// Whether the control with `identifier` is enabled. Retries like `value(identifier:)`. A control whose enabled
    /// state can't be read throws rather than reading as disabled.
    func isEnabled(identifier: String) async throws -> Bool {
        try await retryOnStaleElement(identifier: identifier) {
            try self.readEnabled(self.axDriver.resolveElement(identifier: identifier), identifier: identifier)
        }
    }

    /// Whether the `TaskButtonRow` primary button with `identifier` shows its action in progress, read as the button
    /// being disabled. A button disabled for another reason, such as an empty field, counts too, so ask once the form
    /// is filled in. Retries and throws like `isEnabled(identifier:)`.
    func isInProgress(identifier: String) async throws -> Bool {
        try await retryOnStaleElement(identifier: identifier) {
            try !self.readEnabled(self.axDriver.resolveElement(identifier: identifier), identifier: identifier)
        }
    }

    /// The role, label, enabled state and raw value of the `TaskButtonRow` primary button with `identifier`, and whether
    /// a busy indicator sits inside it. The value is read without the title fallback `value(identifier:)` takes.
    func taskButtonState(identifier: String) async throws -> TaskButtonState {
        try await retryOnStaleElement(identifier: identifier) {
            let element = try self.axDriver.resolveElement(identifier: identifier)
            return try TaskButtonState(
                role: self.axDriver.elementRole(of: element),
                label: self.axDriver.segmentLabel(of: element),
                isEnabled: self.readEnabled(element, identifier: identifier),
                value: self.axDriver.readAttribute(element, kAXValueAttribute) as? String,
                hasBusyIndicator: self.axDriver.findDescendant(in: element, role: kAXBusyIndicatorRole, where: { _ in true }) != nil
            )
        }
    }

    struct TaskButtonState: Equatable {
        let role: String?
        let label: String?
        let isEnabled: Bool
        let value: String?
        let hasBusyIndicator: Bool
    }

    /// Reads `element`'s AXEnabled. A failed read throws `elementNotFound`, as `AXDriver.readValue` does, since a stale
    /// element fails it and `retryOnStaleElement` retries that.
    private func readEnabled(_ element: AXUIElement, identifier: String) throws -> Bool {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &value)
        if err == .apiDisabled { throw TestHarnessError.axTrustMissing }
        guard err == .success, let isEnabled = value as? Bool else {
            throw TestHarnessError.elementNotFound(identifier: identifier)
        }
        return isEnabled
    }
}
