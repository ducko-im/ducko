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
        @MainActor func `accounts tab lists the seeded account and its detail shows the full address`() async throws {
            try await UISeededApp.withSeededApp { app in
                try await app.waitForElement(identifier: "contact-list", timeout: TestTimeout.uiElement)
                let alice = TestCredentials.alice
                try await Self.openAccountDetail(alice.jid, in: app)

                try await app.waitForDescendant(
                    role: kAXStaticTextRole as String,
                    withSubstring: alice.jid,
                    underIdentifier: "preferences-window"
                )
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
        @MainActor func `accounts detail opens Connection Info and Blocked Contacts and shows the server contact`() async throws {
            try await UISeededApp.withSeededApp { app in
                // Gate on a connected account before opening prefs so the detail's connection-gated controls are
                // enabled. Wait on Bob (a roster contact with a `contact-row-` element) rather than Alice: Alice is the
                // seeded self account and has no roster row of her own.
                try await app.waitForContactRow(TestCredentials.bob)
                try await Self.openAccountDetail(TestCredentials.alice.jid, in: app)

                // The Server contact row looks the address up once the account is connected, and shows a spinner until
                // the server answers.
                let serverContact = "admin@\(TestCredentials.testServerDomain)"
                try await app.pollUntil(timeout: TestTimeout.event) {
                    try await app.rowValue(label: "Server contact", underIdentifier: "preferences-window") == serverContact
                }

                try await app.waitForAbsence(identifier: "account-actions-menu")
                try await app.waitForAbsence(identifier: "account-edit-button")
                #expect(try await !app.hasDescendantButton(label: "Check Registration…", underIdentifier: "preferences-window"))

                try await Self.openAndEscapeAccountSheet("account-change-password-button", settledOn: "new-password-field", in: app)
                // Blocked Contacts fetches on appear, so its sheet mounts while the request is still in flight. Wait on
                // an element only the settled states render.
                try await Self.openAndEscapeAccountSheet("account-blocked-manage-button", settledOn: "blocked-contacts-content", in: app)

                try await app.click(identifier: "account-connection-details-button")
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

                try await Self.openAndEscapeAccountSheet("account-connection-details-button", settledOn: "cipherSuite", in: app)

                // Going offline closes Connection Info, whose TLS details are gone, and takes Details… away.
                try await app.click(identifier: "account-connection-details-button")
                try await app.waitForElement(identifier: "cipherSuite", timeout: TestTimeout.uiElement)
                try await app.activateWindow(named: "Contacts")
                try await app.pickPopUpItem(title: "Offline", identifier: "status-picker")
                try await app.waitForDescendantButton(label: "Connect", underIdentifier: "preferences-window")
                try await app.waitForSheetDismissed()
                try await app.waitForAbsence(identifier: "account-connection-details-button")
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `an account setting applies in place`() async throws {
            try await UISeededApp.withSeededApp { app in
                try await app.waitForContactRow(TestCredentials.bob)
                let alice = TestCredentials.alice.jid
                try await Self.openAccountDetail(alice, in: app)

                // Require encryption saves at once, which the CLI confirms by reading the same profile's store.
                try await app.expandSection(headerIdentifier: "account-advanced-section", revealing: "requireTLSToggle")
                let requiredTLS = try await Self.storedRequireTLS(of: alice, in: app)
                try await app.click(identifier: "requireTLSToggle")
                try await app.pollUntil(timeout: TestTimeout.event) { try await Self.storedRequireTLS(of: alice, in: app) == !requiredTLS }

                // The CLI's account list leaves Connect when Ducko opens out, so Preferences reads it back: reopening
                // it reloads the accounts from the store.
                let connectsOnLaunch = try await app.isOn(identifier: "account-connect-on-launch-toggle")
                try await app.click(identifier: "account-connect-on-launch-toggle")
                try await app.pollUntil(timeout: TestTimeout.uiElement) { try await app.isOn(identifier: "account-connect-on-launch-toggle") == !connectsOnLaunch }
                try await Self.reopenAccountDetail(alice, in: app)
                #expect(try await app.isOn(identifier: "account-connect-on-launch-toggle") == !connectsOnLaunch)
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `typing a display name and selecting another account saves it`() async throws {
            let other = "ducko-name-\(UUID().uuidString.prefix(8).lowercased())@example.com"
            try await UISeededApp.withSeededApp(alsoSeeding: [other]) { app in
                try await app.waitForElement(identifier: "contact-list", timeout: TestTimeout.uiElement)
                let alice = TestCredentials.alice.jid
                try await Self.openAccountDetail(alice, in: app)

                let name = "Alice \(UUID().uuidString.prefix(4))"
                try await app.replaceText(name, intoIdentifier: "account-display-name-field")
                // Selecting the other account rebuilds the detail, and the outgoing detail commits the name it holds.
                try await app.selectRow(identifier: "account-row-\(other)")

                try await Self.reopenAccountDetail(alice, in: app)
                try await app.waitForValue(name, identifier: "account-display-name-field")
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `Advanced says changes apply next time while connected`() async throws {
            let note = "Changes apply the next time this account signs in."
            try await UISeededApp.withSeededApp { app in
                try await app.waitForContactRow(TestCredentials.bob)
                try await Self.openAccountDetail(TestCredentials.alice.jid, in: app)
                // Presses the header itself, where `expandSection` prefers its disclosure triangle.
                try await app.waitForElement(identifier: "account-advanced-section")
                #expect(try await app.role(identifier: "account-advanced-section") == kAXHeadingRole as String)
                try await app.click(identifier: "account-advanced-section")
                try await app.waitForElement(identifier: "requireTLSToggle")

                try await app.waitForDescendant(role: kAXStaticTextRole as String, withSubstring: note, underIdentifier: "preferences-window")

                try await app.activateWindow(named: "Contacts")
                try await app.pickPopUpItem(title: "Offline", identifier: "status-picker")
                try await app.pollUntil(timeout: TestTimeout.event) {
                    try await !app.containsDescendant(role: kAXStaticTextRole as String, withSubstring: note, underIdentifier: "preferences-window")
                }
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `the account list row shows status`() async throws {
            try await UISeededApp.withSeededApp { app in
                try await app.waitForContactRow(TestCredentials.bob)
                let row = "account-row-\(TestCredentials.alice.jid)"
                try await Self.openAccountDetail(TestCredentials.alice.jid, in: app)

                // The row combines its texts into one accessibility element, a static text whose value carries the status.
                try await app.pollUntil(timeout: TestTimeout.event) { try await app.value(identifier: row)?.contains("Connected") == true }

                try await app.activateWindow(named: "Contacts")
                try await app.pickPopUpItem(title: "Offline", identifier: "status-picker")
                try await app.pollUntil(timeout: TestTimeout.event) { try await app.value(identifier: row)?.contains("Offline") == true }
            }
        }

        // MARK: - Helpers

        /// Opens Preferences on Accounts and selects `jid`'s account, whose detail then shows.
        @MainActor private static func openAccountDetail(_ jid: String, in app: AppAccessor) async throws {
            try await app.pressKey(CGKeyCode(kVK_ANSI_Comma), modifiers: .maskCommand)
            try await app.waitForElement(identifier: "preferences-window", timeout: TestTimeout.uiElement)
            try await app.clickTab(title: "Accounts", identifier: "preferences-window")
            try await app.waitForElement(identifier: "account-row-\(jid)", timeout: TestTimeout.uiElement)
            try await app.selectRow(identifier: "account-row-\(jid)")
            try await app.waitForElement(identifier: "account-display-name-field", timeout: TestTimeout.uiElement)
        }

        /// Closes Preferences with its window button and opens `jid`'s detail again, which reloads the accounts from
        /// the store.
        @MainActor private static func reopenAccountDetail(_ jid: String, in app: AppAccessor) async throws {
            try await app.closeWindow(containing: "preferences-window")
            try await app.waitForAbsence(identifier: "preferences-window")
            try await openAccountDetail(jid, in: app)
        }

        /// Whether `jid`'s stored account requires encryption, as the CLI reads it from the app's profile.
        @MainActor private static func storedRequireTLS(of jid: String, in app: AppAccessor) async throws -> Bool {
            let listed = try await CLIProcess(profile: app.profile).run(["account", "list", "--output", "json"])
            try #require(listed.exitCode == 0, Comment(rawValue: listed.stderr))
            let account = try #require(try listed.jsonRecords().first { $0["type"] == "account" && $0["jid"] == jid })
            return account["require_tls"] == "true"
        }

        @MainActor private static func openAndEscapeAccountSheet(_ button: String, settledOn identifier: String, in app: AppAccessor) async throws {
            try await app.click(identifier: button)
            try await app.waitForElement(identifier: identifier, timeout: TestTimeout.uiElement)
            try await app.pressKey(CGKeyCode(kVK_Escape), modifiers: [])
            try await app.waitForSheetDismissed()
        }
    }
}
