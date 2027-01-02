import DuckoTestSupport
import Foundation
import SwiftUI
import Testing
@testable import DuckoCore
@testable import DuckoUI

@MainActor
struct DeviceApprovalBarTests {
    private typealias Harness = DeviceApprovalHarness

    /// The bar of `state` in a window that is never on screen.
    private func withBar(of state: ChatWindowState, _ body: (AccessibilityTree) async throws -> Void) async throws {
        let window = showInWindow(DeviceApprovalBar(windowState: state))
        let content = AccessibilityTree(of: window)
        defer {
            content.close()
            window.close()
        }
        try await body(content)
    }

    @Test func `the bar decides about one device, or about all that are left, and goes with the message`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200, 201, 202]])
        let state = try harness.tab()
        await state.submit("Hello").value

        try await withBar(of: state) { content in
            #expect(content.holds("device-approval-bar"))
            #expect(content.press("refuse-device-\(Harness.bob)-201"))
            try await eventually { state.deviceApproval?.undecidedRows.count == 2 }
            #expect(content.press("trust-all-devices-button"))
            try await eventually { await harness.sent() == ["200 202"] }
            try await eventually { !content.holds("device-approval-bar") }
        }
        await harness.close()
    }

    @Test func `a decision button answers to its title, and to the title with the device it is about`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        await state.submit("Hello").value

        try await withBar(of: state) { content in
            let labels = content.inputLabels(of: "trust-device-\(Harness.bob)-200")
            #expect(labels == ["Trust and Send", "Trust and Send, \(Harness.bob)'s Device 200"])
        }
        await harness.close()
    }

    @Test func `with every device refused, Review opens the fingerprint sheet`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        await state.submit("Hello").value

        try await withBar(of: state) { content in
            #expect(!content.holds("review-devices-button"))
            #expect(content.press("refuse-device-\(Harness.bob)-200"))
            try await eventually { content.press("review-devices-button") }
            #expect(!content.holds("trust-device-\(Harness.bob)-200"))
        }
        #expect(state.isShowingDeviceFingerprints)
        await harness.close()
    }

    @Test func `in a room the rows stay once every device is refused`() async throws {
        let harness = try await Harness.open([Harness.room], devices: [Harness.bob: [200], Harness.carol: [300]])
        let state = try harness.tab(Harness.room)
        await state.submit("Hello").value

        try await withBar(of: state) { content in
            #expect(content.press("refuse-device-\(Harness.bob)-200"))
            #expect(content.press("refuse-device-\(Harness.carol)-300"))
            try await eventually { state.deviceApproval?.undecidedRows.isEmpty == true }
            #expect(content.holds("trust-device-\(Harness.carol)-300"))
            #expect(!content.holds("trust-all-devices-button"))
            #expect(!content.holds("review-devices-button"))
        }
        await harness.close()
    }

    /// VoiceOver stays on the button the user pressed only as long as that is the same element.
    @Test func `a decision leaves the row's buttons the same elements`() async throws {
        let harness = try await Harness.open([Harness.room], devices: [Harness.bob: [200], Harness.carol: [300]])
        let state = try harness.tab(Harness.room)
        await state.submit("Hello").value

        try await withBar(of: state) { content in
            let identifiers = ["refuse-device-\(Harness.bob)-200", "trust-device-\(Harness.bob)-200"]
            let buttons = identifiers.map(content.element)
            #expect(content.press(identifiers[0]))
            try await eventually { state.deviceApproval?.rows.first?.isApproved == false }
            #expect(zip(identifiers, buttons).allSatisfy { $1 != nil && content.element($0) === $1 })
            #expect(content.press(identifiers[1]))
            try await eventually { state.deviceApproval?.rows.first?.isApproved == true }
            #expect(zip(identifiers, buttons).allSatisfy { content.element($0) === $1 })
        }
        await harness.close()
    }

    @Test func `a row's buttons keep their widths through every decision`() {
        let device = OMEMODeviceInfo(peerJID: Harness.bob, deviceID: 200, fingerprint: "", trustLevel: .undecided, versions: [.omemo2])
        let longest = ("Trust and Send", "Don't Trust, Send")
        func width(_ titles: DeviceDecisionRow.Titles, isApproved: Bool?) -> CGFloat {
            NSHostingView(rootView: DeviceDecisionRow(
                device: device, accessibilityName: "Device 200", isApproved: isApproved, problem: nil, titles: titles, decide: { _ in }
            )).fittingSize.width
        }

        let undecided = width(.init(longest: longest), isApproved: nil)
        #expect(width(.init(trust: longest.0, refuse: longest.1, longest: longest), isApproved: nil) == undecided)
        #expect(width(.init(trust: longest.0, longest: longest), isApproved: false) == undecided)
        #expect(width(.init(longest: longest), isApproved: true) == undecided)
    }
}
