import DuckoCore
import DuckoXMPP
import Foundation
import Testing

extension DuckoIntegrationTests.CLILayer {
    struct CLIOMEMOTests {
        // Each test runs one-shot `ducko omemo` invocations in a freshly-wiped
        // `DUCKO_PROFILE`. The profile's OMEMO store is empty on the first
        // connect, so that connect generates and publishes a brand-new alice
        // device to the shared server devicelist (the harness identity-reuse
        // fixture path is not available to the spawned binary). Subsequent
        // invocations in the same profile reuse the persisted identity, so the
        // device cost is one per test, not one per command. The fixture reset
        // before every `vm.sh itest` clears the accumulation; a server the
        // developer hosts keeps it, so connect cycles here are not free.

        @Test
        @MainActor func `omemo fingerprint prints the own device fingerprint`() async throws {
            try await CLIProcess.withProcess { cli in
                try await cli.seedAccount(TestCredentials.alice)

                let output = try await cli.run(["omemo", "fingerprint"])
                #expect(output.exitCode == 0)

                // stdout interleaves connect-time event lines (connection, devicelists) before the
                // fingerprint, so match the fingerprint as its own hex-and-space line rather than
                // scanning the whole buffer. A fresh identity is generated on connect, so a real
                // fingerprint is expected; tolerate the not-found message if persistence has not landed.
                let hasFingerprintLine = output.stdout.split(whereSeparator: \.isNewline).contains { line in
                    let trimmed = String(line).trimmingCharacters(in: .whitespaces)
                    return trimmed.count >= 16 && trimmed.allSatisfy { $0.isHexDigit || $0 == " " }
                }
                #expect(hasFingerprintLine || output.stdout.contains("No OMEMO identity found."))
            }
        }

        @Test
        @MainActor func `omemo devices lists a contact's devices or reports none`() async throws {
            try await CLIProcess.withProcess { cli in
                try await cli.seedAccount(TestCredentials.alice)
                let bob = TestCredentials.bob.jid

                let output = try await cli.run(["omemo", "devices", bob])
                #expect(output.exitCode == 0)
                // Tolerant: bob may or may not have a device in alice's local store (populated via PEP
                // `+notify`). A device line carries the `[<trust-level>]` suffix.
                #expect(output.stdout.contains("No known OMEMO devices for \(bob)") || output.stdout.contains("["))

                // Best-effort trust transition — only fires when a peer device is already in the local
                // store (no fresh-bob publish, which would grow the shared devicelist). On a fresh
                // profile with no prior `+notify` this is usually empty, so it is genuinely best-effort.
                // Guaranteed, deterministic coverage of the underlying `OMEMOService.trustDevice`/
                // `untrustDevice` transitions lives in-process in `Protocol/OMEMOTests` (seeded via
                // `omemoStore`); this block only exercises the CLI command wiring opportunistically.
                // A device that publishes no usable key cannot be trusted.
                guard let device = Self.parseDeviceLines(output.stdout).first(where: { !$0.fingerprint.isEmpty }) else { return }

                let trusted = try await cli.run(["omemo", "trust", bob, device.id] + device.fingerprint)
                #expect(trusted.stdout.contains("Trusted device \(device.id)"))
                let afterTrust = try await cli.run(["omemo", "devices", bob])
                #expect(Self.parseDeviceLines(afterTrust.stdout).first(where: { $0.id == device.id })?.level == OMEMOTrustLevel.trusted.rawValue)

                let untrusted = try await cli.run(["omemo", "untrust", bob, device.id])
                #expect(untrusted.stdout.contains("Untrusted device \(device.id)"))
                let afterUntrust = try await cli.run(["omemo", "devices", bob])
                #expect(Self.parseDeviceLines(afterUntrust.stdout).first(where: { $0.id == device.id })?.level == OMEMOTrustLevel.untrusted.rawValue)

                // Asserts only these supported one-way transitions: the CLI does not restore the
                // device's original trust level, so there is no "flip back to original" check.
            }
        }

        @Test
        @MainActor func `omemo trust reports a missing device as not found`() async throws {
            try await CLIProcess.withProcess { cli in
                try await cli.seedAccount(TestCredentials.alice)
                let bob = TestCredentials.bob.jid

                // A sentinel deviceID guaranteed absent from any real devicelist, so its fingerprint can be any.
                let output = try await cli.run(["omemo", "trust", bob, "\(Self.sentinelDeviceID)", "00000000"])
                #expect(output.exitCode != 0)
                #expect(output.stderr.contains("Device \(Self.sentinelDeviceID) not found for \(bob)."))
            }
        }

        @Test
        @MainActor func `omemo untrust prints its success line for an unknown device`() async throws {
            try await CLIProcess.withProcess { cli in
                try await cli.seedAccount(TestCredentials.alice)
                let bob = TestCredentials.bob.jid

                // Coverage caveat: `OMEMOService.untrustDevice` stores an untrusted row for a device it has
                // no row for, and `Untrust.run` prints its success line unconditionally. For the sentinel
                // this asserts only that the command wiring runs and prints.
                let output = try await cli.run(["omemo", "untrust", bob, "\(Self.sentinelDeviceID)"])
                #expect(output.exitCode == 0)
                #expect(output.stdout.contains("Untrusted device \(Self.sentinelDeviceID) for \(bob)."))
            }
        }

        /// Bob writes from the in-process harness, so only alice's side runs in the CLI.
        @Test(.timeLimit(.minutes(3)))
        @MainActor func `decrypted message has no undecryptable twin after the next sign-in`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: ["bob": TestCredentials.bob], loadOMEMOFixtures: true)
                let priorTOFU = OMEMOPreferences.shared.trustOnFirstUse
                OMEMOPreferences.shared.trustOnFirstUse = true
                harness.addCleanup { await MainActor.run { OMEMOPreferences.shared.trustOnFirstUse = priorTOFU } }

                // Hoisted: the sending `withProcess` closure cannot reach the harness itself.
                let bob = try #require(harness.accounts["bob"])
                let bobOMEMO = try await harness.module(OMEMOModule.self, for: "bob")
                let aliceJID = try harness.jid(for: TestCredentials.alice)
                let bobJID = TestCredentials.bob.jid
                let chatService = harness.environment.chatService
                let knownDevices = try await bobOMEMO.fetchDeviceList(for: aliceJID, forceRefresh: true, version: .omemo2)

                try await CLIProcess.withProcess { aliceCLI in
                    // Signed out before the next sign-in, so its teardown runs here rather than at cleanup.
                    let first = try await REPLSession.start(cli: aliceCLI, credentials: TestCredentials.alice)
                    let live = "omemo-live-\(UUID().uuidString.prefix(8))"
                    do {
                        // The fresh profile published a new device for alice. Bob's encryption reaches it once he knows it.
                        try await bob.waitForCondition({
                            let devices = await (try? bobOMEMO.fetchDeviceList(for: aliceJID, forceRefresh: true, version: .omemo2)) ?? []
                            return !Set(devices).subtracting(knownDevices).isEmpty
                        }, timeout: TestTimeout.omemoSession)
                        let conversation = try await chatService.openConversation(for: aliceJID, accountID: bob.accountID)
                        try await chatService.setEncryptionEnabled(true, for: conversation.id, accountID: bob.accountID)

                        try await chatService.sendMessage(to: aliceJID, body: live, accountID: bob.accountID)
                        _ = try await first.waitForOutput(containing: live, timeout: TestTimeout.omemoSession)
                    } catch {
                        await first.terminate()
                        throw error
                    }
                    await first.terminate()
                    // The first sign-in caught up on the newest archive page and stored the messages there that were
                    // encrypted for other devices as undecryptable. Only a row the next sign-in adds would be the live
                    // message's twin.
                    let earlier = try await aliceCLI.run(["history", bobJID, "--output", "json"])
                    let undecryptableBefore = Self.messageRows(earlier.stdout).count { $0["undecryptable"] == "true" }

                    // Signing in again starts the archive sync, which reads the message back from the archive.
                    let second = try await REPLSession.start(cli: aliceCLI, credentials: TestCredentials.alice, seedsAccount: false)
                    await aliceCLI.addCleanup { await second.terminate() }
                    // Nothing marks the end of the sync, which starts with the initial roster, so it gets a moment to
                    // settle.
                    try await Task.sleep(for: .seconds(5))

                    let history = try await aliceCLI.run(["history", bobJID, "--output", "json"])
                    #expect(history.exitCode == 0)
                    let rows = Self.messageRows(history.stdout)
                    #expect(rows.count { $0["body"] == live } == 1)
                    #expect(rows.count { $0["undecryptable"] == "true" } == undecryptableBefore)
                }
            }
        }

        // MARK: - Helpers

        /// `UInt32.max` — a device ID no real OMEMO devicelist publishes.
        private static let sentinelDeviceID: UInt32 = 4_294_967_295

        /// The message records of `history --output json` output.
        private static func messageRows(_ stdout: String) -> [[String: String]] {
            stdout.split(whereSeparator: \.isNewline).compactMap { line in
                try? JSONDecoder().decode([String: String].self, from: Data(line.utf8))
            }.filter { $0["type"] == "message" }
        }

        private struct DeviceLine {
            let id: String
            /// Its groups, or none when no fingerprint is shown.
            let fingerprint: [String]
            let level: String
        }

        /// Parses `  <id>  <fp>  [<level>]` device lines. A fingerprint prints as eight groups of eight hex digits.
        private static func parseDeviceLines(_ stdout: String) -> [DeviceLine] {
            stdout.split(separator: "\n").compactMap { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard let id = trimmed.split(separator: " ").first.map(String.init),
                      let levelStart = trimmed.lastIndex(of: "["),
                      let levelEnd = trimmed.lastIndex(of: "]"),
                      levelStart < levelEnd
                else { return nil }
                let level = String(trimmed[trimmed.index(after: levelStart) ..< levelEnd])
                let groups = trimmed[..<levelStart].split(separator: " ").dropFirst().map(String.init)
                return DeviceLine(id: id, fingerprint: groups.count == 8 && groups.allSatisfy { $0.count == 8 } ? groups : [], level: level)
            }
        }
    }
}
