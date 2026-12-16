import Foundation
import Testing

extension DuckoIntegrationTests.UILayer {
    struct UILoginTests {
        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted,
            "Ducko.app missing or AX trust not granted"
        ))
        @MainActor func `account setup logs in via the welcome screen`() async throws {
            let profile = "inttest-ui-\(UUID().uuidString.prefix(8))"
            try await AppAccessor.withAppAccessor(profile: profile, target: .welcome) { app in
                // Without Adium data, Welcome opens on Login.
                #expect(try await app.selectedSegment(identifier: "setup-mode-picker") == "Login")
                try await app.waitForElement(identifier: "jid-field", timeout: TestTimeout.uiElement)

                let alice = TestCredentials.alice
                try await app.type(alice.jid, intoIdentifier: "jid-field")
                try await app.type(alice.password, intoIdentifier: "password-field")
                try await app.click(identifier: "connect-button")

                try await app.waitForElement(identifier: "contact-list", timeout: TestTimeout.connect)
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted,
            "Ducko.app missing or AX trust not granted"
        ))
        @MainActor func `account setup with a wrong password says so and keeps the welcome screen`() async throws {
            let profile = "inttest-ui-\(UUID().uuidString.prefix(8))"
            try await AppAccessor.withAppAccessor(profile: profile, target: .welcome) { app in
                #expect(try await app.selectedSegment(identifier: "setup-mode-picker") == "Login")
                try await app.waitForElement(identifier: "jid-field", timeout: TestTimeout.uiElement)

                let alice = TestCredentials.alice
                try await app.type(alice.jid, intoIdentifier: "jid-field")
                try await app.type(alice.password + "-WRONG", intoIdentifier: "password-field")
                try await app.click(identifier: "connect-button")

                try await app.waitForElement(identifier: "setup-error", timeout: TestTimeout.connect)
                #expect(try await app.value(identifier: "setup-error") == "The password is wrong for \(alice.jid).")
                // The setup picker should still be visible, and Contacts should not open.
                try await app.waitForElement(identifier: "setup-mode-picker", timeout: .seconds(1))
                do {
                    try await app.waitForElement(identifier: "contact-list", timeout: .seconds(3))
                    Issue.record("contact-list appeared with wrong password")
                } catch TestHarnessError.timeout {
                    // expected
                }
            }
        }

        /// The test server signs in through its OAuth provider, so its addresses get the button. An address that
        /// resolves to no server gets none.
        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && TestCredentials.isSSOTestingEnabled,
            "Ducko.app missing, AX trust not granted, or DUCKO_TEST_SSO not set"
        ))
        @MainActor func `Sign In with Browser… shows only for an address whose server offers it`() async throws {
            let profile = "inttest-ui-\(UUID().uuidString.prefix(8))"
            try await AppAccessor.withAppAccessor(profile: profile, target: .welcome) { app in
                try await app.waitForElement(identifier: "jid-field", timeout: TestTimeout.uiElement)

                // The address is checked only once it is finished: Return in the field, or the focus moving on.
                let alice = TestCredentials.alice
                try await app.type(alice.jid, intoIdentifier: "jid-field")
                do {
                    try await app.waitForElement(identifier: "sso-sign-in-button", timeout: .seconds(3))
                    Issue.record("Sign In with Browser… appeared while the address was still being typed")
                } catch TestHarnessError.timeout {
                    // expected
                }
                try await app.pressReturn(intoIdentifier: "jid-field")
                try await app.waitForElement(identifier: "sso-sign-in-button", timeout: TestTimeout.connect)

                try await app.clearAndType(alice.jid + "x", intoIdentifier: "jid-field")
                try await app.waitForAbsence(identifier: "sso-sign-in-button", timeout: .seconds(1))
                try await app.clearAndType(alice.jid, intoIdentifier: "jid-field")
                try await app.type(alice.password, intoIdentifier: "password-field")
                try await app.waitForElement(identifier: "sso-sign-in-button", timeout: TestTimeout.connect)

                try await app.clearAndType(alice.jid + "x", intoIdentifier: "jid-field")
                try await app.waitForAbsence(identifier: "sso-sign-in-button", timeout: .seconds(1))
                try await app.type(alice.password, intoIdentifier: "password-field")
                do {
                    try await app.waitForElement(identifier: "sso-sign-in-button", timeout: .seconds(3))
                    Issue.record("Sign In with Browser… appeared for an address whose server can't be reached")
                } catch TestHarnessError.timeout {
                    // expected
                }
            }
        }
    }
}
