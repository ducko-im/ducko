import ApplicationServices
import Carbon.HIToolbox
import Foundation
import Testing

extension DuckoIntegrationTests.UILayer {
    struct UIPreferencesTests {
        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `cmd plus comma opens the preferences window`() async throws {
            try await UISeededApp.withSeededApp { app in
                try await app.waitForElement(identifier: "contact-list", timeout: TestTimeout.uiElement)
                try await app.pressKey(CGKeyCode(kVK_ANSI_Comma), modifiers: .maskCommand)
                try await app.waitForElement(
                    identifier: "preferences-window",
                    timeout: TestTimeout.uiElement
                )
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `accounts tab lists the seeded JID`() async throws {
            try await UISeededApp.withSeededApp { app in
                try await app.waitForElement(identifier: "contact-list", timeout: TestTimeout.uiElement)
                try await app.pressKey(CGKeyCode(kVK_ANSI_Comma), modifiers: .maskCommand)
                try await app.waitForElement(
                    identifier: "preferences-window",
                    timeout: TestTimeout.uiElement
                )

                try await app.clickTab(title: "Accounts", identifier: "preferences-window")

                let alice = TestCredentials.alice
                let aliceVisible = try await app.containsDescendant(
                    role: kAXStaticTextRole as String,
                    withSubstring: alice.jid,
                    underIdentifier: "preferences-window"
                )
                #expect(aliceVisible)
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `the Add Account sheet opens from the account list and Escape closes it`() async throws {
            try await UISeededApp.withSeededApp { app in
                try await app.waitForElement(identifier: "contact-list", timeout: TestTimeout.uiElement)
                try await app.pressKey(CGKeyCode(kVK_ANSI_Comma), modifiers: .maskCommand)
                try await app.waitForElement(identifier: "preferences-window", timeout: TestTimeout.uiElement)
                try await app.clickTab(title: "Accounts", identifier: "preferences-window")

                try await app.click(identifier: "account-add-button")
                try await app.waitForElement(identifier: "sso-sign-in-button", timeout: TestTimeout.uiElement)
                try await app.pressKey(CGKeyCode(kVK_Escape), modifiers: [])
                try await app.waitForSheetDismissed()
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `an account moves up through its row's context menu`() async throws {
            let other = "ducko-order-\(UUID().uuidString.prefix(8).lowercased())@example.com"
            try await UISeededApp.withSeededApp(alsoSeeding: [other]) { app in
                try await app.waitForElement(identifier: "contact-list", timeout: TestTimeout.uiElement)
                try await app.pressKey(CGKeyCode(kVK_ANSI_Comma), modifiers: .maskCommand)
                try await app.waitForElement(identifier: "preferences-window", timeout: TestTimeout.uiElement)
                try await app.clickTab(title: "Accounts", identifier: "preferences-window")
                try await app.waitForElement(identifier: "account-row-\(other)", timeout: TestTimeout.uiElement)
                // The list holds two rows, so the last row's identifier tells their order.
                let lastRow = { try await app.lastIdentifier(matchingPrefix: "account-row-", underIdentifier: "preferences-window") }
                #expect(try await lastRow() == "account-row-\(other)")

                try await app.rightClick(identifier: "account-row-\(other)")
                try await app.contextMenuItem(title: "Move Up")

                let aliceRow = "account-row-\(TestCredentials.alice.jid)"
                let deadline = ContinuousClock.now.advanced(by: TestTimeout.uiElement)
                while try await lastRow() != aliceRow, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(100))
                }
                #expect(try await lastRow() == aliceRow)
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `accounts detail pane lists the Actions menu and opens each non-destructive sheet`() async throws {
            try await UISeededApp.withSeededApp { app in
                // Gate on a connected account before opening prefs so the detail
                // pane's `isConnected`-gated Actions menu renders. Wait on Bob (a
                // roster contact with a `contact-row-` element) rather than Alice:
                // Alice is the seeded self account and has no roster row of her
                // own, so `waitForContactRow(.alice)` would time out.
                try await app.waitForContactRow(TestCredentials.bob)

                try await app.pressKey(CGKeyCode(kVK_ANSI_Comma), modifiers: .maskCommand)
                try await app.waitForElement(identifier: "preferences-window", timeout: TestTimeout.uiElement)
                try await app.clickTab(title: "Accounts", identifier: "preferences-window")

                // Select the seeded account's row so the detail pane renders.
                let alice = TestCredentials.alice
                try await app.selectListRow(containingSubstring: alice.jid, underIdentifier: "preferences-window")

                // The Actions pull-down renders only while connected.
                try await app.waitForElement(identifier: "account-actions-menu", timeout: TestTimeout.uiElement)
                // Unregister is only read, never pressed: accepting its confirmation would unregister the fixture account from the server.
                let actionTitles = try await app.menuItemTitles(identifier: "account-actions-menu")
                #expect(actionTitles == [
                    "Connection Info…", "Server Info…", "Blocked Contacts…", "",
                    "Change Password…", "Check Registration…", "",
                    "Unregister Account…"
                ])

                try await Self.openAndEscapeAccountSheet("Change Password…", settledOn: "new-password-field", in: app)

                // Server Info, Blocked Contacts and Check Registration all fetch on appear,
                // so their sheet containers mount while the request is still in flight. Wait
                // on an element only the settled states render. What the server
                // answers is not asserted — every settled state is a pass.
                try await Self.openAndEscapeAccountSheet("Server Info…", settledOn: "server-info-content", in: app)

                try await Self.openAndEscapeAccountSheet("Blocked Contacts…", settledOn: "blocked-contacts-content", in: app)

                try await Self.openAndEscapeAccountSheet("Check Registration…", settledOn: "registration-form-content", in: app)

                try await app.pressMenuItem(title: "Connection Info…", identifier: "account-actions-menu")
                try await app.waitForElement(identifier: "cipherSuite", timeout: TestTimeout.uiElement)
                let cipherUnavailable = try await app.containsDescendant(
                    role: kAXStaticTextRole as String,
                    withSubstring: "Not available",
                    underIdentifier: "cipherSuite"
                )
                #expect(cipherUnavailable)
                try await app.waitForElement(identifier: "tlsVersion", timeout: TestTimeout.uiElement)
                try await app.waitForElement(identifier: "certFingerprint", timeout: TestTimeout.uiElement)
                try await app.clickSheetButton(label: "Done")
                try await app.waitForSheetDismissed()

                try await app.pressMenuItem(title: "Connection Info…", identifier: "account-actions-menu")
                try await app.waitForElement(identifier: "cipherSuite", timeout: TestTimeout.uiElement)
                try await app.pressKey(CGKeyCode(kVK_Escape), modifiers: [])
                try await app.waitForSheetDismissed()

                try await app.pressMenuItem(title: "Connection Info…", identifier: "account-actions-menu")
                try await app.waitForElement(identifier: "cipherSuite", timeout: TestTimeout.uiElement)
                try await app.activateWindow(named: "Contacts")
                try await app.pickPopUpItem(title: "Offline", identifier: "status-picker")
                try await app.waitForDescendantButton(label: "Connect", underIdentifier: "preferences-window")
                try await app.waitForSheetDismissed()
                try await app.waitForAbsence(identifier: "account-actions-menu")
            }
        }

        @MainActor private static func openAndEscapeAccountSheet(_ title: String, settledOn identifier: String, in app: AppAccessor) async throws {
            try await app.pressMenuItem(title: title, identifier: "account-actions-menu")
            try await app.waitForElement(identifier: identifier, timeout: TestTimeout.uiElement)
            try await app.pressKey(CGKeyCode(kVK_Escape), modifiers: [])
            try await app.waitForSheetDismissed()
        }
    }
}
