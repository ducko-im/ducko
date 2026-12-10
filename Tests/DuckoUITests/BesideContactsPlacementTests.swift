import CoreGraphics
import Testing
@testable import DuckoUI

struct BesideContactsPlacementTests {
    struct PlacementCase: CustomTestStringConvertible {
        let name: String
        let contacts: CGRect?
        let visibleFrame: CGRect
        let expected: CGRect

        var testDescription: String { name }
    }

    private static let size = CGSize(width: 360, height: 300)
    private static let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)

    static let cases: [PlacementCase] = [
        PlacementCase(
            name: "right of Contacts, top-aligned",
            contacts: CGRect(x: 20, y: 500, width: 280, height: 375), visibleFrame: screen,
            expected: CGRect(x: 312, y: 575, width: 360, height: 300)
        ),
        PlacementCase(
            name: "left of Contacts when the right side lacks room",
            contacts: CGRect(x: 1100, y: 400, width: 280, height: 400), visibleFrame: screen,
            expected: CGRect(x: 728, y: 500, width: 360, height: 300)
        ),
        PlacementCase(
            name: "on the right, inside the screen, when neither side has room",
            contacts: CGRect(x: 100, y: 200, width: 400, height: 300), visibleFrame: CGRect(x: 0, y: 0, width: 600, height: 875),
            expected: CGRect(x: 240, y: 200, width: 360, height: 300)
        ),
        PlacementCase(
            name: "shifted up when its bottom would leave the screen",
            contacts: CGRect(x: 20, y: 10, width: 280, height: 100), visibleFrame: screen,
            expected: CGRect(x: 312, y: 0, width: 360, height: 300)
        ),
        PlacementCase(
            name: "on the screen holding Contacts",
            contacts: CGRect(x: 1460, y: 600, width: 280, height: 455), visibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1055),
            expected: CGRect(x: 1752, y: 755, width: 360, height: 300)
        ),
        PlacementCase(
            name: "centered when Contacts is closed",
            contacts: nil, visibleFrame: screen,
            expected: CGRect(x: 540, y: 287.5, width: 360, height: 300)
        )
    ]

    @Test(arguments: cases)
    func `places the window beside Contacts`(_ placement: PlacementCase) {
        let frame = BesideContactsPlacement.frame(size: Self.size, contacts: placement.contacts, visibleFrame: placement.visibleFrame)
        #expect(frame == placement.expected)
    }
}
