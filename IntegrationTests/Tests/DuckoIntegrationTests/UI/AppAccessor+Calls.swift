import AppKit
import ApplicationServices
import Foundation

/// Calls: apps side by side, the ringing panel, the call's item in the menu bar with its popover, and the call's row in a
/// chat, read and driven through Accessibility.
extension AppAccessor {
    /// Runs `body` with an app for each of `profiles`, which seeding has prepared. They run side by side and quit together.
    /// Their calls send a tone and drawn pictures, and need no microphone and no camera.
    static func withCallApps<T: Sendable>(profiles: [String], _ body: sending ([AppAccessor]) async throws -> T) async throws -> T {
        await reapOrphanProcessesAndProfileDirs(keep: profiles)
        for profile in profiles {
            // Only its log tells whether an app's camera is on.
            UserDefaults(suiteName: directory(ofProfile: profile).appending(path: "Preferences").path)?.set("debug", forKey: "advancedLogLevel")
        }
        let apps = profiles.map { AppAccessor(profile: $0, settings: ["DUCKO_CALL_SYNTHETIC_MEDIA": "1"]) }
        do {
            for app in apps {
                try await app.launch(target: .contactList)
            }
            let result = try await body(apps)
            for app in apps {
                await app.terminate()
            }
            return result
        } catch {
            await holdOnFailure()
            for app in apps {
                await app.terminate()
            }
            throw error
        }
    }

    private static func directory(ofProfile profile: String) -> URL {
        URL.applicationSupportDirectory.appending(path: "Ducko-Dev-\(profile)")
    }

    /// Has `caller` call `callee`, who is signed in as bob and accepts. Returns once the call runs and both apps show it in
    /// the menu bar.
    static func connectCall(from caller: AppAccessor, to callee: AppAccessor) async throws {
        try await caller.waitForContactRow(TestCredentials.bob)
        try await callee.waitForContactRow(TestCredentials.alice)
        try await caller.openContactMenuOfferingCall(jid: TestCredentials.bob.jid)
        try await caller.contextMenuItem(identifier: "contact-context-call")
        try await callee.pressOnCallSurface(identifier: "incoming-call-accept")
        try await caller.waitForRunningTime()
        // Each app's item moves the other's, so a click before both are there can miss.
        for app in [caller, callee] {
            try await app.waitForCallMenuBarItem { $0.hasSuffix("seconds") }
        }
    }

    /// Waits until the log of an app that takes calls holds `text` `count` times.
    func waitForLog(_ text: String, count: Int) async throws {
        let log = Self.directory(ofProfile: profile).appending(path: "Logs/ducko.log")
        try await pollUntil(timeout: TestTimeout.uiElement) {
            try String(contentsOf: log, encoding: .utf8).ranges(of: text).count == count
        }
    }

    /// Halts the app, which then answers nobody until `resume()`. Reading it meanwhile only times out.
    func suspend() {
        if let pid = axDriver.pid { kill(pid, SIGSTOP) }
    }

    func resume() {
        if let pid = axDriver.pid { kill(pid, SIGCONT) }
    }

    // MARK: - Placing a Call

    /// Opens the context menu of `jid`'s row once it offers a call, and leaves it open. Opening the menu is what makes the
    /// app ask the contact's devices whether they take calls, so a menu that does not offer one yet is closed again.
    func openContactMenuOfferingCall(jid: String) async throws {
        let attempts = 8
        for attempt in 1 ... attempts {
            try await rightClick(identifier: "contact-row-\(jid)")
            let menu = try await waitForShownContextMenu()
            if axDriver.findDescendant(in: menu, role: kAXMenuItemRole, where: {
                self.axDriver.readAttribute($0, kAXIdentifierAttribute) as? String == "contact-context-call"
            }) != nil { return }
            _ = AXUIElementPerformAction(menu, kAXCancelAction as CFString)
            try await waitForContextMenuDismissed()
            if attempt < attempts { try await Task.sleep(for: .seconds(2)) }
        }
        throw TestHarnessError.elementNotFound(identifier: "context-menu/menu-item#contact-context-call")
    }

    // MARK: - The Row in the Chat

    /// Waits until the call placed or running here reads `status`, such as "Ringing…".
    func waitForCallStatus(_ status: String) async throws {
        try await waitForValue(status, identifier: "call-status", timeout: TestTimeout.call)
    }

    /// Waits until the call's row shows its running time, which it does once media flows. Accessibility reads it in words, such
    /// as "1 minute, 5 seconds".
    func waitForRunningTime() async throws {
        try await pollUntil(timeout: TestTimeout.call) {
            (try? self.axDriver.readValue(identifier: "call-status"))?.wholeMatch(of: /(\d+ \w+, )*\d+ \w+/) != nil
        }
    }

    /// Waits until the row of a call that ran gives its length, which it reads out like the running time before.
    func waitForLengthOfEndedCall(underIdentifier identifier: String) async throws {
        try await waitForAbsence(identifier: "call-status", timeout: TestTimeout.call)
        try await waitForText(/\d+ seconds?\b/, underIdentifier: identifier)
    }

    /// Waits until the texts under `identifier` hold a match of `pattern`.
    func waitForText(_ pattern: Regex<Substring>, underIdentifier identifier: String, timeout: Duration = TestTimeout.call) async throws {
        try await pollUntil(timeout: timeout) {
            guard let element = try? self.axDriver.resolveElement(identifier: identifier) else { return false }
            return self.hasText(pattern, in: element)
        }
    }

    /// Whether `element` or anything in it reads or is labelled with a match of `pattern`.
    private func hasText(_ pattern: Regex<Substring>, in element: AXUIElement) -> Bool {
        axDriver.findDescendant(in: element) { candidate in
            [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute].contains { attribute in
                (self.axDriver.readAttribute(candidate, attribute) as? String)?.firstMatch(of: pattern) != nil
            }
        } != nil
    }

    // MARK: - The Ringing Panel, the Popover and Alerts

    /// Waits for `identifier` in the ringing panel or the popover of the call's item in the menu bar.
    func waitForCallSurface(identifier: String) async throws {
        try await pollUntil(timeout: TestTimeout.call) { self.callSurfaceElement(identifier: identifier) != nil }
    }

    func waitForCallSurfaceAbsence(identifier: String) async throws {
        try await pollUntil(timeout: TestTimeout.call) { self.callSurfaceElement(identifier: identifier) == nil }
    }

    /// Waits until the texts of the ringing panel or the popover, `identifier`, hold a match of `pattern`.
    func waitForText(_ pattern: Regex<Substring>, inCallSurface identifier: String) async throws {
        try await pollUntil(timeout: TestTimeout.call) {
            self.callSurfaceElement(identifier: identifier).map { self.hasText(pattern, in: $0) } ?? false
        }
    }

    /// Presses the button `identifier` of the ringing panel or the popover once it is there.
    func pressOnCallSurface(identifier: String) async throws {
        try await waitForCallSurface(identifier: identifier)
        try await retryOnStaleElement(identifier: identifier) {
            guard let button = self.callSurfaceElement(identifier: identifier) else { throw TestHarnessError.elementNotFound(identifier: identifier) }
            try self.axDriver.perform(action: kAXPressAction, on: button, identifier: identifier)
        }
    }

    /// Clicks the button `identifier` of the ringing panel with the mouse once it is there, without bringing the app to the
    /// front first.
    func clickOnCallSurface(identifier: String) async throws {
        try await waitForCallSurface(identifier: identifier)
        try await clickWithMouse(callSurfaceElement(identifier: identifier), identifier: identifier)
    }

    /// Waits for an alert whose text holds a match of `pattern`.
    func waitForAlert(_ pattern: Regex<Substring>) async throws {
        try await pollUntil(timeout: TestTimeout.call) { self.roots().contains { self.hasText(pattern, in: $0) } }
    }

    private func callSurfaceElement(identifier: String) -> AXUIElement? {
        for root in roots() {
            if let match = axDriver.findDescendant(in: root, where: { self.axDriver.readAttribute($0, kAXIdentifierAttribute) as? String == identifier }) {
                return match
            }
        }
        return nil
    }

    /// The app's windows, and whatever else it shows outside the menu bar. A window that never has the keyboard can be
    /// missing from the list of windows.
    private func roots() -> [AXUIElement] {
        guard let pid = axDriver.pid else { return [] }
        let app = AXUIElementCreateApplication(pid)
        let windows = axDriver.readAttribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        let others = (axDriver.readAttribute(app, kAXChildrenAttribute) as? [AXUIElement] ?? []).filter { child in
            !windows.contains(child) && axDriver.elementRole(of: child) != kAXMenuBarRole
        }
        return windows + others
    }

    // MARK: - Sharing a Screen

    /// Whether the border of a shared display is on screen. Accessibility leaves that window out.
    var isDisplayBorderShown: Bool {
        guard let pid = axDriver.pid,
              let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[CFString: Any]] else { return false }
        return windows.contains { window in
            window[kCGWindowOwnerPID] as? pid_t == pid && (window[kCGWindowLayer] as? Int ?? 0) > 0
                && (window[kCGWindowBounds] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } == CGDisplayBounds(CGMainDisplayID())
        }
    }

    func waitForDisplayBorder(isShown: Bool) async throws {
        try await pollUntil(timeout: TestTimeout.call) { self.isDisplayBorderShown == isShown }
    }

    // MARK: - The Item in the Menu Bar

    /// The label of the call's item in the menu bar, such as "Call with Bob, 12 seconds". Nil while there is none.
    func callMenuBarItemLabel() -> String? {
        callMenuBarItem().flatMap { axDriver.segmentLabel(of: $0) }
    }

    /// Waits until the label of the call's item in the menu bar satisfies `condition`, and returns it.
    @discardableResult
    func waitForCallMenuBarItem(where condition: (String) -> Bool = { _ in true }) async throws -> String {
        var label: String?
        try await pollUntil(timeout: TestTimeout.call) {
            label = self.callMenuBarItemLabel()
            return label.map(condition) ?? false
        }
        return label ?? ""
    }

    func waitForCallMenuBarItemAbsence() async throws {
        try await pollUntil(timeout: TestTimeout.call) { self.callMenuBarItem() == nil }
    }

    /// Opens the popover of the call's item in the menu bar.
    func openCallPopover() async throws {
        // An accessibility press reports success and opens nothing while another app is in front.
        try await clickWithMouse(callMenuBarItem(), identifier: "call-menu-bar-item")
        try await waitForCallSurface(identifier: "call-popover")
    }

    /// Clicks `identifier` with the mouse, once its window is in front.
    func clickWithMouse(identifier: String) async throws {
        let element = try axDriver.resolveElement(identifier: identifier)
        _ = try await unoccludedCenter(of: element, identifier: identifier)
        try await clickWithMouse(element, identifier: identifier)
    }

    /// Waits until the window of the video has the keyboard, or no longer has it.
    func waitForVideoWindow(inFront isInFront: Bool) async throws {
        // Its title is the contact's name and the running time.
        try await pollUntil(timeout: TestTimeout.uiElement) { (self.focusedWindowTitle()?.contains(" – ") == true) == isInFront }
    }

    private func clickWithMouse(_ element: AXUIElement?, identifier: String) async throws {
        guard let element, var center = axDriver.elementCenter(of: element) else { throw TestHarnessError.elementNotFound(identifier: identifier) }
        // A new item in the menu bar can be read before it has reached its place.
        try await pollUntil(timeout: TestTimeout.uiElement) {
            self.axDriver.postMove(to: center)
            try await Task.sleep(for: .milliseconds(100))
            guard let newCenter = self.axDriver.elementCenter(of: element) else { throw TestHarnessError.elementNotFound(identifier: identifier) }
            defer { center = newCenter }
            return newCenter == center
        }
        axDriver.postClickPair(at: center, clickState: 1)
    }

    private func callMenuBarItem() -> AXUIElement? {
        guard let pid = axDriver.pid,
              let extras = axDriver.elementAttribute(AXUIElementCreateApplication(pid), kAXExtrasMenuBarAttribute) else { return nil }
        let items = axDriver.readAttribute(extras, kAXChildrenAttribute) as? [AXUIElement] ?? []
        return items.first { axDriver.segmentLabel(of: $0)?.hasPrefix("Call with ") == true }
    }
}
