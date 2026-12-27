import Foundation
import Testing

extension DuckoIntegrationTests.UILayer {
    /// The user's screen in a call between two apps, which share a drawn display and need no picker.
    @Suite(.enabled(
        if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
        "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
    ))
    @MainActor
    struct UICallScreenTests {
        @Test func `A shared screen shows large at the other side beside the camera, and stopping takes away the border and the picture`() async throws {
            try await UISeededApp.withCallApps([TestCredentials.alice, TestCredentials.bob]) { apps in
                let (alice, bob) = (apps[0], apps[1])
                try await AppAccessor.connectCall(from: alice, to: bob)

                try await alice.click(identifier: "call-share")
                try await alice.waitForDisplayBorder(isShown: true)
                try await alice.waitForCallMenuBarItem { $0.hasSuffix("sharing your screen") }
                try await bob.waitForElement(identifier: "call-peer-screen", timeout: TestTimeout.call)

                try await alice.click(identifier: "call-camera")
                try await alice.waitForValue("On", identifier: "call-own-picture")
                try await alice.click(identifier: "camera-preview-confirm")
                try await bob.waitForElement(identifier: "call-peer-picture", timeout: TestTimeout.call)
                #expect(try await bob.frame(identifier: "call-peer-screen").width > 4 * bob.frame(identifier: "call-peer-picture").width)

                try await alice.click(identifier: "call-share")
                try await alice.waitForDisplayBorder(isShown: false)
                try await bob.waitForAbsence(identifier: "call-peer-screen", timeout: TestTimeout.call)
                try await bob.waitForElement(identifier: "call-peer-picture")
                try await alice.waitForLabel("Turn Camera Off", identifier: "call-camera")
                try await alice.waitForRunningTime()
            }
        }

        @Test func `Stop Sharing in the menu bar stops at once, a second press begins nothing, and hanging up ends sharing too`() async throws {
            try await UISeededApp.withCallApps([TestCredentials.alice, TestCredentials.bob]) { apps in
                let (alice, bob) = (apps[0], apps[1])
                try await AppAccessor.connectCall(from: alice, to: bob)
                try await alice.click(identifier: "call-share")
                try await alice.waitForDisplayBorder(isShown: true)

                try await alice.openCallPopover()
                try await alice.pressOnCallSurface(identifier: "call-share")
                try await alice.pressOnCallSurface(identifier: "call-share")
                try await alice.waitForDisplayBorder(isShown: false)
                try await alice.waitForLabel("Share Screen", identifier: "call-share")
                try await alice.waitForLog("The screen is closed", count: 1)

                // The button takes no press for a moment after sharing ended.
                try await Task.sleep(for: .seconds(1))
                try await alice.click(identifier: "call-share")
                try await alice.waitForDisplayBorder(isShown: true)
                try await alice.click(identifier: "call-hang-up")
                try await alice.waitForDisplayBorder(isShown: false)
            }
        }
    }
}
