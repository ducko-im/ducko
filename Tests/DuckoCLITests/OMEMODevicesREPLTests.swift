import DuckoCore
import DuckoData
import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCLI

/// `/omemo-devices` prints what `omemo devices` prints for the one address it names.
@MainActor
struct OMEMODevicesREPLTests {
    private static let storedFingerprint = "0fd5e4fad8f18fa13f85465f9dc312c5c17d0c8242439220b6db11a5498f3ae9"
    static let displayFingerprint = "d9f71a68 33945da8 bda259e2 9a179ad2 e5092fe1 4d7372af 800da323 3b16ce4f"

    /// A REPL session for `alice@example.com`, offline, whose store holds bob's devices `deviceIDs`, trusted.
    static func context(formatter: any CLIFormatter, storing deviceIDs: [UInt32]) async throws -> REPLContext {
        let omemoStore = try SwiftDataOMEMOStore(modelContainer: ModelContainerFactory.makeContainer(inMemory: true))
        for deviceID in deviceIDs {
            try await omemoStore.saveTrust(OMEMOTrust(
                accountJID: "alice@example.com", peerJID: "bob@example.com", deviceID: deviceID,
                fingerprint: storedFingerprint, trustLevel: .trusted
            ))
        }
        return try await offlineREPLContext(formatter: formatter, omemoStore: omemoStore)
    }

    @Test func `each device is listed with its fingerprint and trust`() async throws {
        let context = try await Self.context(formatter: PlainFormatter(), storing: [7, 8])

        let lines = await omemoDevicesREPLLines("bob@example.com", context: context)

        #expect(lines.sorted() == [
            "  7  \(Self.displayFingerprint)  [trusted]",
            "  8  \(Self.displayFingerprint)  [trusted]"
        ])
    }

    @Test func `a device is one JSON record with its raw fingerprint and versions`() async throws {
        let context = try await Self.context(formatter: JSONFormatter(), storing: [7])

        let lines = await omemoDevicesREPLLines("bob@example.com", context: context)

        let line = try #require(lines.first)
        #expect(lines.count == 1)
        var object = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(object.removeValue(forKey: "versions") as? [String] == [])
        #expect(object as? [String: String] == [
            "type": "omemo_device", "jid": "bob@example.com", "device_id": "7",
            "fingerprint": Self.storedFingerprint, "display_fingerprint": Self.displayFingerprint, "trust": "trusted"
        ])
    }

    /// The account isn't connected, so the device lists can't be read, and the empty result says so.
    @Test func `an address without stored devices prints the empty result, saying the lists weren't read`() async throws {
        let context = try await Self.context(formatter: JSONFormatter(), storing: [])

        let lines = await omemoDevicesREPLLines("bob@example.com", context: context)

        #expect(lines == [JSONFormatter().formatEmptyResult(.omemoDevices(jid: "bob@example.com", accountID: context.accountID, isListed: false))])
    }

    /// The first list the user compares names each device's key, before any message went either way.
    @Test func `a device without a known key shows the one it publishes, and verifying it reads that device's key alone`() async throws {
        let bob = "bob@example.com"
        let server = try await OMEMOServerFixture(devices: [bob: [7, 8]])
        try await withBobsChat(messages: [], omemoServer: server, trustOnFirstUse: false) { context, transport in
            let bundleRequests = {
                await transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
                    .count { $0.contains(XMPPNamespaces.omemoBundles) && $0.contains("<items") && $0.contains(bob) }
            }

            let fingerprint = try server.fingerprint(of: 7, ownedBy: bob)
            let verified = await omemoVerifyREPLLines("\(bob) 7 \(OMEMODeviceInfo.formatFingerprint(fingerprint))", context: context)
            #expect(verified == [context.formatter.formatOMEMOTrustChange(jid: bob, deviceID: 7, trustLevel: .verified, fingerprint: fingerprint)])
            #expect(await bundleRequests() == 1)
            let records = try await omemoDevicesREPLLines(bob, context: context).map {
                try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
            }

            let fingerprints = try [7, 8].map { try server.fingerprint(of: $0, ownedBy: bob) }
            #expect(records.map { $0["fingerprint"] as? String } == fingerprints)
            #expect(records.map { $0["trust"] as? String } == ["verified", "undecided"])
        }
    }

    @Test(arguments: ["bob@example.com 7", "bob@example.com  extra"])
    func `more than one argument prints the usage`(arguments: String) async throws {
        let context = try await Self.context(formatter: PlainFormatter(), storing: [7])

        let lines = await omemoDevicesREPLLines(arguments, context: context)

        #expect(lines == [PlainFormatter().formatUsageError("Usage: /omemo-devices <jid>")])
    }
}
