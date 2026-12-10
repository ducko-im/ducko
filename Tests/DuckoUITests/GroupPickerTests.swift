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
}
