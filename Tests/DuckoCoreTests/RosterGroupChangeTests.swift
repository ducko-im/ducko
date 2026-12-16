import DuckoCore
import Testing

struct RosterGroupChangeTests {
    @Test(arguments: [
        (RosterGroupChange.set(["Work", "Family", "Work"]), ["Friends"], ["Work", "Family"]),
        (.clear, ["Friends", "Work"], []),
        (.edit(add: ["Family"], remove: ["Friends"]), ["Friends", "Work"], ["Work", "Family"]),
        (.edit(add: ["Work"], remove: []), ["Friends"], ["Friends", "Work"]),
        (.edit(add: ["Work"], remove: []), ["Friends", "Work"], ["Friends", "Work"]),
        (.edit(add: [], remove: ["Work"]), ["Friends", "Work"], ["Friends"]),
        (.edit(add: [], remove: []), ["Friends", "Friends"], ["Friends"])
    ])
    func `a change keeps the groups it leaves alone first and lists each group once`(
        change: RosterGroupChange, current: [String], expected: [String]
    ) {
        #expect(change.applied(to: current) == expected)
    }

    @Test(arguments: ["Ungrouped", "None", "Friends, Family", "New Group…", " Work "])
    func `group names are taken verbatim`(name: String) {
        #expect(RosterGroupChange.edit(add: [name], remove: []).applied(to: ["Work"]) == ["Work", name])
        #expect(RosterGroupChange.edit(add: [], remove: [name]).applied(to: [name, "Work"]) == ["Work"])
        #expect(RosterGroupChange.set([name]).applied(to: []) == [name])
    }
}
