import Foundation
import Testing

extension DuckoIntegrationTests.CLILayer {
    struct CLIREPLTests {
        @Test
        @MainActor func `REPL starts and prints the connection banner`() async throws {
            try await CLIProcess.withProcess { aliceCLI in
                let alice = TestCredentials.alice
                let session = try await REPLSession.start(cli: aliceCLI, credentials: alice)
                await aliceCLI.addCleanup { await session.terminate() }

                // `REPLSession.start` already waits for the banner; assert
                // the prefix that the REPL bootstrap prints on a
                // successful connect.
                let snapshot = await session.snapshot()
                #expect(snapshot.contains("Connected. Type 'help' for commands"))
            }
        }

        @Test
        @MainActor func `REPL send and receive cycle works`() async throws {
            try await CLIProcess.withProcessPair { aliceCLI, bobCLI in
                let alice = TestCredentials.alice
                let bob = TestCredentials.bob

                let aliceREPL = try await REPLSession.start(cli: aliceCLI, credentials: alice)
                await aliceCLI.addCleanup { await aliceREPL.terminate() }

                let bobREPL = try await REPLSession.start(cli: bobCLI, credentials: bob)
                await bobCLI.addCleanup { await bobREPL.terminate() }

                let ping = "ping-\(UUID().uuidString.prefix(8))"
                let pong = "pong-\(UUID().uuidString.prefix(8))"

                try await aliceREPL.send("send \(bob.jid) \(ping)")
                _ = try await bobREPL.waitForOutput(containing: ping, timeout: TestTimeout.replOutput)

                try await bobREPL.send("send \(alice.jid) \(pong)")
                _ = try await aliceREPL.waitForOutput(containing: pong, timeout: TestTimeout.replOutput)
            }
        }

        @Test
        @MainActor func `REPL /roster /status /history /who produce output`() async throws {
            try await CLIProcess.withProcess { aliceCLI in
                let alice = TestCredentials.alice

                // The PTY makes `OutputFormat.defaultForTerminal` resolve
                // to `.ansi`, but the assertions below pin
                // `PlainFormatter` markers (`[+]`/`[~]`/`[-]` and
                // `--- group ---` headers). `ANSIFormatter` renders
                // presence as colored `●`/`○` dots, so pin the REPL to
                // plain output.
                let session = try await REPLSession.start(
                    cli: aliceCLI, credentials: alice, arguments: ["--output", "plain"]
                )
                await aliceCLI.addCleanup { await session.terminate() }

                // `/roster`: prints either a group header
                // ("--- <group name> (<count>) ---" via
                // `PlainFormatter.formatGroupHeader`) or "No contacts in
                // roster." when the roster is empty. Either marker
                // proves the command ran.
                try await session.send("/roster")
                _ = try await session.waitForOutput(
                    containingAnyOf: ["---", "No contacts in roster."],
                    timeout: TestTimeout.replOutput
                )

                // `/status` (no args) echoes alice's own presence via
                // `PlainFormatter.formatPresence` ("<jid> is <status>").
                try await session.send("/status")
                _ = try await session.waitForOutput(
                    containing: "\(alice.jid) is ",
                    timeout: TestTimeout.replOutput
                )

                // `/history <jid>` rejects a bare invocation with a
                // usage hint. Pass a JID so the handler proceeds and
                // prints either a row or "No messages found." (via
                // `printHistory` in `HistoryHelpers`). Signing in catches
                // up on the newest archive page, so ask for an address no
                // account has written to and pin the empty-state string.
                let stranger = "inttest-\(UUID().uuidString.prefix(8).lowercased())@\(TestCredentials.testServerDomain)"
                try await session.send("/history \(stranger)")
                _ = try await session.waitForOutput(
                    containing: "No messages found.",
                    timeout: TestTimeout.replOutput
                )

                // `/who` prints `PlainFormatter` presence-indicator
                // lines for online contacts, or "No contacts online."
                // when nobody is online. Capture a cursor before
                // sending so the assertion only matches output produced
                // by `/who`, not `[+]`/`[~]`/`[-]` markers already in
                // the buffer from `/roster`.
                let cursorBeforeWho = await session.cursor()
                try await session.send("/who")
                _ = try await session.waitForOutput(
                    containingAnyOf: ["No contacts online.", "[+]", "[~]", "[-]"],
                    after: cursorBeforeWho,
                    timeout: TestTimeout.replOutput
                )
            }
        }

        @Test
        @MainActor func `REPL /searchall finds a sent message and names its conversation and day`() async throws {
            try await CLIProcess.withProcess { aliceCLI in
                let alice = TestCredentials.alice
                let bob = TestCredentials.bob

                // Plain output, for the form of the line that introduces a
                // day: `--- <jid>, <day> (<n> matches) ---`.
                let session = try await REPLSession.start(
                    cli: aliceCLI, credentials: alice, arguments: ["--output", "plain"]
                )
                await aliceCLI.addCleanup { await session.terminate() }

                let word = "needle\(UUID().uuidString.prefix(8).lowercased())"
                let body = "searchall probe \(word) end"
                try await session.send("send \(bob.jid) \(body)")

                // The command is typed with part of the word only, so the
                // terminal echoing it back holds neither the day line nor
                // the whole text. The echo of the `send` above holds the
                // text and may land after the cursor, so the text has to
                // follow the day line, which only the search prints.
                let cursorBeforeSearch = await session.cursor()
                try await session.send("/searchall \(word.dropLast(3))")
                _ = try await session.waitForOutput(
                    containing: body,
                    behind: "--- \(bob.jid), ",
                    after: cursorBeforeSearch,
                    timeout: TestTimeout.replOutput
                )
            }
        }

        @Test
        @MainActor func `REPL /react adds and removes a reaction, and history shows it`() async throws {
            try await CLIProcess.withProcessPair { aliceCLI, bobCLI in
                let alice = TestCredentials.alice
                let bob = TestCredentials.bob

                let aliceREPL = try await REPLSession.start(
                    cli: aliceCLI, credentials: alice, arguments: ["--output", "plain"]
                )
                await aliceCLI.addCleanup { await aliceREPL.terminate() }

                let bobREPL = try await REPLSession.start(
                    cli: bobCLI, credentials: bob, arguments: ["--output", "plain"]
                )
                await bobCLI.addCleanup { await bobREPL.terminate() }

                let body = "react-\(UUID().uuidString.prefix(8))"
                try await bobREPL.send("send \(alice.jid) \(body)")
                _ = try await aliceREPL.waitForOutput(containing: body, timeout: TestTimeout.replOutput)

                // The message is the newest one, so nothing behind it in the
                // history belongs to another message.
                try await aliceREPL.send("/react \(bob.jid) 👍")
                _ = try await aliceREPL.waitForOutput(containing: "Added 👍 to message: ", timeout: TestTimeout.replOutput)
                _ = try await bobREPL.waitForOutput(containing: "reaction by \(alice.jid)", timeout: TestTimeout.replOutput)
                let cursorAfterAdding = await aliceREPL.cursor()
                try await aliceREPL.send("/history \(bob.jid)")
                _ = try await aliceREPL.waitForOutput(
                    containing: "[reactions: 👍 \(alice.jid)]",
                    behind: body,
                    after: cursorAfterAdding,
                    timeout: TestTimeout.replOutput
                )

                try await aliceREPL.send("/react \(bob.jid) 👍")
                _ = try await aliceREPL.waitForOutput(containing: "Removed 👍 from message: ", timeout: TestTimeout.replOutput)
                _ = try await bobREPL.waitForOutput(containing: "reactions removed by \(alice.jid)", timeout: TestTimeout.replOutput)
                let cursorAfterRemoving = await aliceREPL.cursor()
                try await aliceREPL.send("/history \(bob.jid)")
                // What `/status` prints next marks the end of the history.
                try await aliceREPL.send("/status")
                let output = try await aliceREPL.waitForOutput(
                    containing: "\(alice.jid) is ",
                    behind: body,
                    after: cursorAfterRemoving,
                    timeout: TestTimeout.replOutput
                )
                let lastPrinted = try #require(output.range(of: body, options: .backwards))
                #expect(!output[lastPrinted.upperBound...].contains("[reactions:"))
            }
        }
    }
}
