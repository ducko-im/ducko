import Foundation
import Testing
@testable import DuckoCLI

/// What the built CLI says about its own messages on a server with stream management, which confirms what it received or
/// stays silent.
@MainActor
struct SendConfirmationProcessTests {
    /// The message settles only as the command disconnects, so the warning has to be printed before that returns.
    @Test(arguments: OutputFormat.allCases)
    func `a send the server never confirms ends with a warning, and history marks the message`(format: OutputFormat) async throws {
        try await withLoopbackServer(responder: EmptyRoster(), acknowledgement: .withheld, profile: "send-unconfirmed") { _, profile in
            let run = try await profile.run(["send", "bob@example.com", "hi", "--output", format.rawValue])

            #expect(run.reason == .exit && run.exitCode == 0, Comment(rawValue: run.output + run.errors))
            #expect(run.output.components(separatedBy: "This message may not have been sent").count == 2, Comment(rawValue: run.output))
            let history = try await profile.run(["history", "bob@example.com", "--output", "plain"])
            #expect(history.output.hasSuffix(": hi [unconfirmed]\n"), Comment(rawValue: history.output))
        }
    }

    @Test func `a send the server confirms ends without a warning, and history marks the message as sent`() async throws {
        try await withLoopbackServer(responder: EmptyRoster(), acknowledgement: .answered, profile: "send-confirmed") { _, profile in
            let run = try await profile.run(["send", "bob@example.com", "hi", "--output", "plain"])

            #expect(run.reason == .exit && run.exitCode == 0, Comment(rawValue: run.output + run.errors))
            #expect(!run.output.contains("may not have been sent"), Comment(rawValue: run.output))
            let history = try await profile.run(["history", "bob@example.com", "--output", "plain"])
            #expect(history.output.hasSuffix(": hi [sent]\n"), Comment(rawValue: history.output))
        }
    }

    @Test func `the REPL leaves a message on its way unmarked and warns about it as it quits`() async throws {
        try await withLoopbackServer(responder: EmptyRoster(), acknowledgement: .withheld, profile: "repl-unconfirmed") { _, profile in
            let run = try await profile.run(
                ["interactive", "--output", "json"], input: "send bob@example.com hi\n/history bob@example.com\n/search bob@example.com hi\nquit\n"
            )

            #expect(run.reason == .exit && run.exitCode == 0, Comment(rawValue: run.output + run.errors))
            let records = try jsonRecords(run.output)
            let shown = records.filter { $0["type"] == "message" }
            #expect(shown.map { $0["body"] } == ["hi", "hi"], Comment(rawValue: run.output))
            #expect(shown.allSatisfy { $0["sent"] == nil && $0["unconfirmed"] == nil }, Comment(rawValue: run.output))
            #expect(records.filter { $0["type"] == "send_unconfirmed" }.map { $0["to"] } == ["bob@example.com"], Comment(rawValue: run.output))
        }
    }
}
