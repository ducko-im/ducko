import Testing
@testable import DuckoUI

struct GroupPickerTests {
    struct ResolutionCase {
        let choice: GroupChoice
        let newGroupName: String
        let groups: [String]?
    }

    @Test(arguments: [
        ([], GroupChoice.none),
        (["Friends"], GroupChoice.group("Friends")),
        (["Friends", "Work"], GroupChoice.multiple)
    ] as [([String], GroupChoice)])
    func `starts at the choice that shows the contact's groups`(_ groups: [String], _ choice: GroupChoice) {
        #expect(GroupChoice(groups: groups) == choice)
    }

    @Test(arguments: [
        ResolutionCase(choice: .none, newGroupName: "", groups: []),
        ResolutionCase(choice: .group("Work"), newGroupName: "", groups: ["Work"]),
        ResolutionCase(choice: .multiple, newGroupName: "", groups: ["Friends", "Family"]),
        ResolutionCase(choice: .newGroup, newGroupName: "  Ducks \n", groups: ["Ducks"]),
        ResolutionCase(choice: .newGroup, newGroupName: " ", groups: nil)
    ])
    func `resolves the choice to the contact's groups`(_ resolution: ResolutionCase) {
        #expect(resolution.choice.groups(current: ["Friends", "Family"], newGroupName: resolution.newGroupName) == resolution.groups)
    }

    @Test(arguments: [
        ([], ["Friends", "work"]),
        (["Friends"], ["Friends", "work"]),
        (["Neighbors"], ["Friends", "Neighbors", "work"])
    ] as [([String], [String])])
    func `lists a current group the account lacks among the account's own`(current: [String], listed: [String]) {
        #expect(GroupPicker.listedGroups(ofAccount: ["Friends", "work"], current: current) == listed)
    }
}
