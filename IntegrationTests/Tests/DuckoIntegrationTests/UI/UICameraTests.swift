import DuckoXMPP
import Foundation
import Testing

extension DuckoIntegrationTests.UILayer {
    /// The user's camera in a call between two apps, whose cameras are drawn.
    @Suite(.enabled(
        if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
        "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
    ))
    @MainActor
    struct UICameraTests {
        @Test func `A camera opens a window at the other side once its user confirms it, and closing that window keeps the call`() async throws {
            try await UISeededApp.withCallApps([TestCredentials.alice, TestCredentials.bob]) { apps in
                let (alice, bob) = (apps[0], apps[1])
                try await AppAccessor.connectCall(from: alice, to: bob)
                let bobWindows = await bob.windowTitles()

                try await alice.click(identifier: "call-camera")
                try await alice.waitForValue("On", identifier: "call-own-picture")
                #expect(try await alice.label(identifier: "call-camera") == "Turn Camera On")
                #expect(await bob.windowTitles() == bobWindows)

                try await alice.click(identifier: "camera-preview-confirm")
                try await bob.waitForElement(identifier: "call-peer-picture", timeout: TestTimeout.call)
                try await alice.waitForLabel("Turn Camera Off", identifier: "call-camera")
                // The person who only watches shows nothing of themselves.
                #expect(try await bob.label(identifier: "call-camera") == "Turn Camera On")

                try await bob.closeWindow(containing: "call-peer-picture")
                try await bob.waitForAbsence(identifier: "call-peer-picture")
                try await bob.openCallPopover()
                try await bob.pressOnCallSurface(identifier: "call-show-video")
                try await bob.waitForElement(identifier: "call-peer-picture")

                try await alice.click(identifier: "call-camera")
                try await bob.waitForAbsence(identifier: "call-peer-picture", timeout: TestTimeout.call)
                try await alice.waitForRunningTime()
            }
        }

        @Test func `The call's row and its popover bring a video window behind the chat to the front`() async throws {
            try await UISeededApp.withCallApps([TestCredentials.alice, TestCredentials.bob]) { apps in
                let (alice, bob) = (apps[0], apps[1])
                try await AppAccessor.connectCall(from: alice, to: bob)
                try await Self.openPreview(in: alice)
                try await alice.click(identifier: "camera-preview-confirm")
                try await bob.waitForElement(identifier: "call-peer-picture", timeout: TestTimeout.call)

                try await bob.doubleClick(identifier: "contact-row-\(TestCredentials.alice.jid)")
                try await bob.waitForElement(identifier: "message-field")
                try await bob.waitForVideoWindow(inFront: false)
                try await bob.clickWithMouse(identifier: "call-status")
                try await bob.waitForVideoWindow(inFront: true)

                try await bob.raiseWindow(containing: "message-field")
                try await bob.waitForVideoWindow(inFront: false)
                try await bob.openCallPopover()
                try await bob.pressOnCallSurface(identifier: "call-show-video")
                try await bob.waitForVideoWindow(inFront: true)

                // The row's own buttons keep doing only what they are for.
                try await bob.raiseWindow(containing: "message-field")
                try await bob.clickWithMouse(identifier: "call-mute")
                try await bob.waitForLabel("Unmute", identifier: "call-mute")
                try await bob.waitForVideoWindow(inFront: false)
            }
        }

        @Test func `A preview that closes turns the camera off`() async throws {
            try await UISeededApp.withCallApps([TestCredentials.alice, TestCredentials.bob]) { apps in
                let (alice, bob) = (apps[0], apps[1])
                try await AppAccessor.connectCall(from: alice, to: bob)

                try await Self.openPreview(in: alice)
                try await alice.click(identifier: "camera-preview-cancel")
                try await alice.waitForLog("The camera is closed", count: 1)

                // Going to another app closes a popover without a word to its content.
                try await Self.openPreview(in: alice)
                #expect(await bob.bringToFront())
                try await alice.waitForLog("The camera is closed", count: 2)
                try await alice.waitForAbsence(identifier: "camera-preview")
            }
        }

        @Test func `Someone who accepts a call and is shown a camera keeps their own off`() async throws {
            try await UISeededApp.withCallApps([TestCredentials.alice, TestCredentials.bob]) { apps in
                let (alice, bob) = (apps[0], apps[1])
                try await AppAccessor.connectCall(from: alice, to: bob)
                try await bob.waitForCallMenuBarItem { $0.hasSuffix("seconds") }

                try await Self.openPreview(in: alice)
                try await alice.click(identifier: "camera-preview-confirm")
                try await bob.waitForElement(identifier: "call-peer-picture", timeout: TestTimeout.call)

                try await alice.waitForLog("The camera is running", count: 1)
                try await bob.waitForLog("The camera is", count: 0)
            }
        }

        private static func openPreview(in app: AppAccessor) async throws {
            try await app.click(identifier: "call-camera")
            try await app.waitForValue("On", identifier: "call-own-picture")
        }
    }
}
