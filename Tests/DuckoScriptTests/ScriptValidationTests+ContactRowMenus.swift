import Foundation
import Testing

/// A contact row's menu holds the Move to Group and Add to Group submenus, whose items are named after the account's
/// groups, so the scripts that open it match a command among the menu's own items only.
extension ScriptValidationTests {
    /// In `direct` scope neither the menu lookup nor the window fallback looks inside a submenu.
    @Test func `ducko_as_click_context_menu_item in direct scope searches the menu's own items only`() throws {
        let emitted = try emitContextMenuSnippet(mode: "", scope: "direct")
        #expect(emitted.contains("set menuItem to my findMenuItemByName(m, \"Reply\")"))
        #expect(emitted.contains("set menuItem to my findTopMenuItemInWindow(targetWin, \"Reply\")"))
        #expect(!emitted.contains("findByRoleAndName"))
    }

    /// Every script that opens a contact row's menu through `ducko_as_click_context_menu_item` passes `direct`.
    @Test(arguments: [
        ("ducko-row-menu.sh", ["contact", "bob@example.com", "unpin"], "Unpin"),
        ("ducko-remove-contact.sh", ["bob@example.com"], "Remove Contact\u{2026}"),
        ("ducko-contact-info.sh", ["bob@example.com", "block"], "Get Info"),
        ("ducko-block-contact.sh", ["unblock", "bob@example.com"], "Unblock")
    ])
    func `contact row scripts search the menu's own items only`(_ script: String, _ arguments: [String], _ item: String) throws {
        let captured = try ScriptRunner.capture(script, arguments: arguments)
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        // The scripts run more than one AppleScript; the menu lookup is in one of them.
        let source = captured.sources.joined(separator: "\n")
        #expect(source.contains("my findMenuItemByName(m, \"\(item)\")"))
        #expect(source.contains("my findTopMenuItemInWindow(contactWin, \"\(item)\")"))
        #expect(!source.contains("findByRoleAndName(m, \"AXMenuItem\""))
    }

    /// ducko-move-to-group opens the same menu, finding Move to Group or Add to Group among its own items.
    @Test func `ducko-move-to-group searches the menu's own items only`() throws {
        let captured = try ScriptRunner.capture("ducko-move-to-group.sh", arguments: ["bob@example.com", "Family"])
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        let source = captured.sources.joined(separator: "\n")
        #expect(source.contains("set found to my findMenuItemByName(m, itemTitle)"))
        #expect(source.contains("return my findTopMenuItemInWindow(win, itemTitle)"))
        #expect(!source.contains("findByRoleAndName(m, \"AXMenuItem\""))
    }

    /// The menu counts as open before it is asked for, so an error while finding the item still closes it. Option is
    /// released in one place, before Escape, since Escape with Option still held leaves the menu open. The completion
    /// check finds the contact under a collapsed section the change moves them into, and leaves other sections alone.
    @Test func `ducko-move-to-group releases Option before Escape and finds a collapsed destination`() throws {
        let captured = try ScriptRunner.capture("ducko-move-to-group.sh", arguments: ["bob@example.com", "Family", "--add"])
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        let source = try #require(captured.sources.last)
        let helper = try #require(source.range(of: "on openGroupItem(rowElem, itemTitle, win)"))
        let helperEnd = try #require(source.range(of: "end openGroupItem", range: helper.upperBound ..< source.endIndex))
        #expect(!source[helper.upperBound ..< helperEnd.lowerBound].contains("key code 53"))
        let marked = try #require(source.range(of: "set menuOpen to true"))
        let opened = try #require(source.range(of: "set groupItem to my openGroupItem(rowElem, submenuTitle, contactWin)", range: marked.upperBound ..< source.endIndex))
        let release = try #require(source.range(of: "if isAdd then key up option", range: opened.upperBound ..< source.endIndex))
        let escape = try #require(source.range(of: "if menuOpen then key code 53", range: release.upperBound ..< source.endIndex))
        #expect(source.components(separatedBy: "key up option").count - 1 == 1)
        let check = try #require(source.range(of: "set picked to my pickRow(my listEntries(listElem, contactJid, acct, 0), \"\")", range: escape.upperBound ..< source.endIndex))
        #expect(source.range(of: "set picked to my rowUnderExpectedHeader(listElem, contactJid, acct, expected)", range: check.upperBound ..< source.endIndex) != nil)
        #expect(source.contains("set picked to my findRow(listElem, contactJid, acct, contents of wantedName)"))
    }
}
