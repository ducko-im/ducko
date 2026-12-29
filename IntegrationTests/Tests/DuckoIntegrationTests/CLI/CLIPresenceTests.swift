import Darwin
import DuckoCore
import DuckoXMPP
import Foundation
import Testing

extension DuckoIntegrationTests.CLILayer {
    struct CLIPresenceTests {
        // MARK: - Shared Helper

        /// Wires `SubscriptionDance.subscribeAndApprove` to Alice's REPL
        /// surface (stdout for the request observation, `/approve` for the
        /// approve action). Extracted because inlining pushes the test body
        /// past SwiftLint's `function_body_length` cap.
        @MainActor
        private static func subscribeViaREPL(
            requester: SubscriptionEndpoint,
            approver: SubscriptionApprover,
            aliceREPL: REPLSession,
            onMutationDetected: @MainActor () async throws -> Void
        ) async throws {
            try await SubscriptionDance.subscribeAndApprove(
                requester: requester,
                approver: approver,
                waitForRequest: {
                    _ = try await aliceREPL.waitForOutput(
                        containing: "Subscription request from \(requester.jid)",
                        timeout: TestTimeout.subscriptionRequestProbe
                    )
                },
                approve: {
                    try await aliceREPL.send("/approve \(requester.jid)")
                },
                onMutationDetected: onMutationDetected
            )
        }

        @Test
        @MainActor func `ducko presence away echoes formatted presence locally`() async throws {
            try await CLIProcess.withProcess { cli in
                let alice = TestCredentials.alice
                try await cli.seedAccount(alice)

                // `Presence.run` connects, broadcasts, then disconnects,
                // so peer-observed presence is unreachable from this
                // command. Only verify alice's own echoed presence:
                // `PlainFormatter.formatPresence` emits "<jid> is
                // <status>: <message>".
                let output = try await cli.run([
                    "presence", "away", "BRB", "--output", "plain"
                ])
                #expect(output.exitCode == 0)
                #expect(output.stdout.contains("BRB"))
                #expect(output.stdout.contains("away"))
            }
        }

        @Test
        @MainActor func `REPL /status changes presence visible to a peer`() async throws {
            // Hybrid harness: bob runs in-process so the harness can drive
            // RosterModule directly and observe XMPPEvent streams; alice runs
            // in a child CLI process so `/status` exercises the actual REPL
            // surface end-to-end. Mirrors the protocol-layer
            // `setUpBobSubscribedToAlice` shape from `PresenceTests.swift`
            // but substitutes `REPLSession` for alice's side.
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: ["bob": TestCredentials.bob])

                // Hoist every MainActor-isolated read out of the sending
                // `CLIProcess.withProcess` closure — captured values can be
                // touched async-free inside, but `harness.accounts` /
                // `harness.jid` / `harness.module` cannot be called there.
                let bob = try #require(harness.accounts["bob"])
                let aliceJID = try harness.jid(for: TestCredentials.alice)
                let bobJID = try harness.jid(for: TestCredentials.bob)
                let bobEndpoint = try await SubscriptionEndpoint.resolve(credential: TestCredentials.bob, on: harness)

                try await CLIProcess.withProcess { aliceCLI in
                    let aliceREPL = try await REPLSession.start(cli: aliceCLI, credentials: TestCredentials.alice)
                    await aliceCLI.addCleanup { await aliceREPL.terminate() }

                    // Conditional cleanup registered via `onMutationDetected`
                    // so a failure during `/approve` or the fatal approval-push
                    // wait still tears down the just-mutated subscription. See
                    // `SubscriptionDance.subscribeAndApprove`.
                    try await Self.subscribeViaREPL(
                        requester: bobEndpoint,
                        approver: SubscriptionApprover(label: TestCredentials.alice.label, jid: aliceJID),
                        aliceREPL: aliceREPL,
                        onMutationDetected: {
                            harness.addCleanup { _ = try? await bobEndpoint.roster.removeContact(jid: aliceJID) }
                            await aliceCLI.addCleanup {
                                try? await aliceREPL.send("/remove \(bobJID)")
                            }
                        }
                    )

                    // Routing-confirmation barrier: §3.1.5/§3.1.6 leave alice's
                    // server still pushing roster + current presence after the
                    // approval, so the assertion below could race that flow and
                    // be silently dropped. Drive a unique sentinel through the
                    // live path and wait for bob to observe it before changing
                    // alice's `/status`. Mirrors the warm-up barrier inside
                    // `setUpBobSubscribedToAlice` in PresenceTests.
                    let warmup = "warmup-\(UUID().uuidString.prefix(8))"
                    try await aliceREPL.send("/status available \(warmup)")
                    _ = try await bob.waitForEvent { event in
                        if case let .presenceUpdated(from: _, presence) = event,
                           presence.status == warmup,
                           presence.presenceType == nil {
                            return true
                        }
                        return false
                    }

                    // Drive the asserting `/status` change through alice's REPL.
                    try await aliceREPL.send("/status away")
                    _ = try await bob.waitForEvent { event in
                        if case let .presenceUpdated(from: _, presence) = event,
                           presence.show == .away {
                            return true
                        }
                        return false
                    }

                    // Cross-check the service-layer projection so a regression
                    // in `PresenceService.mapPresence` would fail the test
                    // even if the raw event passed through unchanged. The
                    // `@MainActor in` annotation hops the predicate onto the
                    // main actor because `presenceService` is `@MainActor`-
                    // isolated and the surrounding sending closure is not.
                    try await bob.waitForCondition({ @MainActor in
                        harness.environment.presenceService.presence(for: aliceJID, accountID: bob.accountID) == .away
                    }, timeout: TestTimeout.event)
                }
            }
        }

        @Test
        @MainActor func `REPL /status with no args echoes current presence`() async throws {
            try await CLIProcess.withProcess { cli in
                let alice = TestCredentials.alice
                let aliceREPL = try await REPLSession.start(cli: cli, credentials: alice)
                await cli.addCleanup { await aliceREPL.terminate() }

                // Set a unique status+message first so the no-arg echo proves
                // it really read the current value (not just any default).
                let marker = "marker-\(UUID().uuidString.prefix(8))"
                try await aliceREPL.send("/status away \(marker)")
                // Wait for the formatted setup response (": <marker>" only
                // appears in the formatter output, not the PTY echo of the
                // user's input) — capturing the cursor before the setup
                // response drained would let the post-cursor wait below match
                // the warm-up output instead of the no-arg /status response.
                _ = try await aliceREPL.waitForOutput(containing: ": \(marker)")

                let cursor = await aliceREPL.cursor()
                try await aliceREPL.send("/status")
                _ = try await aliceREPL.waitForOutput(
                    containingAnyOf: [marker],
                    after: cursor
                )
            }
        }

        @Test
        @MainActor func `REPL /status rejects an unknown presence value`() async throws {
            try await CLIProcess.withProcess { cli in
                let alice = TestCredentials.alice
                let aliceREPL = try await REPLSession.start(cli: cli, credentials: alice)
                await cli.addCleanup { await aliceREPL.terminate() }

                let cursor = await aliceREPL.cursor()
                try await aliceREPL.send("/status bogus-status")
                // `CLIError.invalidPresenceStatus` prefixes the unknown value
                // with "Invalid presence status: " (see `CLIError`).
                _ = try await aliceREPL.waitForOutput(
                    containingAnyOf: ["Invalid presence status: bogus-status"],
                    after: cursor
                )
            }
        }

        @Test
        @MainActor func `ducko presence --for holds the window then exits 0`() async throws {
            try await CLIProcess.withProcess { cli in
                let alice = TestCredentials.alice
                try await cli.seedAccount(alice)

                // A short 2s window stays well under the 30s `cliCommand` timeout
                // even after the connect handshake.
                let output = try await cli.run([
                    "presence", "away", "--for", "2s", "--output", "plain"
                ])
                #expect(output.exitCode == 0)
                #expect(output.terminationReason == .exit)
                #expect(output.stdout.contains("away"))
            }
        }

        @Test
        @MainActor func `ducko presence --keep-alive exits 130 on SIGINT`() async throws {
            try await CLIProcess.withProcess { cli in
                let alice = TestCredentials.alice
                try await cli.seedAccount(alice)

                let handle = try await cli.spawn([
                    "presence", "away", "--keep-alive", "--output", "plain"
                ])
                // Deterministic readiness: the set-status line is on stdout only
                // after the presence has been broadcast — no fixed sleep.
                _ = try await handle.waitForStdout(containing: "away")

                await handle.sendSignal(SIGINT)
                let output = try await handle.awaitExit()
                // The trap turns SIGINT into a clean teardown + `ExitCode(130)`,
                // so the child exits normally (not killed by the signal).
                #expect(output.terminationReason == .exit)
                #expect(output.exitCode == 130)
            }
        }

        @Test
        @MainActor func `ducko presence --keep-alive exits 143 on SIGTERM`() async throws {
            try await CLIProcess.withProcess { cli in
                let alice = TestCredentials.alice
                try await cli.seedAccount(alice)

                let handle = try await cli.spawn([
                    "presence", "dnd", "--keep-alive", "--output", "plain"
                ])
                _ = try await handle.waitForStdout(containing: "dnd")

                await handle.sendSignal(SIGTERM)
                let output = try await handle.awaitExit()
                // SIGTERM is trapped too and mapped to the 143 convention via a clean teardown.
                #expect(output.terminationReason == .exit)
                #expect(output.exitCode == 143)
            }
        }

        @Test
        @MainActor func `ducko presence hold exits non-zero when the connect fails`() async throws {
            try await CLIProcess.withProcess { cli in
                // A closed loopback port fast-fails the connect with
                // ECONNREFUSED before the hold sleep, so `runPresenceHold`
                // rethrows the connect failure via its `.workFailed` branch.
                let port = try CLIProcess.reserveClosedLoopbackPort()
                try await cli.seedUnreachableAccount(
                    jid: "holdtest@example.com", host: "127.0.0.1", port: port
                )

                let output = try await cli.run([
                    "presence", "away", "--for", "5s", "--output", "plain"
                ])
                #expect(output.terminationReason == .exit)
                #expect(output.exitCode == 1)
                // The rethrown connect failure surfaces on stderr — pins the
                // exit 1 to the `.workFailed` branch rather than any other
                // generic-failure path. Avoid asserting the exact wording.
                #expect(!output.stderr.isEmpty)
            }
        }

        @Test
        @MainActor func `ducko presence --keep-alive exits 130 on SIGINT during a wedged connect`() async throws {
            try await CLIProcess.withProcess { cli in
                let stall = try LoopbackStallServer.start()
                await cli.addCleanup { await stall.shutdown() }
                try await cli.seedUnreachableAccount(
                    jid: "holdtest@example.com", host: "127.0.0.1", port: stall.port
                )

                let handle = try await cli.spawn([
                    "presence", "away", "--keep-alive", "--output", "plain"
                ])
                // The accepted connection proves the child reached
                // `client.connect` (after `InterruptMonitor.install`); the
                // silent server keeps it wedged pre-readiness so the signal
                // exercises the pre-readiness teardown branch.
                try await stall.waitForAcceptedConnection(timeout: TestTimeout.cliCommand)

                await handle.sendSignal(SIGINT)
                let output = try await handle.awaitExit()
                #expect(output.terminationReason == .exit)
                #expect(output.exitCode == 130)
            }
        }

        @Test
        @MainActor func `ducko presence --keep-alive exits 143 on SIGTERM during a wedged connect`() async throws {
            try await CLIProcess.withProcess { cli in
                let stall = try LoopbackStallServer.start()
                await cli.addCleanup { await stall.shutdown() }
                try await cli.seedUnreachableAccount(
                    jid: "holdtest@example.com", host: "127.0.0.1", port: stall.port
                )

                let handle = try await cli.spawn([
                    "presence", "dnd", "--keep-alive", "--output", "plain"
                ])
                try await stall.waitForAcceptedConnection(timeout: TestTimeout.cliCommand)

                await handle.sendSignal(SIGTERM)
                let output = try await handle.awaitExit()
                #expect(output.terminationReason == .exit)
                #expect(output.exitCode == 143)
            }
        }
    }
}
