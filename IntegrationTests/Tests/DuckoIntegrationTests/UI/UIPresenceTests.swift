import Foundation
import Testing

extension DuckoIntegrationTests.UILayer {
    struct UIPresenceTests {
        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `selecting a status updates the picker`() async throws {
            try await UISeededApp.withSeededApp { app in
                try await app.waitForElement(identifier: "status-picker", timeout: TestTimeout.uiElement)

                try await app.pickPopUpItem(title: "Away", identifier: "status-picker")

                let value = try await app.value(identifier: "status-picker")
                #expect(value == "Away")

                // No in-app reset cleanup needed: `terminate()` drops the
                // XMPP connection, the server marks alice unavailable, and
                // the per-test profile directory is reaped post-exit.
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `pickPopUpItem dismisses the menu when the requested item is missing`() async throws {
            try await UISeededApp.withSeededApp { app in
                try await app.waitForElement(identifier: "status-picker", timeout: TestTimeout.uiElement)

                // Bogus title makes `pickPopUpItem` open the menu, fail to
                // find a matching item, and recover by posting Escape so the
                // orphaned menu doesn't poison subsequent helper calls.
                await #expect(throws: TestHarnessError.self) {
                    try await app.pickPopUpItem(title: "NotARealStatus", identifier: "status-picker")
                }

                // If Escape recovery worked the picker is interactive again
                // and a real selection still commits cleanly.
                try await app.pickPopUpItem(title: "Away", identifier: "status-picker")
                let value = try await app.value(identifier: "status-picker")
                #expect(value == "Away")
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `setting a custom status message updates the picker`() async throws {
            try await UISeededApp.withSeededApp { app in
                try await app.waitForElement(identifier: "status-picker", timeout: TestTimeout.uiElement)

                // The status message is set in the Custom Status window that the pull-down's "Custom…" opens.
                try await app.pressMenuItem(title: "Custom…", identifier: "status-picker")
                try await app.waitForElement(
                    identifier: "custom-status-message-field",
                    timeout: TestTimeout.uiElement
                )
                try await app.type("Working", intoIdentifier: "custom-status-message-field")
                try await app.click(identifier: "custom-status-set-button")
                try await app.waitForAbsence(identifier: "custom-status-window")

                // The closed pull-down shows the custom message in place of the
                // presence label.
                let value = try await app.value(identifier: "status-picker")
                #expect(value == "Working")
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `the Status menu opens the Custom Status window while Contacts is closed`() async throws {
            try await UISeededApp.withSeededApp { app in
                try await app.waitForElement(identifier: "status-picker", timeout: TestTimeout.uiElement)
                try await app.raiseWindow(containing: "contact-list")
                try await app.clickMenuItem(title: "Hide Contact List")
                try await app.waitForAbsence(identifier: "contact-list")

                try await app.clickMenuItem(title: "Custom…")
                try await app.waitForElement(identifier: "custom-status-window", timeout: TestTimeout.uiElement)
                try await app.type("Working", intoIdentifier: "custom-status-message-field")
                try await app.click(identifier: "custom-status-set-button")
                try await app.waitForAbsence(identifier: "custom-status-window")
                // Setting the status leaves Contacts closed.
                let titles = await app.windowTitles()
                #expect(!titles.contains("Contacts"))

                try await app.clickMenuItem(title: "Show Contact List")
                try await app.waitForElement(identifier: "status-picker", timeout: TestTimeout.uiElement)
                #expect(try await app.value(identifier: "status-picker") == "Working")
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `selecting a base presence clears a custom status message`() async throws {
            try await UISeededApp.withSeededApp { app in
                try await app.waitForElement(identifier: "status-picker", timeout: TestTimeout.uiElement)

                // Set a custom message via the "Custom…" window.
                try await app.pressMenuItem(title: "Custom…", identifier: "status-picker")
                try await app.waitForElement(
                    identifier: "custom-status-message-field",
                    timeout: TestTimeout.uiElement
                )
                try await app.type("Working", intoIdentifier: "custom-status-message-field")
                try await app.click(identifier: "custom-status-set-button")
                try await app.waitForAbsence(identifier: "custom-status-window")
                try #require(try await app.value(identifier: "status-picker") == "Working")

                // Picking a base presence clears the custom message, so the
                // closed pull-down falls back to the presence label.
                try await app.pickPopUpItem(title: "Away", identifier: "status-picker")
                let value = try await app.value(identifier: "status-picker")
                #expect(value == "Away")
            }
        }
    }
}
