import DuckoTestSupport
import struct DuckoXMPP.BareJID
import Foundation
import SwiftUI
import Testing
@testable import DuckoCore
@testable import DuckoUI

/// The bar that names whom a room's message left out, and the review of their devices. Bob has the trusted device 200, so
/// the messages go out.
@MainActor
struct LeftOutMembersTests {
    private typealias Harness = DeviceApprovalHarness

    // MARK: - Text

    struct MessageCase {
        /// Each with their undecided devices, and a "+" after the name of someone with an approved one.
        let people: [(String, [UInt32])]
        let message: String
    }

    @Test(arguments: [
        MessageCase(people: [("Kai", [1])], message: "Kai can't read your messages here."),
        MessageCase(people: [("Kai", [1, 2]), ("Mateo", [])], message: "Kai and Mateo can't read your messages here."),
        MessageCase(people: [("Kai", [1]), ("Mateo", []), ("Priya", [2])], message: "Kai, Mateo, and Priya can't read your messages here."),
        MessageCase(
            people: [("Kai", [1]), ("Mateo", []), ("Priya", [2]), ("Zoe", [])],
            message: "Kai, Mateo, Priya, and 1 other can't read your messages here."
        ),
        MessageCase(
            people: [("Kai", [1]), ("Mateo", []), ("Priya", [2]), ("Zoe", []), ("me+", [3])],
            message: "Kai, Mateo, Priya, and 2 others can't read your messages here."
        ),
        MessageCase(people: [("Kai+", [1])], message: "Kai's new device can't read your messages here."),
        MessageCase(people: [("Kai+", [1, 2])], message: "Kai's new devices can't read your messages here."),
        MessageCase(people: [("me+", [1])], message: "Your new device can't read your messages here."),
        MessageCase(people: [("Kai+", [1]), ("me+", [2])], message: "Kai's new device and your new device can't read your messages here.")
    ])
    func `the message names who cannot read, and the new device of those who can on another`(_ expected: MessageCase) {
        let leftOut = LeftOutDevices(people: expected.people.map { name, devices in
            LeftOutDevices.Person(jid: name.replacing("+", with: ""), undecidedDeviceIDs: devices, hasApprovedDevice: name.hasSuffix("+"))
        })

        #expect(LeftOutMembersBar.message(for: leftOut, ownJID: "me", name: { $0 }) == expected.message)
    }

    // MARK: - Chat

    /// Opens the room and sends a message there, with `devices` beside bob's trusted one.
    private func afterMessage(leavingOut devices: [String: [UInt32]]) async throws -> (Harness, ChatWindowState) {
        let harness = try await Harness.open([Harness.room], devices: devices.merging([Harness.bob: [200]]) { $1 + $0 }, approved: [Harness.bob: [200]])
        let state = try harness.tab(Harness.room)
        await state.submit("Hello").value
        try #require(await harness.sent() == ["200"])
        return (harness, state)
    }

    private func message(_ state: ChatWindowState) -> String? {
        state.shownLeftOutDevices.map { LeftOutMembersBar.message(for: $0, ownJID: state.ownJID, name: state.memberName) }
    }

    /// The bar of `state` in a window that is never on screen.
    private func withBar(of state: ChatWindowState, _ body: (AccessibilityTree) async throws -> Void) async throws {
        let window = showInWindow(LeftOutMembersBar(windowState: state))
        let content = AccessibilityTree(of: window)
        defer {
            content.close()
            window.close()
        }
        try await body(content)
    }

    @Test func `a member is named as in the participant list, else as the contact, else by address`() async throws {
        let (harness, state) = try await afterMessage(leavingOut: [Harness.carol: [300]])
        #expect(message(state) == "carol@example.com can't read your messages here.")

        try await harness.chat.store.upsertContact(Contact(
            id: UUID(), accountID: harness.chat.accountID, jid: #require(BareJID.parse(Harness.carol)), name: "Carol Duck", subscription: .both,
            groups: [], isBlocked: false, createdAt: Date()
        ))
        try await harness.environment.rosterService.loadContacts(for: harness.chat.accountID)
        #expect(message(state) == "Carol Duck can't read your messages here.")

        await harness.server.transport.simulateReceive(
            "<presence from='\(Harness.room)/Caro'><x xmlns='http://jabber.org/protocol/muc#user'>"
                + "<item affiliation='member' role='participant' jid='\(Harness.carol)/phone'/></x></presence>"
        )
        try await eventually { message(state) == "Caro can't read your messages here." }
        await harness.close()
    }

    @Test func `the bar goes with its dismissal and while the room is not encrypted`() async throws {
        let (harness, state) = try await afterMessage(leavingOut: [Harness.carol: [300]])
        let conversation = try #require(state.conversation)
        let chatService = harness.environment.chatService
        try await chatService.setEncryptionEnabled(false, for: conversation.id, accountID: harness.chat.accountID)
        #expect(message(state) == nil)
        try await chatService.setEncryptionEnabled(true, for: conversation.id, accountID: harness.chat.accountID)
        #expect(message(state) != nil)

        state.dismissLeftOutDevices()
        await state.submit("Hello again").value

        #expect(message(state) == nil)
        await harness.close()
    }

    @Test func `a message held in the room takes the place of whom an earlier one left out`() async throws {
        let (harness, state) = try await afterMessage(leavingOut: [Harness.carol: [300]])
        try await harness.refuse(200, of: Harness.bob)

        await state.submit("Hello again").value

        #expect(state.shownDeviceApproval != nil)
        #expect(message(state) == nil)
        state.endDeviceApproval()
        #expect(message(state) != nil)
        await harness.close()
    }

    // MARK: - Review

    @Test func `Review Devices lists the undecided devices, and the bar goes with the last decision`() async throws {
        let (harness, state) = try await afterMessage(leavingOut: [Harness.bob: [201], Harness.carol: [300, 301]])

        try await withBar(of: state) { content in
            #expect(content.holds("left-out-members-bar"))
            #expect(!content.holds("trust-device-\(Harness.bob)-201"))
            #expect(content.press("review-left-out-devices-button"))
            try await eventually { content.holds("trust-device-\(Harness.bob)-201") }
            #expect(!content.holds("review-left-out-devices-button"))
            #expect(content.press("refuse-device-\(Harness.carol)-300"))
            try await eventually { state.leftOutDeviceGroups.last?.rows.first?.isApproved == false }
            #expect(message(state) == "bob@example.com's new device and carol@example.com can't read your messages here.")
            // The decided row stays, so the decision can be changed.
            #expect(content.press("trust-device-\(Harness.carol)-300"))
            try await eventually { message(state) == "bob@example.com's new device and carol@example.com's new device can't read your messages here." }
            #expect(content.press("trust-device-\(Harness.carol)-301"))
            #expect(content.press("trust-device-\(Harness.bob)-201"))
            try await eventually { !content.holds("left-out-members-bar") }
        }
        #expect(state.leftOutReview == nil)
        await harness.close()
    }

    @Test func `a member without a device stays named once the others are decided, with nothing to review`() async throws {
        let (harness, state) = try await afterMessage(leavingOut: [Harness.bob: [201], Harness.carol: []])
        await state.reviewLeftOutDevices()
        #expect(state.leftOutDeviceGroups.map(\.id) == [Harness.bob])

        try await harness.trust(201, of: Harness.bob)

        #expect(message(state) == "carol@example.com can't read your messages here.")
        #expect(!state.offersLeftOutReview)
        #expect(state.leftOutDeviceGroups.isEmpty)
        await harness.close()
    }

    @Test func `a member whose device publishes no usable key stays named and is listed without a decision`() async throws {
        let (harness, state) = try await afterMessage(leavingOut: [Harness.carol: [300], Harness.alice: [400]])
        harness.server.setBundle(.withoutPreKeys, of: 300, ownedBy: Harness.carol)

        try await withBar(of: state) { content in
            #expect(content.press("review-left-out-devices-button"))
            try await eventually { content.holds("no-usable-keys-\(Harness.carol)") }
            #expect(!content.holds("trust-device-\(Harness.carol)-300"))
            #expect(state.leftOutDeviceGroups.map(\.heading) == [Harness.carol, "Your Other Devices"])
            #expect(state.leftOutDeviceGroups.map(\.address) == [nil, nil])
            #expect(content.press("trust-device-\(Harness.alice)-400"))
            try await eventually { message(state) == "carol@example.com can't read your messages here." }
            #expect(content.holds("no-usable-keys-\(Harness.carol)"))
            #expect(!content.holds("review-left-out-devices-button"))
        }
        await harness.close()
    }

    @Test func `a device without usable keys can be reviewed again once a later message leaves it out as well`() async throws {
        let (harness, state) = try await afterMessage(leavingOut: [Harness.carol: [300]])
        harness.server.setBundle(.withoutPreKeys, of: 300, ownedBy: Harness.carol)
        await state.reviewLeftOutDevices()
        #expect(!state.offersLeftOutReview)

        await state.submit("Hello again").value
        #expect(state.offersLeftOutReview)
        #expect(state.leftOutDeviceGroups.map(\.lacksUsableKeys) == [true])
        // Still without keys, it is not offered again for the same message.
        await state.reviewLeftOutDevices()
        #expect(!state.offersLeftOutReview)
        #expect(state.leftOutDeviceGroups.map(\.lacksUsableKeys) == [true])

        harness.server.setBundle(.published, of: 300, ownedBy: Harness.carol)
        await state.submit("And again").value
        #expect(state.offersLeftOutReview)
        await state.reviewLeftOutDevices()

        #expect(state.leftOutDeviceGroups.flatMap(\.rows).map(\.device.deviceID) == [300])
        #expect(!state.offersLeftOutReview)
        await harness.close()
    }

    @Test(arguments: [false, true])
    func `a file sent to the room offers the review of a device that got keys since, as does one sent with Retry`(isRetry: Bool) async throws {
        let devices: [String: [UInt32]] = [Harness.bob: [200], Harness.carol: [300]]
        try await Harness.withFiles(["a.txt"], in: Harness.room, devices: devices, approved: [Harness.bob: [200]]) { harness, _, files in
            let state = try harness.tab(Harness.room)
            harness.server.setBundle(.withoutPreKeys, of: 300, ownedBy: Harness.carol)
            await state.submit("Hello").value
            await state.reviewLeftOutDevices()
            try #require(!state.offersLeftOutReview)
            harness.server.setBundle(.published, of: 300, ownedBy: Harness.carol)

            if isRetry {
                try await state.retryTransfer(id: harness.failedUpload(of: files[0], in: Harness.room))
            } else {
                files.forEach(state.addAttachment)
                await state.submit("").value
            }

            try #require(await harness.sent() == ["200", "200"])
            #expect(state.offersLeftOutReview)
            await state.reviewLeftOutDevices()
            #expect(state.leftOutDeviceGroups.flatMap(\.rows).map(\.device.deviceID) == [300])
        }
    }

    @Test func `a member is not said to lack keys while another of their devices can be decided about`() async throws {
        let (harness, state) = try await afterMessage(leavingOut: [Harness.carol: [300, 301]])
        harness.server.setBundle(.missing, of: 300, ownedBy: Harness.carol)
        await state.reviewLeftOutDevices()
        #expect(state.leftOutDeviceGroups.map(\.lacksUsableKeys) == [false])

        try await harness.trust(301, of: Harness.carol)

        #expect(state.leftOutDeviceGroups.map(\.lacksUsableKeys) == [true])
        #expect(message(state) == "carol@example.com's new device can't read your messages here.")
        await harness.close()
    }

    @Test func `when a key cannot be read, the bar says so and offers the review again`() async throws {
        let (harness, state) = try await afterMessage(leavingOut: [Harness.carol: [300]])
        harness.server.setBundle(.unreadable, of: 300, ownedBy: Harness.carol)

        try await withBar(of: state) { content in
            #expect(content.press("review-left-out-devices-button"))
            try await eventually { content.holds("left-out-review-problem") }
            #expect(state.leftOutDeviceGroups.isEmpty)
            harness.server.setBundle(.published, of: 300, ownedBy: Harness.carol)
            #expect(content.press("review-left-out-devices-button"))
            try await eventually { content.holds("trust-device-\(Harness.carol)-300") }
            #expect(!content.holds("left-out-review-problem"))
        }
        await harness.close()
    }

    @Test func `a device that a later message leaves out as well can be reviewed beside the open review`() async throws {
        let (harness, state) = try await afterMessage(leavingOut: [Harness.carol: [300]])
        await state.reviewLeftOutDevices()
        #expect(!state.offersLeftOutReview)
        try await harness.listDevices([300, 301], of: Harness.carol)

        await state.submit("Hello again").value

        #expect(state.offersLeftOutReview)
        await state.reviewLeftOutDevices()
        #expect(state.leftOutDeviceGroups.flatMap(\.rows).map(\.device.deviceID) == [300, 301])
        #expect(!state.offersLeftOutReview)
        await harness.close()
    }

    @Test func `a dismissal during the review ends it`() async throws {
        let (harness, state) = try await afterMessage(leavingOut: [Harness.carol: [300]])
        async let review: Void = state.reviewLeftOutDevices()
        try await eventually { state.leftOutReview != nil }
        #expect(state.leftOutDeviceGroups.isEmpty)

        state.dismissLeftOutDevices()
        await review

        #expect(state.leftOutReview == nil)
        await harness.close()
    }
}
