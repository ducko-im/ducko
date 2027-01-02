import AppKit
import DuckoTestSupport
import Foundation
import SwiftUI
import Testing
@testable import DuckoCore
@testable import DuckoUI

/// Device Fingerprints over the devices a server lists, in a window that is never on screen.
@MainActor
struct DeviceFingerprintsSheetHostedTests {
    private static let bob = "bob@example.com"

    @MainActor
    private struct Sheet {
        let server: OMEMOServerFixture
        let fixture: ChatWindowFixture
        let content: AccessibilityTree
        let window: NSWindow

        /// Whether the whole pop-up of the device can be seen without scrolling.
        func isInView(_ deviceID: UInt32) -> Bool {
            guard let scrollView = window.contentView.flatMap({ descendants(of: $0, as: NSScrollView.self).first }),
                  let frame = content.element("trust-popup-\(deviceID)")?.value(forKey: "accessibilityFrame") as? NSRect else { return false }
            return !frame.isEmpty && window.convertToScreen(scrollView.convert(scrollView.bounds, to: nil)).contains(frame)
        }
    }

    /// Opens the sheet for the chat with Bob, whose devices `deviceIDs` are listed and, but for `undecided`, trusted.
    private func withSheet(
        devices deviceIDs: [UInt32], undecided: UInt32, trustOnFirstUse: Bool = false, _ body: (Sheet) async throws -> Void
    ) async throws {
        let server = try await OMEMOServerFixture(devices: [Self.bob: deviceIDs])
        let fixture = try await ChatWindowFixture.make(omemoServer: server, trustOnFirstUse: trustOnFirstUse)
        for deviceID in deviceIDs where deviceID != undecided {
            try await fixture.environment.omemoService.trustDevice(
                accountID: fixture.accountID, peerJID: Self.bob, deviceID: deviceID, fingerprint: server.fingerprint(of: deviceID, ownedBy: Self.bob)
            )
        }
        let view = DeviceFingerprintsSheet(
            peerJID: Self.bob, peerName: "Bob", isRoom: false, accountID: fixture.accountID, windowState: fixture.windowState
        )
        let window = showInWindow(view.environment(fixture.environment), size: CGSize(width: 520, height: 400))
        let content = AccessibilityTree(of: window)
        defer {
            content.close()
            window.close()
        }
        try await eventually { content.holds("trust-popup-\(undecided)") }
        try await body(Sheet(server: server, fixture: fixture, content: content, window: window))
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
    }

    @Test(arguments: [(true, "Trusted on First Use"), (false, "Not Decided")])
    func `an undecided device shows as the account's service takes it`(trustOnFirstUse: Bool, title: String) async throws {
        try await withSheet(devices: [200], undecided: 200, trustOnFirstUse: trustOnFirstUse) { sheet in
            #expect(sheet.content.value(of: "trust-popup-200") == title)
        }
    }

    /// A trust holds for the key that is shown, and none is stored for the device yet.
    @Test func `the key of an undecided device is looked up, so the device can be trusted right away`() async throws {
        try await withSheet(devices: [200], undecided: 200) { sheet in
            let fingerprint = try sheet.server.fingerprint(of: 200, ownedBy: Self.bob)
            #expect(await sheet.fixture.environment.omemoService.deviceInfoList(for: Self.bob, accountID: sheet.fixture.accountID).map(\.fingerprint) == [""])
            #expect(sheet.content.holds(text: DeviceFingerprintsLayout.fingerprintLines(fingerprint)))
        }
    }

    @Test func `the sheet opens at the first undecided device`() async throws {
        try await withSheet(devices: Array(200 ..< 220), undecided: 215) { sheet in
            try await eventually { sheet.isInView(215) }
            #expect(!sheet.isInView(200))
        }
    }
}
