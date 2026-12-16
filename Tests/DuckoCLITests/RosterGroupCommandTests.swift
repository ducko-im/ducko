import ArgumentParser
import DuckoCore
import Testing
@testable import DuckoCLI

struct RosterGroupCommandTests {
    @Test(arguments: [
        (["--set", "Work", "--set", "Family"], RosterGroupChange.set(["Work", "Family"])),
        (["--clear"], .clear),
        (["--add", "Work"], .edit(add: ["Work"], remove: [])),
        (["--remove", "Friends"], .edit(add: [], remove: ["Friends"])),
        (["--remove", "Friends", "--add", "Family"], .edit(add: ["Family"], remove: ["Friends"])),
        // Names are taken whole and verbatim.
        (["--add", "Friends, Family", "--add", "None", "--add", "Ungrouped", "--add", " Work "], .edit(add: ["Friends, Family", "None", "Ungrouped", " Work "], remove: []))
    ])
    func `the options name the change`(arguments: [String], expected: RosterGroupChange) throws {
        let command = try DuckoCLI.Roster.Group.parse(["bob@example.com"] + arguments)
        #expect(command.change == expected)
    }

    @Test(arguments: [
        [],
        ["--set", "Work", "--add", "Family"],
        ["--set", "Work", "--clear"],
        ["--clear", "--remove", "Friends"],
        ["--add", ""],
        ["--set", "   "],
        ["--add", "Work", "--remove", "Work"]
    ])
    func `invalid options are refused before connecting`(arguments: [String]) {
        #expect(throws: (any Error).self) {
            try DuckoCLI.Roster.Group.parse(["bob@example.com"] + arguments)
        }
    }
}
