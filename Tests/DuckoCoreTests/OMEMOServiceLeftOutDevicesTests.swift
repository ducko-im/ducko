import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private typealias Harness = UndecidedSendHarness

private let (bob, carol, dave, account) = (Harness.bob, Harness.carol, Harness.dave, Harness.account)

/// Whom a room's chat says its last encrypted message left out. Dave has a trusted device, so the messages go out.
@MainActor
struct OMEMOServiceLeftOutDevicesTests {
    /// Runs `body` after a message to a room of bob, carol and dave, whose `devices` are undecided.
    private func afterMessage(leavingOut devices: [BareJID: [UInt32]], _ body: (Harness) async throws -> Void) async throws {
        let harness = try await Harness.connect(
            devices: devices.merging([dave: [1]]) { $0 + $1 }, levels: [dave: [1: .trusted]], members: [bob, carol, dave]
        )
        try await harness.server.joinRoom(in: harness.environment)
        try await harness.perform(.message, inRoom: true)
        try await body(harness)
        await harness.close()
    }

    /// Whom the room shows as left out, such as "bob/2" for one who can read it on no device, "bob/2+" for one who can on
    /// another, and "carol" for one without a device.
    private func shown(_ harness: Harness) -> String {
        let leftOut = harness.environment.omemoService.leftOutDevices(inRoom: Harness.room.description, accountID: harness.accountID)
        return (leftOut?.people ?? []).map { person in
            let name = person.jid == testJIDString ? "me" : String(person.jid.prefix { $0 != "@" })
            let devices = person.undecidedDeviceIDs.isEmpty ? "" : "/" + person.undecidedDeviceIDs.map(String.init).joined(separator: ",")
            return name + devices + (person.hasApprovedDevice ? "+" : "")
        }.joined(separator: " ")
    }

    private func decide(_ isApproved: Bool, about deviceID: UInt32, of jid: BareJID, in harness: Harness) async throws {
        let service = harness.environment.omemoService
        if isApproved {
            try await service.trustDevice(
                accountID: harness.accountID, peerJID: jid.description, deviceID: deviceID,
                fingerprint: harness.server.fingerprint(of: deviceID, ownedBy: jid.description)
            )
        } else {
            try await service.untrustDevice(accountID: harness.accountID, peerJID: jid.description, deviceID: deviceID)
        }
    }

    @Test func `each decision takes its device out, and the last one its owner`() async throws {
        try await afterMessage(leavingOut: [bob: [2, 3], carol: [], account: [9]]) { harness in
            #expect(shown(harness) == "bob/2,3 carol me/9+")

            try await decide(true, about: 2, of: bob, in: harness)
            #expect(shown(harness) == "bob/3+ carol me/9+")
            // A withdrawn approval leaves bob without a device that can read the messages.
            try await decide(false, about: 2, of: bob, in: harness)
            #expect(shown(harness) == "bob/3 carol me/9+")
            try await decide(false, about: 3, of: bob, in: harness)
            #expect(shown(harness) == "carol me/9+")
            try await decide(true, about: 9, of: account, in: harness)
            #expect(shown(harness) == "carol")
        }
    }

    @Test func `a later message replaces whom an earlier one left out`() async throws {
        try await afterMessage(leavingOut: [bob: [2], carol: []]) { harness in
            try harness.server.setDevices([], of: bob.description)
            try harness.server.setDevices([4], of: carol.description)
            let module = try #require(await harness.environment.accountService.connectedClient(for: harness.accountID)?.module(ofType: OMEMOModule.self))
            for jid in [bob, carol] {
                _ = try await module.fetchListedDevices(of: jid, forceRefresh: true)
            }

            try await harness.perform(.message, inRoom: true)

            #expect(shown(harness) == "bob carol/4")
        }
    }

    @Test func `a dismissed notice comes back only when someone else is left out`() async throws {
        try await afterMessage(leavingOut: [bob: [2], carol: [3]]) { harness in
            try await decide(true, about: 3, of: carol, in: harness)
            harness.environment.omemoService.dismissLeftOutDevices(inRoom: Harness.room.description, accountID: harness.accountID)
            #expect(shown(harness).isEmpty)
            try await harness.perform(.message, inRoom: true)
            #expect(shown(harness).isEmpty)

            try harness.server.setDevices([3, 4], of: carol.description)
            let module = try #require(await harness.environment.accountService.connectedClient(for: harness.accountID)?.module(ofType: OMEMOModule.self))
            _ = try await module.fetchListedDevices(of: carol, forceRefresh: true)
            try await harness.perform(.message, inRoom: true)

            #expect(shown(harness) == "bob/2 carol/4+")
        }
    }

    @Test func `a further device of someone decided about after the dismissal brings the notice back`() async throws {
        try await afterMessage(leavingOut: [bob: [2], carol: [3]]) { harness in
            harness.environment.omemoService.dismissLeftOutDevices(inRoom: Harness.room.description, accountID: harness.accountID)
            try await decide(true, about: 3, of: carol, in: harness)
            #expect(shown(harness).isEmpty)

            try harness.server.setDevices([3, 4], of: carol.description)
            let module = try #require(await harness.environment.accountService.connectedClient(for: harness.accountID)?.module(ofType: OMEMOModule.self))
            _ = try await module.fetchListedDevices(of: carol, forceRefresh: true)
            try await harness.perform(.message, inRoom: true)

            #expect(shown(harness) == "bob/2 carol/4+")
        }
    }

    /// The chat's message field waits for the send to end, and the server is asked for an empty legacy list each time.
    @Test func `naming whom a message left out asks the server for no device list`() async throws {
        try await afterMessage(leavingOut: [bob: [2], carol: [3], account: [9]]) { harness in
            #expect(shown(harness) == "bob/2 carol/3 me/9+")

            let stanzas = await harness.sentStanzas()

            let message = try #require(stanzas.lastIndex { $0.hasPrefix("<message") })
            let listRequests = stanzas[message...].filter { stanza in
                stanza.contains("<items") && [XMPPNamespaces.omemoDevices, XMPPNamespaces.omemoLegacyDeviceList].contains { stanza.contains($0) }
            }
            #expect(listRequests.isEmpty)
        }
    }

    @Test func `a chat with one contact keeps nobody`() async throws {
        let harness = try await Harness.connect(devices: [bob: [1, 2]], levels: [bob: [1: .trusted]], asks: false)

        #expect(try await harness.outcome(of: .message) == "to bob/1, without bob/2")

        #expect(harness.environment.omemoService.leftOutRecords.isEmpty)
        await harness.close()
    }

    // MARK: - Reviewing

    @Test func `the review names the undecided devices with their keys, without those that publish none`() async throws {
        try await afterMessage(leavingOut: [bob: [2], carol: [3], account: [9]]) { harness in
            harness.server.setBundle(.withoutPreKeys, of: 3, ownedBy: carol.description)

            let devices = try await harness.environment.omemoService.undecidedDevicesLeftOut(inRoom: Harness.room.description, accountID: harness.accountID)

            #expect(devices.map(\.id) == ["\(bob)-2", "\(account)-9"])
            for device in devices {
                #expect(try device.fingerprint == harness.server.fingerprint(of: device.deviceID, ownedBy: device.peerJID))
            }
            #expect(shown(harness) == "bob/2 carol/3 me/9+")
        }
    }

    @Test(arguments: [OMEMOTrustLevel.trusted, .untrusted])
    func `a device that another process decided about is neither reviewed nor left out`(level: OMEMOTrustLevel) async throws {
        try await afterMessage(leavingOut: [bob: [2], carol: [3]]) { harness in
            try await harness.server.store.saveTrust(OMEMOTrust(
                accountJID: testJIDString, peerJID: bob.description, deviceID: 2,
                fingerprint: harness.server.fingerprint(of: 2, ownedBy: bob.description), trustLevel: level
            ))

            let devices = try await harness.environment.omemoService.undecidedDevicesLeftOut(inRoom: Harness.room.description, accountID: harness.accountID)

            #expect(devices.map(\.id) == ["\(carol)-3"])
            #expect(shown(harness) == "carol/3")
        }
    }

    @Test func `a device decided about while the message was on its way is not left out`() async throws {
        try await afterMessage(leavingOut: [bob: [2], carol: [3]]) { harness in
            let report = try #require(harness.reports.all.last)
            try await decide(true, about: 2, of: bob, in: harness)

            await harness.environment.chatService.onDevicesLeftOut?(report.conversation, report.leftOut)

            #expect(shown(harness) == "carol/3")
        }
    }
}
