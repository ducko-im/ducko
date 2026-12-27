import AppKit
import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct MenuStatusToggleTests {
    private static func item(_ mark: MenuStatusToggle.Mark, action: @escaping () -> Void = {}) throws -> (menu: NSMenu, item: NSMenuItem) {
        let menu = NSHostingMenu(rootView: MenuStatusToggle(status: .away, label: "Away", mark: mark, action: action))
        menu.update()
        return try (menu, #require(menu.items.first))
    }

    @Test(arguments: [(MenuStatusToggle.Mark.none, NSControl.StateValue.off), (.checked, .on), (.mixed, .mixed)])
    func `a status item carries its mark as the menu item's state, beside its dot`(mark: MenuStatusToggle.Mark, state: NSControl.StateValue) throws {
        let (_, item) = try Self.item(mark)

        #expect(item.state == state)
        #expect(item.title == "Away")
        #expect(item.image != nil)
    }

    @Test(arguments: [MenuStatusToggle.Mark.none, .checked, .mixed])
    func `picking a status item applies the status once, whatever its mark`(mark: MenuStatusToggle.Mark) throws {
        // AppKit sends a menu item's action through the application.
        _ = NSApplication.shared
        var picks = 0
        let (menu, item) = try Self.item(mark) { picks += 1 }

        menu.performActionForItem(at: menu.index(of: item))

        #expect(picks == 1)
    }
}
