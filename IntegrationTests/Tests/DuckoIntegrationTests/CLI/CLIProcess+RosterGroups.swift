import Foundation
import Testing

extension CLIProcess {
    /// The roster record of `jid` on the seeded account, read with `roster list`. Fails the test when the listing fails
    /// or does not list `jid`.
    func rosterRecord(of jid: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> [String: String] {
        let listed = try await run(["roster", "list", "--output", "json"])
        try #require(listed.exitCode == 0, Comment(rawValue: listed.stdout + listed.stderr), sourceLocation: sourceLocation)
        return try #require(
            try listed.jsonRecords(sourceLocation: sourceLocation).first { $0["type"] == "contact" && $0["jid"] == jid },
            Comment(rawValue: "\(jid) is not in the roster"), sourceLocation: sourceLocation
        )
    }

    /// The groups `jid` holds on the seeded account's roster, as `rosterRecord(of:)` reads them.
    func rosterGroups(of jid: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Set<String> {
        let record = try await rosterRecord(of: jid, sourceLocation: sourceLocation)
        return Set((record["groups"] ?? "").components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }

    /// Reads the groups `jid` holds now and registers a cleanup that gives them back. Call it before the first change.
    func restoreGroupsOnCleanup(of jid: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let groups = try await rosterGroups(of: jid, sourceLocation: sourceLocation)
        let options = groups.isEmpty ? ["--clear"] : groups.sorted().flatMap { ["--set", $0] }
        addCleanup { _ = try? await self.run(["roster", "group", jid] + options) }
    }
}
