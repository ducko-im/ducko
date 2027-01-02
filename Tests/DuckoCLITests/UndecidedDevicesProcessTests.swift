import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCLI

/// Answers as `OMEMOServerFixture` does, says that its room shows real addresses, and has no roster.
private struct OMEMOReplies: LoopbackIQResponder {
    let server: OMEMOServerFixture

    func reply(to element: DuckoXMPP.XMLElement, id: String) -> String? {
        if let room = server.room, element.attribute("to") == room, element.child(named: "query", namespace: XMPPNamespaces.discoInfo) != nil {
            return "<iq type='result' id='\(id)' from='\(room)'><query xmlns='\(XMPPNamespaces.discoInfo)'>"
                + "<identity category='conference' type='text'/><feature var='\(XMPPNamespaces.mucNonAnonymous)'/></query></iq>"
        }
        return server.reply(to: element.xmlString) ?? EmptyRoster().reply(to: element, id: id)
    }
}

/// What the built CLI does in an encrypted chat with bob, or a room with him, about devices nobody decided about, in a
/// profile whose preferences never held Trust On First Use.
@MainActor
struct UndecidedDevicesProcessTests {
    private static let bob = "bob@example.com"
    private static let room = "room@conference.example.com"

    /// Runs `body` with bob's `devices` on the server and the user's decisions about them in the profile.
    private static func withEncryptedChat(
        devices: [UInt32: OMEMOTrustLevel], publishing answer: OMEMOServerFixture.BundleAnswer = .published, inRoom: Bool = false,
        _ body: (LoopbackXMPPServer<OMEMOReplies>, ThrowawayProfile, OMEMOServerFixture) async throws -> Void
    ) async throws {
        let server = try await OMEMOServerFixture(devices: [bob: devices.keys.sorted()], room: inRoom ? room : nil, members: [bob])
        try server.setDevices([], of: server.account)
        for deviceID in devices.keys {
            server.setBundle(answer, of: deviceID, ownedBy: bob)
        }
        try await withLoopbackServer(responder: OMEMOReplies(server: server), profile: "undecided-devices") { loopback, profile in
            let store = try profile.makeStore()
            let account = try #require(try await store.fetchAccounts().first)
            try await store.upsertConversation(Conversation(
                id: UUID(), accountID: account.id, jid: #require(BareJID.parse(inRoom ? room : bob)), type: inRoom ? .groupchat : .chat, isMuted: false, unreadCount: 0,
                encryptionEnabled: true, createdAt: Date()
            ))
            let omemoStore = try profile.makeOMEMOStore()
            for (deviceID, level) in devices where level != .undecided {
                try await omemoStore.saveTrust(OMEMOTrust(
                    accountJID: server.account, peerJID: bob, deviceID: deviceID, fingerprint: server.fingerprint(of: deviceID, ownedBy: bob),
                    trustLevel: level
                ))
            }
            try await body(loopback, profile, server)
        }
    }

    /// The devices of each message that went out, by their owner, or nil for one in the clear.
    private static func sent(_ loopback: LoopbackXMPPServer<OMEMOReplies>) async -> [[String: [UInt32]]?] {
        await loopback.messages.map { OMEMOServerFixture.recipients(ofMessage: $0.xmlString) }
    }

    @Test(arguments: OutputFormat.allCases)
    func `a one-shot send goes to the trusted device and warns about the other one`(format: OutputFormat) async throws {
        try await Self.withEncryptedChat(devices: [7: .trusted, 8: .undecided]) { loopback, profile, _ in
            let run = try await profile.run(["send", Self.bob, "hi", "--output", format.rawValue])

            let output = Comment(rawValue: run.output + run.errors)
            #expect(run.reason == .exit && run.exitCode == 0, output)
            #expect(await Self.sent(loopback) == [[Self.bob: [7]]], output)
            let line = "OMEMO: can't read this message: bob@example.com (device 8). "
                + "To see and trust devices, run: ducko omemo devices <jid>, then ducko omemo trust <jid> <device-id> <fingerprint>"
            #expect(run.errors.contains(line) == (format != .json), output)
            #expect(!run.output.contains(line), output)
            if format == .json {
                let records = try jsonRecords(run.output)
                #expect(records.filter { $0["type"] == "omemo_devices_left_out" }.map { $0["conversation"] } == [Self.bob], output)
                #expect(records.count { $0["type"] == "message" } == 1, output)
            }
        }
    }

    struct Refusal: Sendable, CustomTestStringConvertible {
        let level: OMEMOTrustLevel
        let answer: OMEMOServerFixture.BundleAnswer
        let message: String

        var hasKeys: Bool {
            answer == .published
        }

        var testDescription: String {
            "\(level) \(answer)"
        }
    }

    private nonisolated static let refusals = [
        Refusal(
            level: .undecided, answer: .published,
            message: "Cannot send: you have not decided yet which devices may read your messages. Decide about the devices first."
        ),
        Refusal(level: .untrusted, answer: .published, message: "Cannot send: none of the contact's devices is trusted. Trust one of them first."),
        Refusal(level: .undecided, answer: .missing, message: "None of the recipient's devices can receive encrypted messages")
    ]

    @Test(arguments: refusals, [OutputFormat.plain, .json])
    func `a one-shot send without a trusted device fails, sends nothing and lists the devices`(refusal: Refusal, format: OutputFormat) async throws {
        try await Self.withEncryptedChat(devices: [7: refusal.level], publishing: refusal.answer) { loopback, profile, server in
            let run = try await profile.run(["send", Self.bob, "hi", "--output", format.rawValue])

            let output = Comment(rawValue: run.output + run.errors)
            #expect(run.reason == .exit && run.exitCode != 0, output)
            #expect(await Self.sent(loopback).isEmpty, output)
            #expect(run.errors.contains("Error: \(refusal.message)"), output)
            let fingerprint = try server.fingerprint(of: 7, ownedBy: Self.bob)
            #expect(run.errors.contains("To trust a device, run: ducko omemo trust <jid> <device-id> <fingerprint>") == refusal.hasKeys, output)
            if format == .json {
                let records = try jsonRecords(run.output).filter { ["omemo_device", "error"].contains($0["type"]) }
                #expect(records.map { $0["type"] } == ["omemo_device", "error"], output)
                #expect(records.first?["device_id"] == "7", output)
                #expect(records.first?["trust"] == refusal.level.rawValue, output)
                #expect(records.first?["fingerprint"] == (refusal.hasKeys ? fingerprint : nil), output)
            } else {
                let key = refusal.hasKeys ? OMEMODeviceInfo.formatFingerprint(fingerprint) : "(no fingerprint)"
                #expect(run.errors.contains("  7  \(key)  [\(refusal.level.rawValue)]"), output)
                #expect(!run.output.contains("[\(refusal.level.rawValue)]"), output)
            }
        }
    }

    /// Nothing can be trusted in the room's own prompt, so both name the command for it.
    @Test(arguments: [false, true])
    func `a room message nobody could read lists the members' devices`(joining: Bool) async throws {
        try await Self.withEncryptedChat(devices: [7: .undecided], inRoom: true) { loopback, profile, server in
            let run = if joining {
                try await profile.run(["room", "join", Self.room, "--output", "plain"], input: "send hi\nquit\n")
            } else {
                try await profile.run(["room", "send", Self.room, "hi", "--output", "plain"])
            }

            let output = Comment(rawValue: run.output + run.errors)
            #expect((run.exitCode == 0) == joining, output)
            #expect(await Self.sent(loopback).isEmpty, output)
            let key = try OMEMODeviceInfo.formatFingerprint(server.fingerprint(of: 7, ownedBy: Self.bob))
            let listed = joining ? run.output : run.errors
            #expect(listed.contains("bob@example.com:\n  7  \(key)  [undecided]  OMEMO 2\n"), output)
            #expect(run.errors.contains("To trust a device, run: ducko omemo trust <jid> <device-id> <fingerprint>\n"), output)
        }
    }

    /// The trust has to name the key, since the server can offer another one at any time.
    @Test func `a device is trusted only by the fingerprint of its key, in either form`() async throws {
        try await Self.withEncryptedChat(devices: [7: .undecided, 8: .undecided]) { loopback, profile, server in
            let raw = try server.fingerprint(of: 7, ownedBy: Self.bob)
            let grouped = try OMEMODeviceInfo.formatFingerprint(server.fingerprint(of: 8, ownedBy: Self.bob))
            let trust = { (arguments: [String]) in try await profile.run(["omemo", "trust", Self.bob] + arguments + ["--output", "plain"]) }

            let refused = try await trust(["7"] + grouped.split(separator: " ").map(String.init))
            let stored = try await profile.makeOMEMOStore().loadAllDevices(for: Self.bob, accountJID: server.account)
            let trustedRaw = try await trust(["7", raw])
            let trustedGrouped = try await trust(["8"] + grouped.uppercased().split(separator: " ").map(String.init))
            _ = try await profile.run(["send", Self.bob, "hi", "--output", "plain"])

            #expect(refused.exitCode == 1 && !refused.output.contains("Trusted"), Comment(rawValue: refused.output))
            #expect(refused.errors.contains("The fingerprint does not match the key of device 7 for bob@example.com."), Comment(rawValue: refused.errors))
            #expect(stored.allSatisfy { $0.trustLevel == .undecided })
            #expect(trustedRaw.output.hasSuffix("Trusted device 7 for bob@example.com: \(OMEMODeviceInfo.formatFingerprint(raw))\n"), Comment(rawValue: trustedRaw.errors))
            #expect(trustedGrouped.output.hasSuffix("Trusted device 8 for bob@example.com: \(grouped)\n"), Comment(rawValue: trustedGrouped.errors))
            #expect(await Self.sent(loopback) == [[Self.bob: [7, 8]]])
        }
    }

    @Test func `a device is verified only by the fingerprint of its key`() async throws {
        try await Self.withEncryptedChat(devices: [7: .undecided, 8: .undecided]) { _, profile, server in
            let keys = try [7, 8].map { try OMEMODeviceInfo.formatFingerprint(server.fingerprint(of: $0, ownedBy: Self.bob)) }
            let verify = { (key: String) in
                try await profile.run(["omemo", "verify", Self.bob, "7"] + key.split(separator: " ").map(String.init) + ["--output", "plain"])
            }
            let decided = {
                try await profile.makeOMEMOStore().loadAllDevices(for: Self.bob, accountJID: server.account).filter { $0.trustLevel != .undecided }
            }

            let refused = try await verify(keys[1])
            let decidedAfterRefusal = try await decided()
            let verified = try await verify(keys[0])

            #expect(refused.exitCode == 1 && !refused.output.contains("Verified"), Comment(rawValue: refused.output))
            #expect(refused.errors.contains("The fingerprint does not match the key of device 7 for bob@example.com."), Comment(rawValue: refused.errors))
            #expect(decidedAfterRefusal.isEmpty)
            #expect(verified.exitCode == 0, Comment(rawValue: verified.errors))
            #expect(verified.output.hasSuffix("Verified device 7 for bob@example.com: \(keys[0])\n"), Comment(rawValue: verified.output))
            let stored = try await decided()
            #expect(stored.map(\.deviceID) == [7])
            #expect(stored.map(\.trustLevel) == [.verified])
            #expect(stored.map { OMEMODeviceInfo.formatFingerprint($0.fingerprint) } == [keys[0]])
        }
    }

    @Test func `a trust without a fingerprint fails with the usage before it connects`() async throws {
        try await Self.withEncryptedChat(devices: [7: .undecided]) { loopback, profile, _ in
            let run = try await profile.run(["omemo", "trust", Self.bob, "7"])

            #expect(run.exitCode == 64, Comment(rawValue: run.errors))
            #expect(run.errors.contains("Missing expected argument '<fingerprint> ...'"), Comment(rawValue: run.errors))
            #expect(await !loopback.authenticated)
        }
    }

    /// The new device waits for its decision although the other one is trusted.
    @Test func `the REPL holds a message, lists the devices and sends it after the last decision`() async throws {
        try await Self.withEncryptedChat(devices: [7: .trusted, 8: .undecided]) { loopback, profile, server in
            let run = try await profile.run(
                ["interactive", "--output", "plain"], input: "send \(Self.bob) hi\n/omemo-trust \(Self.bob)\nquit\n"
            )

            let output = Comment(rawValue: run.output + run.errors)
            #expect(run.exitCode == 0, output)
            let key = try OMEMODeviceInfo.formatFingerprint(server.fingerprint(of: 8, ownedBy: Self.bob))
            #expect(run.output.contains("""
            error: Cannot send: you have not decided yet which devices may read your messages. Decide about the devices first.
              8  \(key)  [undecided]  OMEMO 2
            Held until you decide about each device. /omemo-trust bob@example.com trusts them all, and /omemo-untrust <jid> <device-id> refuses one.
            Trusted device 8 for bob@example.com: \(key)

            """), output)
            #expect(run.output.contains("-> bob@example.com: hi\n"), output)
            #expect(await Self.sent(loopback) == [[Self.bob: [7, 8]]], output)
        }
    }

    /// One it cannot ask about, so there is nothing to trust either.
    @Test func `the REPL names a device without usable keys at each message and sends to the other one`() async throws {
        try await Self.withEncryptedChat(devices: [7: .trusted, 8: .undecided]) { loopback, profile, server in
            server.setBundle(.missing, of: 8, ownedBy: Self.bob)

            let run = try await profile.run(["interactive", "--output", "plain"], input: "send \(Self.bob) hi\nquit\n")

            let output = Comment(rawValue: run.output + run.errors)
            #expect(await Self.sent(loopback) == [[Self.bob: [7]]], output)
            #expect(run.errors.contains("OMEMO: can't read this message: bob@example.com (device 8)\n"), output)
        }
    }

    /// One-shot commands read it too.
    @Test func `the preference for Trust On First Use is kept for later commands`() async throws {
        try await Self.withEncryptedChat(devices: [7: .undecided]) { loopback, profile, _ in
            let refused = try await profile.run(["send", Self.bob, "hi", "--output", "plain"])
            let set = try await profile.run(["interactive", "--output", "plain"], input: "/pref tofu\n/pref tofu on\nquit\n")
            let sent = try await profile.run(["send", Self.bob, "hi", "--output", "plain"])

            #expect(refused.exitCode != 0)
            // Something that happens in the session, such as the end of the encryption setup, can print between the two.
            #expect(set.output.contains("Trust On First Use: off\n"), Comment(rawValue: set.output))
            #expect(set.output.contains("Trust On First Use enabled.\n"), Comment(rawValue: set.output))
            #expect(sent.exitCode == 0, Comment(rawValue: sent.errors))
            #expect(await Self.sent(loopback) == [[Self.bob: [7]]])
        }
    }
}
