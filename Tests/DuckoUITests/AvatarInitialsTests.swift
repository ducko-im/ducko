import Testing
@testable import DuckoUI

@MainActor
struct AvatarInitialsTests {
    @Test(arguments: [
        ("Bob Smith", "BS"),
        ("Bob & Co", "BC"),
        ("(Bob) Smith", "BS"),
        ("Bob", "BO"),
        ("(Bob)", "BO"),
        ("& Co", "CO"),
        ("&", "&"),
        ("Carol\u{2028}Smith", "CS")
    ])
    func `initials skip what is not a letter or digit`(name: String, initials: String) {
        #expect(AvatarView.initials(for: name) == initials)
    }
}
