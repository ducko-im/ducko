import Testing
@testable import DuckoUI

@MainActor
struct AccountsPreferencesViewTests {
    /// For rows A, B, C: dragging A between B and C, A below C, C above A, and B just above and just below its own place.
    @Test(arguments: [(0, 2, 1), (0, 3, 2), (2, 0, 0), (1, 1, 1), (1, 2, 1)])
    func `A dragged row lands at the index its drop offset names`(source: Int, offset: Int, landsAt: Int) {
        #expect(AccountsPreferencesView.index(movingFrom: source, toOffset: offset) == landsAt)
    }
}
