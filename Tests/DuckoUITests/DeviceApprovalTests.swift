import DuckoCore
import Foundation
import Testing
@testable import DuckoUI

/// What the bar above the message field says and offers.
@MainActor
struct DeviceApprovalTests {
    private nonisolated static let (me, lena, kai) = ("alice@example.com", "lena@example.com", "kai@example.com")

    private static func approval(
        _ action: DeviceApproval.Action = .composer, of owners: [String], isApproved: Bool = false, isFirstDecision: Bool = false, inRoom: Bool = false
    ) -> DeviceApproval {
        let devices = owners.enumerated().map { index, owner in
            OMEMODeviceInfo(peerJID: owner, deviceID: UInt32(index + 1), fingerprint: "05" + String(repeating: "ab", count: 32), trustLevel: .undecided, versions: [])
        }
        let undecided = UndecidedDevices(
            devices: devices, hasApprovedDevice: isApproved, isFirstDecision: isFirstDecision,
            readerJIDs: inRoom ? Set(owners).subtracting([me]) : [lena]
        )
        return DeviceApproval(action, number: 1, for: undecided, contactJID: inRoom ? nil : lena, ownJID: me, isOutdated: false)
    }

    struct MessageCase {
        let owners: [String]
        var isFirstDecision = false
        let message: String
    }

    @Test(arguments: [
        MessageCase(owners: [lena], message: "Not sent yet: Lena has a new device."),
        MessageCase(owners: [lena, lena], message: "Not sent yet: Lena has new devices."),
        MessageCase(owners: [lena, me], message: "Not sent yet: Lena has a new device."),
        MessageCase(owners: [me], message: "Not sent yet: you have a new device."),
        MessageCase(owners: [me, me], message: "Not sent yet: you have new devices."),
        MessageCase(owners: [lena, lena], isFirstDecision: true, message: "Not sent yet: choose which of Lena's devices may read your messages."),
        MessageCase(owners: [], message: "Not sent: you trust none of Lena's devices.")
    ])
    func `the message says whose devices are new`(_ expected: MessageCase) {
        let approval = Self.approval(of: expected.owners, isApproved: !expected.owners.isEmpty && !expected.isFirstDecision, isFirstDecision: expected.isFirstDecision)

        #expect(approval.message(contactName: "Lena") == expected.message)
    }

    private func titles(_ approval: DeviceApproval) -> [String] {
        approval.rows.map { row in
            let titles = approval.titles(of: row)
            return "\(titles.refuse) | \(titles.trust)"
        }
    }

    @Test func `a button says Send only where its decision sends the message`() {
        // Someone can read it already, so either decision sends it.
        #expect(titles(Self.approval(of: [Self.lena], isApproved: true)) == ["Don't Trust, Send | Trust and Send"])
        // Without a trusted device, a refusal sends nothing.
        #expect(titles(Self.approval(of: [Self.lena])) == ["Don't Trust | Trust and Send"])
        // The user's own device does not let Lena read it.
        #expect(titles(Self.approval(of: [Self.me])) == ["Don't Trust | Trust"])
        #expect(titles(Self.approval(.upload(id: UUID()), of: [Self.lena])) == ["Don't Trust | Trust and Send"])

        var several = Self.approval(of: [Self.lena, Self.lena])
        #expect(titles(several) == ["Don't Trust | Trust", "Don't Trust | Trust"])
        #expect(several.approveAllTitle == "Trust All and Send")
        several.noteDecision(true, aboutDevice: 1, of: Self.lena)
        #expect(titles(several) == ["Don't Trust | Trust", "Don't Trust, Send | Trust and Send"])
        #expect(several.approveAllTitle == "Trust Rest and Send")
    }

    @Test func `a change of a message says nothing of sending`() {
        let message = ChatMessage(
            id: UUID(), conversationID: UUID(), fromJID: Self.me, body: "Hi", timestamp: Date(), isOutgoing: true, isDelivered: false, isEdited: false, type: "chat"
        )
        for action in [DeviceApproval.Action.edit(of: message, session: UUID()), .reaction("👍", on: message, acceptsUnencrypted: false), .retraction(of: message)] {
            var approval = Self.approval(action, of: [Self.lena, Self.lena])
            #expect(approval.approveAllTitle == "Trust All")
            approval.noteDecision(true, aboutDevice: 1, of: Self.lena)
            #expect(titles(approval).last == "Don't Trust | Trust")
        }
    }

    @Test func `an approval of a device without a row counts only for someone who reads the message, and can be taken back`() {
        var chat = Self.approval(of: [Self.lena])
        chat.noteDecision(false, aboutDevice: 1, of: Self.lena)
        chat.noteDecision(true, aboutDevice: 9, of: Self.me)
        #expect(!chat.isReady)
        chat.noteDecision(true, aboutDevice: 9, of: Self.lena)
        #expect(chat.isReady)
        chat.noteDecision(false, aboutDevice: 9, of: Self.lena)
        #expect(!chat.isReady)

        var room = Self.approval(of: [Self.lena, Self.kai], inRoom: true)
        room.noteDecision(true, aboutDevice: 1, of: Self.lena)
        #expect(!room.isReady)
        room.noteDecision(false, aboutDevice: 2, of: Self.kai)
        #expect(room.isReady)
    }

    /// As one in another chat.
    @Test func `an approval of someone else's device neither makes a room's action ready nor counts there`() {
        var room = Self.approval(of: [Self.lena], inRoom: true)
        room.noteDecision(false, aboutDevice: 1, of: Self.lena)
        room.noteDecision(true, aboutDevice: 9, of: Self.kai)
        #expect(!room.isReady)
        #expect(!room.hasApprovedDevice)
    }

    @Test func `after a failed decision, an earlier one stands only for the key it was about`() throws {
        var approval = Self.approval(of: [Self.lena])
        approval.noteDecision(true, aboutDevice: 1, of: Self.lena)
        let device = try #require(approval.rows.first?.device)
        approval.noteFailure("The store is full.", of: device)
        #expect(approval.rows.first?.isApproved == true)

        let changed = OMEMODeviceInfo(
            peerJID: Self.lena, deviceID: 1, fingerprint: "05" + String(repeating: "cd", count: 32), trustLevel: .undecided, versions: []
        )
        approval.noteFailure("The key changed.", of: changed)

        #expect(approval.rows.first?.isApproved == nil)
        #expect(!approval.isReady)
    }
}
