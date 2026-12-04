import DuckoCore
import Foundation
import Testing
@testable import DuckoCLI
@testable import DuckoXMPP

struct AccountMoveTests {
    @Test(arguments: [["alice@example.com"], ["alice@example.com", "--to", "0"], ["--to", "1"]])
    func `account move needs an account and a place of at least 1`(arguments: [String]) {
        #expect(throws: (any Error).self) { try DuckoCLI.Account.Move.parse(arguments) }
    }
}

/// Runs the built CLI against a throwaway profile holding two accounts, added in the order alice, bob.
@MainActor
struct AccountMoveProcessTests {
    private func makeProfile(_ name: String) async throws -> ThrowawayProfile {
        let profile = try ThrowawayProfile(named: name)
        let store = try profile.makeStore()
        for (offset, jid) in ["alice@example.com", "bob@example.com"].enumerated() {
            try await store.saveAccount(Account(
                id: UUID(), jid: #require(BareJID.parse(jid)), isEnabled: true, connectOnLaunch: false,
                createdAt: Date(timeIntervalSince1970: 1000 + Double(offset))
            ))
        }
        return profile
    }

    private func listedJIDs(_ profile: ThrowawayProfile) async throws -> [String] {
        let list = try await profile.run(["account", "list", "--output", "json"])
        return try jsonRecords(list.output).compactMap { $0["jid"] }
    }

    @Test
    func `account move prints the new order, which account list then shows`() async throws {
        let profile = try await makeProfile("account-move")
        defer { profile.remove() }

        let run = try await profile.run(["account", "move", "bob@example.com", "--to", "1", "--output", "json"])

        #expect(run.exitCode == 0, Comment(rawValue: run.errors))
        #expect(try jsonRecords(run.output).compactMap { $0["jid"] } == ["bob@example.com", "alice@example.com"])
        #expect(try await listedJIDs(profile) == ["bob@example.com", "alice@example.com"])
    }

    @Test
    func `account move to the last place puts the account at the end`() async throws {
        let profile = try await makeProfile("account-move-last")
        defer { profile.remove() }

        let run = try await profile.run(["account", "move", "alice@example.com", "--to", "2"])

        #expect(run.exitCode == 0, Comment(rawValue: run.errors))
        #expect(try await listedJIDs(profile) == ["bob@example.com", "alice@example.com"])
    }

    @Test
    func `account move past the last account fails and leaves the order as it was`() async throws {
        let profile = try await makeProfile("account-move-past-end")
        defer { profile.remove() }

        let run = try await profile.run(["account", "move", "alice@example.com", "--to", "3"])

        #expect(run.exitCode == 1)
        #expect(run.errors.contains("Place 3 is past the last account. Use 1 to 2."), Comment(rawValue: run.errors))
        #expect(try await listedJIDs(profile) == ["alice@example.com", "bob@example.com"])
    }
}
