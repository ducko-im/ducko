import DuckoCore
import Testing
@testable import DuckoCLI

struct ContactEditREPLTests {
    @Test func `rename sets the trimmed name`() {
        #expect(ContactEditREPLCommand.rename.edit("  Robert Smith ") == .rename("Robert Smith"))
    }

    @Test(arguments: ["", "   "])
    func `rename without a name clears it`(value: String) {
        #expect(ContactEditREPLCommand.rename.edit(value) == .rename(nil))
    }

    @Test func `group makes the trimmed name the only group`() {
        #expect(ContactEditREPLCommand.group.edit(" Close Friends ") == .regroup(.set(["Close Friends"])))
    }

    @Test(arguments: ["", "   "])
    func `group without a name clears the groups`(value: String) {
        #expect(ContactEditREPLCommand.group.edit(value) == .regroup(.clear))
    }

    @Test func `group-add and group-remove change one group, keeping the others`() {
        #expect(ContactEditREPLCommand.groupAdd.edit(" Close Friends ") == .regroup(.edit(add: ["Close Friends"], remove: [])))
        #expect(ContactEditREPLCommand.groupRemove.edit("Work") == .regroup(.edit(add: [], remove: ["Work"])))
    }

    @MainActor
    @Test(arguments: [
        (ContactEditREPLCommand.groupAdd, "Usage: /group-add <jid> <group>"), (.groupRemove, "Usage: /group-remove <jid> <group>")
    ])
    func `group-add and group-remove without a group print their usage`(command: ContactEditREPLCommand, usage: String) async throws {
        let context = try await offlineREPLContext(formatter: PlainFormatter())

        let line = await contactEditREPLLine("bob@example.com   ", command: command, context: context)

        #expect(line == PlainFormatter().formatUsageError(usage))
    }

    @MainActor
    @Test(arguments: [ContactEditREPLCommand.rename, .group, .groupAdd, .groupRemove])
    func `an offline session is refused before the contact is looked up`(command: ContactEditREPLCommand) async throws {
        let context = try await offlineREPLContext(formatter: PlainFormatter())

        let line = await contactEditREPLLine("bob@example.com Robert", command: command, context: context)

        #expect(line == PlainFormatter().formatError(RosterService.RosterServiceError.notConnected(context.accountID)))
    }
}
