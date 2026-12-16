import ApplicationServices
import Carbon.HIToolbox
import Foundation
import Testing

extension DuckoIntegrationTests.UILayer {
    struct UIContactInfoTests {
        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `chat header info button opens the Contact Info window`() async throws {
            try await UISeededApp.withSeededApp { app in
                let bob = TestCredentials.bob
                try await app.waitForContactRow(bob)
                try await app.doubleClick(identifier: "contact-row-\(bob.jid)")
                try await app.waitForElement(identifier: "message-field", timeout: TestTimeout.uiElement)

                try await app.click(identifier: "contact-info-button")
                try await app.waitForElement(identifier: "contact-info-window", timeout: TestTimeout.uiElement)
                // The Status row proves the In Your Contacts section rendered for the resolved contact.
                try await app.waitForElement(identifier: "contact-info-status", timeout: TestTimeout.uiElement)
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `contact context Get Info opens the Contact Info window`() async throws {
            try await UISeededApp.withSeededApp { app in
                let bob = TestCredentials.bob
                try await app.waitForContactRow(bob)
                try await app.rightClick(identifier: "contact-row-\(bob.jid)")
                try await app.contextMenuItem(title: "Get Info")
                try await app.waitForElement(identifier: "contact-info-window", timeout: TestTimeout.uiElement)
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `bottom tab bar retains a draft across tab switches`() async throws {
            try await UISeededApp.withSeededApp { app in
                let bob = TestCredentials.bob
                let carol = TestCredentials.carol
                let draft = "half typed message"

                // Open bob's chat — its tab appears in the bottom tab bar.
                try await app.waitForContactRow(bob)
                try await app.doubleClick(identifier: "contact-row-\(bob.jid)")
                try await app.waitForElement(identifier: "chat-tab-bar", timeout: TestTimeout.uiElement)
                try await app.waitForElement(identifier: "chat-tab-\(bob.jid)", timeout: TestTimeout.uiElement)

                // Type a draft into bob's composer but don't send it.
                try await app.clearAndType(draft, intoIdentifier: "message-field")

                // Open a second chat via New Chat (⌘N) so the draft tab stays open.
                try await app.pressKey(CGKeyCode(kVK_ANSI_N), modifiers: .maskCommand)
                try await app.waitForElement(identifier: "new-chat-jid-field", timeout: TestTimeout.uiElement)
                try await app.type(carol.jid, intoIdentifier: "new-chat-jid-field")
                try await app.click(identifier: "start-chat-button")
                try await app.waitForElement(identifier: "chat-tab-\(carol.jid)", timeout: TestTimeout.uiElement)

                // Switching back to bob's tab must restore the retained draft, not reset it.
                try await app.click(identifier: "chat-tab-\(bob.jid)")
                try await app.waitForValue(draft, identifier: "message-field")
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `Contact Info shows the address of a contact without a name once`() async throws {
            let contactJID = Self.unusedContactJID()
            try await UISeededApp.withSeededApp { app in
                try await app.waitForContactRow(TestCredentials.bob)
                try await CLIProcess.withProcess { cli in
                    try await cli.seedAccount(TestCredentials.alice)
                    await cli.addCleanup { _ = try? await cli.run(["roster", "remove", contactJID]) }
                    try #require(try await cli.run(["roster", "add", contactJID]).exitCode == 0)

                    let row = "contact-row-\(contactJID)"
                    try await app.waitForElement(identifier: row, timeout: TestTimeout.event)
                    try await app.rightClick(identifier: row)
                    try await app.contextMenuItem(identifier: "contact-context-get-info")
                    try await app.waitForElement(identifier: "contact-info-window", timeout: TestTimeout.uiElement)
                    try await app.waitForDescendant(role: kAXStaticTextRole, withSubstring: contactJID, underIdentifier: "contact-info-window")
                    #expect(try await app.countDescendants(role: kAXStaticTextRole, withText: contactJID, underIdentifier: "contact-info-window") == 1)
                }
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `Rename opens Contact Info in edit mode and Done saves the name`() async throws {
            let contactJID = Self.unusedContactJID()
            let newName = "Renamed \(UUID().uuidString.prefix(4))"
            try await UISeededApp.withSeededApp { app in
                try await app.waitForContactRow(TestCredentials.bob)
                // A second client of Alice's account adds the contact and later reads the saved name from the server.
                try await CLIProcess.withProcess { cli in
                    try await cli.seedAccount(TestCredentials.alice)
                    await cli.addCleanup { _ = try? await cli.run(["roster", "remove", contactJID]) }
                    let added = try await cli.run(["roster", "add", contactJID, "--name", "Before"])
                    try #require(added.exitCode == 0)

                    let row = "contact-row-\(contactJID)"
                    try await app.waitForElement(identifier: row, timeout: TestTimeout.event)
                    try await app.rightClick(identifier: row)
                    try await app.contextMenuItem(title: "Rename…")
                    try await app.waitForElement(identifier: "contact-info-name-field")
                    #expect(try await app.value(identifier: "contact-info-name-field") == "Before")

                    try await app.clearAndType(newName, intoIdentifier: "contact-info-name-field")
                    try await app.click(identifier: "contact-info-edit")
                    // Editing ends once the server confirms the save.
                    try await app.waitForAbsence(identifier: "contact-info-name-field", timeout: TestTimeout.event)

                    let record = try await cli.rosterRecord(of: contactJID)
                    #expect(record["name"] == newName)
                }
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `with the chat window key, Bookmarks and Join Room open their windows, the View menu keeps its options and My Profile opens one window for the account`() async throws {
            try await UISeededApp.withSeededApp { app in
                try await app.waitForContactRow(TestCredentials.bob)

                try await app.makeChatWindowKey()
                try await app.pressKey(CGKeyCode(kVK_ANSI_B), modifiers: [.maskCommand, .maskShift])
                try await app.waitForElement(identifier: "bookmarks-window")

                try await app.makeChatWindowKey()
                try await app.pressKey(CGKeyCode(kVK_ANSI_N), modifiers: [.maskCommand, .maskShift])
                try await app.waitForElement(identifier: "join-room-window")
                try await app.pressKey(CGKeyCode(kVK_Escape), modifiers: [])
                try await app.waitForAbsence(identifier: "join-room-window")

                try await app.makeChatWindowKey()
                #expect(try await app.menuBarItemState(path: ["View", "Sort Contacts"]) == .enabled)
                #expect(try await app.menuBarItemState(path: ["View", "Hide Offline Contacts"]) == .enabled)

                let profileWindow = "profile-window|\(TestCredentials.alice.jid)"
                try await app.clickMenuItem(title: "My Profile…")
                try await app.waitForElement(identifier: profileWindow)
                let profileTitle = try #require(await app.focusedWindowTitle())
                let windowCount = await app.windowTitles().count

                // A second My Profile… for the same account brings its window forward instead of opening another.
                try await app.makeChatWindowKey()
                try await app.clickMenuItem(title: "My Profile…")
                try await Self.waitForFocusedWindow(profileTitle, in: app)
                #expect(await app.windowTitles().count == windowCount)

                try await app.click(identifier: "profile-cancel-button")
                try await app.waitForAbsence(identifier: profileWindow)
                // The window that was key before My Profile opened has the keyboard again.
                try await Self.waitForFocusedWindow("Chat", in: app)

                // Save publishes an edit and closes the window.
                try await CLIProcess.withProcess { cli in
                    try await cli.seedAccount(TestCredentials.alice)
                    let originalName = try await Self.ownFullName(cli: cli)
                    // A server without a fixture reset keeps the vCard, so the name goes back the same way.
                    await cli.addCleanup {
                        try? await Self.saveFullName(originalName ?? "", in: app, profileWindow: profileWindow)
                    }
                    try await Self.saveFullName("Alice Saved", in: app, profileWindow: profileWindow)
                    #expect(try await Self.ownFullName(cli: cli) == "Alice Saved")
                }
            }
        }

        /// Opens My Profile, enters `name` as the full name once the profile has loaded, and saves, which closes the
        /// window.
        private static func saveFullName(_ name: String, in app: AppAccessor, profileWindow: String) async throws {
            try await app.clickMenuItem(title: "My Profile…")
            try await app.waitForElement(identifier: profileWindow)
            // Save stays disabled until the profile has loaded.
            try await app.pollUntil(timeout: TestTimeout.connect) { try await app.isEnabled(identifier: "profile-save-button") }
            try await app.clearAndType(name, intoIdentifier: "profile-fullname-field")
            try await app.click(identifier: "profile-save-button")
            try await app.waitForAbsence(identifier: profileWindow, timeout: TestTimeout.connect)
        }

        /// The full name of Alice's published vCard.
        @MainActor private static func ownFullName(cli: CLIProcess) async throws -> String? {
            let output = try await cli.run(["profile", "--output", "json"])
            try #require(output.exitCode == 0)
            return try output.jsonRecords().first { $0["type"] == "profile" }?["full_name"]
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `choosing Add Contact twice leaves one Add Contact window`() async throws {
            try await UISeededApp.withSeededApp { app in
                try await app.waitForContactRow(TestCredentials.bob)
                try await app.pressKey(CGKeyCode(kVK_ANSI_D), modifiers: .maskCommand)
                try await app.waitForElement(identifier: "add-contact-window")

                try await app.raiseWindow(containing: "contact-list")
                try await Self.waitForFocusedWindow("Contacts", in: app)
                try await app.pressKey(CGKeyCode(kVK_ANSI_D), modifiers: .maskCommand)
                // The second choice brings the open window forward.
                try await Self.waitForFocusedWindow("Add Contact", in: app)
                // A second window would take a moment to open.
                try await Task.sleep(for: .seconds(1))
                #expect(await app.windowTitles().filter { $0 == "Add Contact" }.count == 1)

                try await app.pressKey(CGKeyCode(kVK_Escape), modifiers: [])
                try await app.waitForAbsence(identifier: "add-contact-window")
            }
        }

        /// SwiftUI shows a closed window again where it was, so the window places itself beside Contacts on every open.
        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `Add Contact opens beside Contacts again after Contacts has moved`() async throws {
            try await UISeededApp.withSeededApp { app in
                try await app.waitForContactRow(TestCredentials.bob)
                try await app.pressKey(CGKeyCode(kVK_ANSI_D), modifiers: .maskCommand)
                try await app.waitForElement(identifier: "add-contact-window")
                try await Self.expectBesideContacts("add-contact-window", in: app)
                // A draft left in the window when it closes must not come back with it.
                try await app.clearAndType(Self.unusedContactJID(), intoIdentifier: "add-contact-jid-field")
                try await app.pressKey(CGKeyCode(kVK_Escape), modifiers: [])
                try await app.waitForAbsence(identifier: "add-contact-window")

                // Far enough that the window shown again at its old place would be neither beside nor top-aligned.
                let contacts = try #require(try await app.windowFrame(containing: "contact-list"))
                let target = CGPoint(x: contacts.minX + 200, y: contacts.minY + 80)
                try await app.moveWindow(containing: "contact-list", to: target)
                let deadline = ContinuousClock.now.advanced(by: TestTimeout.uiElement)
                var moved = try await app.windowFrame(containing: "contact-list")
                while !Self.isNear(moved?.origin, target), ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(100))
                    moved = try await app.windowFrame(containing: "contact-list")
                }
                try #require(Self.isNear(moved?.origin, target), "Contacts did not move to \(target), it is at \(String(describing: moved))")

                try await app.raiseWindow(containing: "contact-list")
                try await app.pressKey(CGKeyCode(kVK_ANSI_D), modifiers: .maskCommand)
                try await app.waitForElement(identifier: "add-contact-window")
                try await Self.expectBesideContacts("add-contact-window", in: app)
                #expect(try await app.value(identifier: "add-contact-jid-field") ?? "" == "")

                try await app.pressKey(CGKeyCode(kVK_Escape), modifiers: [])
                try await app.waitForAbsence(identifier: "add-contact-window")
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `Get Info needs a selected row again after Contacts is closed and reopened`() async throws {
            try await UISeededApp.withSeededApp { app in
                let bob = TestCredentials.bob
                let getInfo = ["Contact", "Get Info"]
                try await app.waitForContactRow(bob)
                try await app.selectRow(identifier: "contact-row-\(bob.jid)")
                try await Self.waitForMenuBarItem(getInfo, toBe: .enabled, in: app)

                try await app.raiseWindow(containing: "contact-list")
                try await app.clickMenuItem(title: "Hide Contact List")
                try await app.waitForAbsence(identifier: "contact-list")
                try await app.clickMenuItem(title: "Show Contact List")
                try await app.waitForElement(identifier: "contact-row-\(bob.jid)")
                try await Self.waitForFocusedWindow("Contacts", in: app)
                // Gives a selection carried over from the closed window time to reach the menu.
                try await Task.sleep(for: .seconds(1))
                #expect(try await app.menuBarItemState(path: getInfo) == .disabled)

                try await app.selectRow(identifier: "contact-row-\(bob.jid)")
                try await Self.waitForMenuBarItem(getInfo, toBe: .enabled, in: app)
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted,
            "Ducko.app missing or AX trust not granted"
        ))
        @MainActor func `with no account configured, Add Contact, Join Room and Bookmarks are disabled`() async throws {
            let profile = "inttest-ui-\(UUID().uuidString.prefix(8))"
            try await AppAccessor.withAppAccessor(profile: profile, target: .welcome) { app in
                // New Chat needs no account, so finding it enabled shows the menu reads work.
                try await Self.waitForMenuBarItem(["File", "New Chat"], toBe: .enabled, in: app)
                #expect(try await app.menuBarItemState(path: ["Contact", "Add Contact…"]) == .disabled)
                #expect(try await app.menuBarItemState(path: ["File", "Join Room…"]) == .disabled)
                #expect(try await app.menuBarItemState(path: ["File", "Bookmarks…"]) == .disabled)
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `with Contacts closed, creating a room from Join Room reopens Contacts with Room Settings`() async throws {
            let roomJID = "inttest-ui-\(UUID().uuidString.prefix(8).lowercased())@\(TestCredentials.mucService)"
            try await UISeededApp.withSeededApp { app in
                try await app.waitForContactRow(TestCredentials.bob)
                try await app.raiseWindow(containing: "contact-list")
                try await app.clickMenuItem(title: "Hide Contact List")
                try await app.waitForAbsence(identifier: "contact-list")

                try await app.clickMenuItem(title: "Join Room…")
                try await app.waitForElement(identifier: "join-room-window")
                try await app.type(roomJID, intoIdentifier: "room-jid-field")
                try await app.type("alice", intoIdentifier: "room-nickname-field")
                try await app.click(identifier: "join-room-button")
                try await app.waitForElement(identifier: "message-field", timeout: TestTimeout.connect)

                try await app.waitForElement(identifier: "contact-list")
                try await app.waitForElement(identifier: "room-settings-view")
                // Saving the configuration unlocks the new room. The chat window may be key, so Contacts comes forward
                // first, as for any sheet button press.
                try await app.activateWindow(named: "Contacts")
                try await app.clickSheetButton(label: "Save")
                try await app.waitForSheetDismissed()
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `Add Contact with New Group creates the contact in that group`() async throws {
            let contactJID = Self.unusedContactJID()
            let group = "Group \(UUID().uuidString.prefix(6))"
            try await UISeededApp.withSeededApp { app in
                try await app.waitForContactRow(TestCredentials.bob)
                // A second client of Alice's account reads the contact's group from the server.
                try await CLIProcess.withProcess { cli in
                    try await cli.seedAccount(TestCredentials.alice)
                    await cli.addCleanup { _ = try? await cli.run(["roster", "remove", contactJID]) }

                    try await app.pressKey(CGKeyCode(kVK_ANSI_D), modifiers: .maskCommand)
                    try await app.waitForElement(identifier: "add-contact-window")
                    try await app.clearAndType(contactJID, intoIdentifier: "add-contact-jid-field")
                    try await app.pickPopUpItem(title: "New Group…", identifier: "add-contact-group-picker")
                    try await app.waitForElement(identifier: "add-contact-new-group-field")
                    try await app.clearAndType(group, intoIdentifier: "add-contact-new-group-field")
                    try await app.click(identifier: "add-contact-button")
                    try await app.waitForAbsence(identifier: "add-contact-window", timeout: TestTimeout.event)

                    #expect(try await cli.rosterRecord(of: contactJID)["groups"] == group)
                }
            }
        }

        // MARK: - Helpers

        /// An address on the test server that no account holds and no roster lists.
        private static func unusedContactJID() -> String {
            "inttest-\(UUID().uuidString.prefix(8).lowercased())@\(TestCredentials.testServerDomain)"
        }

        /// Waits until the window holding `identifier` sits top-aligned with Contacts, 12 points to its right or
        /// left, as `BesideContactsPlacement` lays it out.
        @MainActor private static func expectBesideContacts(_ identifier: String, in app: AppAccessor) async throws {
            let gap: CGFloat = 12
            let deadline = ContinuousClock.now.advanced(by: TestTimeout.uiElement)
            var window: CGRect?
            var contacts: CGRect?
            repeat {
                window = try await app.windowFrame(containing: identifier)
                contacts = try await app.windowFrame(containing: "contact-list")
                if let window, let contacts {
                    let isTopAligned = abs(window.minY - contacts.minY) <= 1
                    let isRight = abs(window.minX - (contacts.maxX + gap)) <= 1
                    let isLeft = abs(window.maxX - (contacts.minX - gap)) <= 1
                    if isTopAligned, isRight || isLeft { return }
                }
                try await Task.sleep(for: .milliseconds(100))
            } while ContinuousClock.now < deadline
            Issue.record("\(identifier) is at \(String(describing: window)), not beside Contacts at \(String(describing: contacts))")
        }

        private static func isNear(_ point: CGPoint?, _ target: CGPoint) -> Bool {
            guard let point else { return false }
            return abs(point.x - target.x) <= 1 && abs(point.y - target.y) <= 1
        }

        @MainActor private static func waitForFocusedWindow(_ title: String, in app: AppAccessor) async throws {
            let deadline = ContinuousClock.now.advanced(by: TestTimeout.uiElement)
            while await app.focusedWindowTitle() != title, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            let focused = await app.focusedWindowTitle()
            try #require(focused == title)
        }

        @MainActor private static func waitForMenuBarItem(
            _ path: [String], toBe state: AppAccessor.MenuBarItemState, in app: AppAccessor
        ) async throws {
            let deadline = ContinuousClock.now.advanced(by: TestTimeout.uiElement)
            while try await app.menuBarItemState(path: path) != state, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            let reached = try await app.menuBarItemState(path: path)
            try #require(reached == state, "\(path.joined(separator: " ▸ "))")
        }
    }
}
