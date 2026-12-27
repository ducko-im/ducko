import AppKit
import DuckoXMPP
import Foundation
import Testing

extension DuckoIntegrationTests.UILayer {
    @Suite(.enabled(
        if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
        "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
    ))
    @MainActor
    struct UICallTests {
        @Test func `A call from the contact menu runs in one row and in the menu bar, and opens no window for the callee`() async throws {
            let bobJID = TestCredentials.bob.jid
            try await UISeededApp.withCallApps([TestCredentials.alice, TestCredentials.bob]) { apps in
                let (alice, bob) = (apps[0], apps[1])
                try await alice.waitForContactRow(TestCredentials.bob)
                try await bob.waitForContactRow(TestCredentials.alice)
                let bobWindows = await bob.windowTitles()

                // While bob's app is halted no device rings, which keeps the first state on screen.
                try await alice.openContactMenuOfferingCall(jid: bobJID)
                await bob.suspend()
                try await alice.contextMenuItem(identifier: "contact-context-call")
                try await alice.waitForCallStatus("Calling…")
                let row = try #require(await alice.lastIdentifier(matchingPrefix: "message-bubble-", underIdentifier: "message-list"))
                await bob.resume()
                try await alice.waitForCallStatus("Ringing…")

                try await bob.pressOnCallSurface(identifier: "incoming-call-accept")
                try await alice.waitForRunningTime()
                let time = try await bob.waitForCallMenuBarItem { $0.hasSuffix("seconds") }
                try await bob.waitForCallMenuBarItem { $0.hasSuffix("seconds") && $0 != time }
                #expect(await bob.windowTitles() == bobWindows)

                try await bob.openCallPopover()
                try await alice.click(identifier: "call-hang-up")
                try await bob.waitForCallSurfaceAbsence(identifier: "call-popover")
                try await bob.waitForCallMenuBarItemAbsence()
                try await alice.waitForCallMenuBarItemAbsence()
                try await alice.waitForLengthOfEndedCall(underIdentifier: row)
                #expect(try await alice.lastIdentifier(matchingPrefix: "message-bubble-", underIdentifier: "message-list") == row)
            }
        }

        @Test func `The menu bar's popover opens with one click after sharing or the end of a call closed it`() async throws {
            try await UISeededApp.withCallApps([TestCredentials.alice, TestCredentials.bob]) { apps in
                let (alice, bob) = (apps[0], apps[1])
                try await AppAccessor.connectCall(from: alice, to: bob)
                try await bob.openCallPopover()

                try await bob.pressOnCallSurface(identifier: "call-share")
                try await bob.waitForCallSurfaceAbsence(identifier: "call-popover")
                try await bob.waitForCallMenuBarItem { $0.hasSuffix("sharing your screen") }
                try await bob.openCallPopover()

                try await bob.pressOnCallSurface(identifier: "call-hang-up")
                for app in apps {
                    try await app.waitForCallMenuBarItemAbsence()
                }
                try await AppAccessor.connectCall(from: alice, to: bob)
                // Each item takes its place in the menu bar beside the other's.
                for app in apps {
                    try await app.waitForCallMenuBarItem { $0.hasSuffix("seconds") }
                }
                try await bob.openCallPopover()
            }
        }

        @Test func `Declining on one device stops the other from ringing`() async throws {
            try await TestHarness.withHarness { harness in
                let alice = try await CallPeer(TestCredentials.alice, in: harness)
                let bobJID = try harness.jid(for: TestCredentials.bob)
                try await UISeededApp.withCallApps([TestCredentials.bob, TestCredentials.bob]) { devices in
                    for device in devices {
                        try await device.waitForContactRow(TestCredentials.alice)
                    }
                    let id = await alice.call(bobJID)
                    for device in devices {
                        try await device.waitForCallSurface(identifier: "incoming-call")
                    }

                    try await devices[0].pressOnCallSurface(identifier: "incoming-call-decline")
                    try await devices[1].waitForCallSurfaceAbsence(identifier: "incoming-call")
                    let reason = try await alice.receivedCallMessage { _, message -> CallEndReason? in
                        guard case let .reject(reason, _) = message.action, message.id == id else { return nil }
                        return reason
                    }
                    #expect(reason.condition == .decline)
                }
            }
        }

        @Test func `An incoming call leaves the keyboard and the front to the app in use, also when it is accepted`() async throws {
            try await TestHarness.withHarness { harness in
                let bob = try await CallPeer(TestCredentials.bob, in: harness)
                let aliceJID = try harness.jid(for: TestCredentials.alice)
                try await UISeededApp.withCallApps([TestCredentials.alice]) { apps in
                    let app = apps[0]
                    try await app.waitForContactRow(TestCredentials.bob)
                    let editor = try await TextEditSession()
                    await app.addCleanup { await editor.close() }
                    try await editor.type("before", expecting: "before")

                    let id = await bob.call(aliceJID)
                    try await app.waitForCallSurface(identifier: "incoming-call-accept")
                    try await editor.type("ringing", expecting: "beforeringing")

                    try await app.clickOnCallSurface(identifier: "incoming-call-accept")
                    try await bob.receivedCallMessage { _, message in message.id == id && message.action == .proceed ? true : nil }
                    try await app.waitForCallMenuBarItem()
                    try await editor.type("after", expecting: "beforeringingafter")
                    #expect(await editor.isFrontmost)
                }
            }
        }

        @Test func `A missed call leaves one unread message`() async throws {
            try await TestHarness.withHarness { harness in
                let bob = try await CallPeer(TestCredentials.bob, in: harness)
                let aliceJID = try harness.jid(for: TestCredentials.alice)
                try await UISeededApp.withCallApps([TestCredentials.alice]) { apps in
                    let app = apps[0]
                    try await app.waitForContactRow(TestCredentials.bob)
                    let id = await bob.call(aliceJID)
                    try await app.waitForCallSurface(identifier: "incoming-call")
                    await bob.cancel(id, to: aliceJID)
                    try await app.waitForCallSurfaceAbsence(identifier: "incoming-call")
                    try await app.waitForValue("1 unread message", identifier: "contact-row-\(TestCredentials.bob.jid)", timeout: TestTimeout.call)
                }
            }
        }
    }
}
