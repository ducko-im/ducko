import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCLI

/// `/omemo-trust` and `/omemo-untrust` change a stored device's trust as `omemo trust` and `omemo untrust` do, where a trust
/// is for the key the session printed.
@MainActor
struct OMEMOTrustREPLTests {
    private static let bob = "bob@example.com"

    /// A session with nothing held, Trust On First Use off, and bob's device 7 undecided.
    private static func withUndecidedDevice(_ body: (REPLContext, OMEMOServerFixture) async throws -> Void) async throws {
        let server = try await OMEMOServerFixture(devices: [bob: [7]])
        try await withBobsChat(messages: [], omemoServer: server, trustOnFirstUse: false, formatter: PlainFormatter()) { context, _ in
            try await body(context, server)
        }
    }

    private static func display(_ server: OMEMOServerFixture) throws -> String {
        try OMEMODeviceInfo.formatFingerprint(server.fingerprint(of: 7, ownedBy: bob))
    }

    private static func storedFingerprints(_ server: OMEMOServerFixture) async throws -> [String] {
        try await server.store.loadAllDevices(for: bob, accountJID: server.account).filter { $0.trustLevel != .undecided }.map(\.fingerprint)
    }

    @Test func `a device is untrusted and trusted again`() async throws {
        let context = try await OMEMODevicesREPLTests.context(formatter: PlainFormatter(), storing: [7])

        let untrusted = await omemoTrustREPLLines("bob@example.com 7", context: context, untrusting: true)
        let listedUntrusted = await omemoDevicesREPLLines("bob@example.com", context: context)
        let trusted = await omemoTrustREPLLines("bob@example.com 7", context: context, untrusting: false)
        let listedTrusted = await omemoDevicesREPLLines("bob@example.com", context: context)

        #expect(untrusted == ["Untrusted device 7 for bob@example.com."])
        #expect(listedUntrusted.first?.contains("[untrusted]") == true)
        #expect(trusted == ["Trusted device 7 for bob@example.com: \(OMEMODevicesREPLTests.displayFingerprint)"])
        #expect(listedTrusted.first?.contains("[trusted]") == true)
    }

    @Test func `a device the session never printed is not trusted, and the error says how to see it`() async throws {
        try await Self.withUndecidedDevice { context, server in
            let lines = await omemoTrustREPLLines("\(Self.bob) 7", context: context, untrusting: false)
            let stored = try await Self.storedFingerprints(server)

            #expect(lines == [
                "error: This session has not shown the fingerprint of device 7 for bob@example.com yet. Use /omemo-devices bob@example.com to see it first."
            ])
            #expect(stored.isEmpty)
        }
    }

    /// The server can offer another key between the listing and the decision.
    @Test(arguments: [false, true])
    func `a device is trusted under the key listed last, whatever it publishes by then`(listsAgain: Bool) async throws {
        try await Self.withUndecidedDevice { context, server in
            _ = await omemoDevicesREPLLines(Self.bob, context: context)
            let (first, firstShown) = try (server.fingerprint(of: 7, ownedBy: Self.bob), Self.display(server))
            try server.replaceKey(of: 7, ownedBy: Self.bob)
            if listsAgain { _ = await omemoDevicesREPLLines(Self.bob, context: context) }

            let lines = await omemoTrustREPLLines("\(Self.bob) 7", context: context, untrusting: false)

            #expect(try lines == ["Trusted device 7 for bob@example.com: \(listsAgain ? Self.display(server) : firstShown)"])
            #expect(try await Self.storedFingerprints(server) == [listsAgain ? server.fingerprint(of: 7, ownedBy: Self.bob) : first])
        }
    }

    @Test func `a later listing that could not read the key keeps the one listed before`() async throws {
        try await Self.withUndecidedDevice { context, server in
            _ = await omemoDevicesREPLLines(Self.bob, context: context)
            server.setBundle(.unreadable, of: 7, ownedBy: Self.bob)
            let listedAgain = await omemoDevicesREPLLines(Self.bob, context: context)

            let lines = await omemoTrustREPLLines("\(Self.bob) 7", context: context, untrusting: false)
            let stored = try await Self.storedFingerprints(server)

            #expect(listedAgain == ["  7  (no fingerprint)  [undecided]  OMEMO 2"])
            #expect(try lines == ["Trusted device 7 for bob@example.com: \(Self.display(server))"])
            #expect(try stored == [server.fingerprint(of: 7, ownedBy: Self.bob)])
        }
    }

    /// As when the device itself wrote meanwhile under the new key.
    @Test func `a device held under another key than the listed one is printed with it and trusted only then`() async throws {
        try await Self.withUndecidedDevice { context, server in
            _ = await omemoDevicesREPLLines(Self.bob, context: context)
            try server.replaceKey(of: 7, ownedBy: Self.bob)
            _ = try context.environment.omemoService.trustGuard(forAccountJID: server.account).prepareGrant(
                peer: #require(BareJID.parse(Self.bob)), deviceID: 7, fingerprint: server.fingerprint(of: 7, ownedBy: Self.bob)
            )

            let refused = await omemoTrustREPLLines("\(Self.bob) 7", context: context, untrusting: false)
            #expect(try await Self.storedFingerprints(server).isEmpty)
            let trusted = await omemoTrustREPLLines("\(Self.bob) 7", context: context, untrusting: false)

            let key = try Self.display(server)
            #expect(refused == ["error: The fingerprint does not match the key in use for this device", "  7  \(key)  [undecided]  OMEMO 2"])
            #expect(trusted == ["Trusted device 7 for bob@example.com: \(key)"])
        }
    }

    /// The reset names the new key, so the user has seen it.
    @Test func `a device is trusted under the new key a session reset named`() async throws {
        try await Self.withUndecidedDevice { context, server in
            _ = await omemoDevicesREPLLines(Self.bob, context: context)
            _ = await omemoTrustREPLLines("\(Self.bob) 7", context: context, untrusting: false)
            try server.replaceKey(of: 7, ownedBy: Self.bob)
            await handleOMEMOResetREPLCommand(Self.bob, context: context)
            // Read from the store, since a listing would show the new key itself.
            #expect(try await server.store.loadAllDevices(for: Self.bob, accountJID: server.account).map(\.trustLevel) == [.untrusted])

            let lines = await omemoTrustREPLLines("\(Self.bob) 7", context: context, untrusting: false)

            #expect(try lines == ["Trusted device 7 for bob@example.com: \(Self.display(server))"])
        }
    }

    @Test(arguments: ["bob@example.com", "bob@example.com seven", "bob@example.com 7 8"])
    func `anything but an address and a device id prints the usage`(arguments: String) async throws {
        let context = try await OMEMODevicesREPLTests.context(formatter: PlainFormatter(), storing: [7])

        #expect(await omemoTrustREPLLines(arguments, context: context, untrusting: false) == [PlainFormatter().formatUsageError("Usage: /omemo-trust <jid> <device-id>")])
        #expect(await omemoTrustREPLLines(arguments, context: context, untrusting: true) == [PlainFormatter().formatUsageError("Usage: /omemo-untrust <jid> <device-id>")])
    }

    /// Nobody saw a key before that, so there is none to trust.
    @Test(arguments: [OMEMOServerFixture.BundleAnswer.missing, .withoutPreKeys, .unreadable])
    func `a device listed without a key is neither trusted nor verified, and is trusted once a listing shows its key`(answer: OMEMOServerFixture.BundleAnswer) async throws {
        let bob = "bob@example.com"
        let server = try await OMEMOServerFixture(devices: [bob: [7]])
        server.setBundle(answer, of: 7, ownedBy: bob)
        try await withBobsChat(messages: [], omemoServer: server, trustOnFirstUse: false, formatter: PlainFormatter()) { context, _ in
            #expect(await omemoDevicesREPLLines(bob, context: context) == ["  7  (no fingerprint)  [undecided]  OMEMO 2"])

            let trusted = await omemoTrustREPLLines("\(bob) 7", context: context, untrusting: false)
            let verified = try await omemoVerifyREPLLines("\(bob) 7 \(server.fingerprint(of: 7, ownedBy: bob))", context: context)

            server.setBundle(.published, of: 7, ownedBy: bob)
            let trustedUnseen = await omemoTrustREPLLines("\(bob) 7", context: context, untrusting: false)
            #expect(try await Self.storedFingerprints(server).isEmpty)
            _ = await omemoDevicesREPLLines(bob, context: context)
            let trustedOnceShown = await omemoTrustREPLLines("\(bob) 7", context: context, untrusting: false)

            #expect(trusted == [
                "error: This session has not shown the fingerprint of device 7 for bob@example.com yet. Use /omemo-devices bob@example.com to see it first."
            ])
            #expect(verified == ["error: The key of device 7 for bob@example.com could not be read, so the device cannot be trusted."])
            #expect(trustedUnseen == trusted)
            #expect(try trustedOnceShown == ["Trusted device 7 for bob@example.com: \(Self.display(server))"])
        }
    }

    @Test func `verifying prints the key it is for, and another fingerprint changes nothing`() async throws {
        let context = try await OMEMODevicesREPLTests.context(formatter: PlainFormatter(), storing: [7])

        let refused = await omemoVerifyREPLLines("bob@example.com 7 00000000", context: context)
        let verified = await omemoVerifyREPLLines("bob@example.com 7 \(OMEMODevicesREPLTests.displayFingerprint)", context: context)

        #expect(refused == ["error: The fingerprint does not match the key of device 7 for bob@example.com."])
        #expect(verified == ["Verified device 7 for bob@example.com: \(OMEMODevicesREPLTests.displayFingerprint)"])
    }

    /// The user compared the key they type, so the listing need not have shown it.
    @Test func `a device is verified under a typed key newer than the listed one`() async throws {
        try await Self.withUndecidedDevice { context, server in
            _ = await omemoDevicesREPLLines(Self.bob, context: context)
            try server.replaceKey(of: 7, ownedBy: Self.bob)
            let key = try Self.display(server)

            let lines = await omemoVerifyREPLLines("\(Self.bob) 7 \(key)", context: context)

            #expect(lines == ["Verified device 7 for bob@example.com: \(key)"])
            #expect(try await Self.storedFingerprints(server) == [server.fingerprint(of: 7, ownedBy: Self.bob)])
        }
    }
}
