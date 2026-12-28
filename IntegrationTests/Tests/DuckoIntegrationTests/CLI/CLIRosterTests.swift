import DuckoXMPP
import Foundation
import Testing

extension DuckoIntegrationTests.CLILayer {
    struct CLIRosterTests {
        private func assertCompleted(_ stdout: String, operation: String, jid: String) throws {
            let objects = try stdout.split(separator: "\n").map { line in
                try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: String])
            }
            let results = objects.filter { $0["type"] == "roster_command" }
            #expect(results.count == 1)
            #expect(results.first?["operation"] == operation)
            #expect(results.first?["jid"] == jid)
            #expect(results.first?["remote_status"] == "confirmed")
            #expect(results.first?["local_status"] == "synchronized")
            #expect(results.first?["result"] == "complete")
        }

        @Test
        @MainActor func `roster list reports current contacts`() async throws {
            try await CLIProcess.withProcess { cli in
                let alice = TestCredentials.alice
                try await cli.seedAccount(alice)

                let listed = try await cli.run(["roster", "list", "--output", "json"])
                #expect(listed.exitCode == 0)

                // Each non-empty line is one flat [String: String] JSON
                // object with a "type" discriminator (see
                // `JSONFormatterTests`). Don't assert a specific
                // contact: the alice baseline is operator-managed (see
                // `TestCredentials`) and may be empty on fresh setups.
                let lines = listed.stdout.split(separator: "\n", omittingEmptySubsequences: true)
                for line in lines {
                    let data = try #require(String(line).data(using: .utf8))
                    _ = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
                }
            }
        }

        @Test
        @MainActor func `roster group sets, adds, moves and clears a contact's groups`() async throws {
            try await CLIProcess.withProcess { cli in
                let bob = TestCredentials.bob.jid
                try await cli.seedAccount(TestCredentials.alice)
                try await cli.restoreGroupsOnCleanup(of: bob)

                let steps: [([String], Set<String>)] = [
                    (["--set", "Friends", "--set", "Work"], ["Friends", "Work"]),
                    (["--add", "Family"], ["Friends", "Work", "Family"]),
                    (["--remove", "Friends", "--add", "Close Friends"], ["Work", "Family", "Close Friends"]),
                    (["--clear"], [])
                ]
                for (options, expected) in steps {
                    let changed = try await cli.run(["roster", "group", bob] + options + ["--output", "json"])
                    #expect(changed.exitCode == 0, Comment(rawValue: changed.stdout + changed.stderr))
                    try assertCompleted(changed.stdout, operation: "update", jid: bob)

                    #expect(try await cli.rosterGroups(of: bob) == expected, "after \(options)")
                }
            }
        }

        @Test
        @MainActor func `roster group without a change is a usage error that never connects`() async throws {
            try await CLIProcess.withProcess { cli in
                try await cli.seedAccount(TestCredentials.alice)
                let started = ContinuousClock.now
                let run = try await cli.run(["roster", "group", TestCredentials.bob.jid])
                #expect(run.exitCode == 64)
                #expect(run.stderr.contains("--set, --add, --remove, or --clear"))
                #expect(started.duration(to: .now) < .seconds(5))
            }
        }

        @Test(.enabled(if: TestCredentials.isDaveAvailable, TestCredentials.skipReason("The Dave credentials")))
        @MainActor func `roster add inserts a contact`() async throws {
            try await CLIProcess.withProcess { cli in
                let alice = TestCredentials.alice
                let dave = TestCredentials.dave
                try await cli.seedAccount(alice)

                // Register cleanup before the mutation so a thrown
                // assertion or a transient server failure can't leave
                // dave in alice's real roster across runs (mirrors
                // `Protocol/RosterTests`).
                await cli.addCleanup {
                    _ = try? await cli.run(["roster", "remove", dave.jid])
                }

                let rosterAdd = try await cli.run(["roster", "add", dave.jid, "--output", "json"])
                #expect(rosterAdd.exitCode == 0)
                try assertCompleted(rosterAdd.stdout, operation: "add", jid: dave.jid)

                let listed = try await cli.run(["roster", "list", "--output", "plain"])
                #expect(listed.exitCode == 0)
                #expect(listed.stdout.contains(dave.jid))
            }
        }

        @Test(.enabled(if: TestCredentials.isDaveAvailable, TestCredentials.skipReason("The Dave credentials")))
        @MainActor func `roster remove deletes a contact`() async throws {
            try await CLIProcess.withProcess { cli in
                let alice = TestCredentials.alice
                let dave = TestCredentials.dave
                try await cli.seedAccount(alice)

                // Belt-and-braces cleanup so neither the add-then-throw path
                // (after add succeeds) nor the post-remove-then-throw path
                // (after the remove returns success but a later assertion
                // throws) can leave dave in alice's roster.
                await cli.addCleanup {
                    _ = try? await cli.run(["roster", "remove", dave.jid])
                }

                let rosterAdd = try await cli.run(["roster", "add", dave.jid, "--output", "json"])
                #expect(rosterAdd.exitCode == 0)
                try assertCompleted(rosterAdd.stdout, operation: "add", jid: dave.jid)

                let rosterRemove = try await cli.run(["roster", "remove", dave.jid, "--output", "json"])
                #expect(rosterRemove.exitCode == 0)
                try assertCompleted(rosterRemove.stdout, operation: "remove", jid: dave.jid)

                let listed = try await cli.run(["roster", "list", "--output", "plain"])
                #expect(listed.exitCode == 0)
                #expect(!listed.stdout.contains(dave.jid))
            }
        }

        @Test(.enabled(if: TestCredentials.isDaveAvailable, TestCredentials.skipReason("The Dave credentials")))
        @MainActor func `REPL /deny revokes a subscription request from a peer`() async throws {
            // Hybrid harness: dave runs in-process so the harness can drive
            // RosterModule.subscribe directly and observe alice's revocation
            // event; alice runs in a child CLI process so `/deny` exercises
            // the actual REPL surface end-to-end.
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: ["dave": TestCredentials.dave])

                let dave = try #require(harness.accounts["dave"])
                let aliceJID = try harness.jid(for: TestCredentials.alice)
                let daveJID = try harness.jid(for: TestCredentials.dave)
                let daveRoster = try await harness.module(RosterModule.self, for: "dave")

                // `addCleanup` is `@MainActor`-isolated; the `sending`
                // `CLIProcess.withProcess` closure body is not.
                // Register before any mutation so a partial-failure path
                // still scrubs Dave's roster.
                harness.addCleanup { _ = try? await daveRoster.removeContact(jid: aliceJID) }

                try await CLIProcess.withProcess { aliceCLI in
                    let aliceREPL = try await REPLSession.start(cli: aliceCLI, credentials: TestCredentials.alice)
                    await aliceCLI.addCleanup { await aliceREPL.terminate() }
                    await aliceCLI.addCleanup {
                        try? await aliceREPL.send("/remove \(daveJID)")
                    }

                    // Dave subscribes to alice.
                    try await daveRoster.subscribe(to: aliceJID)

                    // Alice sees the subscription request prompt on stdout.
                    _ = try await aliceREPL.waitForOutput(
                        containing: "Subscription request from \(daveJID)",
                        timeout: TestTimeout.subscriptionRequestProbe
                    )

                    // Alice denies via REPL.
                    try await aliceREPL.send("/deny \(daveJID)")
                    _ = try await aliceREPL.waitForOutput(
                        containing: "Denied subscription from \(daveJID)"
                    )

                    // Dave sees the revocation.
                    _ = try await dave.waitForEvent { event in
                        if case let .presenceSubscriptionRevoked(from) = event, from == aliceJID {
                            return true
                        }
                        return false
                    }
                }
            }
        }
    }
}
