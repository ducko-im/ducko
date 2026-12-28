import Foundation
import Testing

/// The scripts that act in a room's Room Settings window or in the banner of its chat tab.
extension ScriptValidationTests {
    /// A room listed for several accounts stops the Room Settings opener before the menu, and after the menu click it
    /// waits for that room's window and reports the error the window shows. A window that was open already is brought
    /// forward whatever error it shows, since that error comes from an earlier action.
    @Test func `ducko-room-settings waits for its room's window after the menu click`() throws {
        let captured = try ScriptRunner.capture("ducko-room-settings.sh", arguments: ["room@example.com"])
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        let source = try #require(captured.sources.first)
        let refusal = try #require(source.range(of: "is listed for more than one account"))
        let click = try #require(source.range(of: "Room Settings\u{2026}", range: refusal.upperBound ..< source.endIndex))
        let wait = try #require(source.range(of: "my collectIdentifiers(candidateWin, settingsPrefix, 0, 4)", range: click.upperBound ..< source.endIndex))
        let wasOpen = try #require(source.range(of: "if wasOpen then return \"ok\"", range: wait.upperBound ..< source.endIndex))
        let error = try #require(source.range(of: "set settingsError to my findByAttr(settingsWin, \"AXIdentifier\", \"room-settings-error\", 0, 30)", range: wasOpen.upperBound ..< source.endIndex))
        #expect(source.range(of: "return \"ok\"", range: error.upperBound ..< source.endIndex) != nil)
    }

    /// The first lookup takes the room's window on any account, and every step after it compares the whole identifier,
    /// so a window of the room on another account is never the one a script acts in.
    @Test(arguments: [
        ("ducko-room-settings.sh", ["room@example.com"]),
        ("ducko-room-settings-tab.sh", ["room@example.com", "Access", "--more-options"]),
        ("ducko-room-setting.sh", ["room@example.com", "language", "English"]),
        ("ducko-room-config-save.sh", ["room@example.com", "--cancel"]),
        ("ducko-destroy-room.sh", ["room@example.com", "keep"]),
        ("ducko-set-affiliation.sh", ["room@example.com", "bob@example.com", "admin"])
    ])
    func `room scripts act in their room's window on the account it was found for`(_ script: String, _ arguments: [String]) throws {
        let captured = try ScriptRunner.capture(script, arguments: arguments)
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.compilerExitCode == 0, "AppleScript failed: \(captured.compilerErrors)")
        let source = try #require(captured.sources.last)
        let prefix = try #require(source.range(of: "set settingsPrefix to \"room-settings-window-\" & roomJID & \"|\""))
        let account = try #require(source.range(of: "set settingsAccount to my idSuffix(settingsPrefix, settingsId)", range: prefix.upperBound ..< source.endIndex))
        let settled = try #require(source.range(of: "\"room-settings-content\"", range: account.upperBound ..< source.endIndex))
        let raise = try #require(source.range(of: "perform action \"AXRaise\" of settingsWin", range: settled.upperBound ..< source.endIndex))
        let rest = source[account.upperBound...]
        #expect(rest.contains("my isExactly(foundText, settingsPrefix & settingsAccount)"))
        #expect(!rest.contains("settingsPrefix & \"\""))
        #expect(source[raise.upperBound...].contains("my isExactly(foundText, settingsPrefix & settingsAccount)"))
    }

    @Test(arguments: [("keep", "Destroy Room Only"), ("delete", "Destroy Room and Delete Chat History")])
    func `ducko-destroy-room presses the button of its history choice inside the dialog`(_ choice: String, _ button: String) throws {
        let captured = try ScriptRunner.capture("ducko-destroy-room.sh", arguments: ["room@example.com", choice])
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        let source = try #require(captured.sources.last)
        let dialog = try #require(source.range(of: "set confirmSheet to sheet 1 of settingsWin"))
        #expect(source.range(of: "my findButtonByLabel(confirmSheet, \"\(button)\", 0, 30)", range: dialog.upperBound ..< source.endIndex) != nil)
    }

    /// Rejoin can join without a sheet, while Join… for a replacement room always opens one.
    @Test(arguments: [
        ("ducko-room-banner-rejoin.sh", "room-rejoin-button", "no Join Room sheet opened"),
        ("ducko-room-banner-join.sh", "room-join-replacement-button", "ERROR: no Join Room sheet opened")
    ])
    func `banner scripts press their button and tell when no sheet opened`(_ script: String, _ identifier: String, _ missing: String) throws {
        let captured = try ScriptRunner.capture(script, arguments: [], response: missing)
        #expect(captured.result.exitCode == (missing.hasPrefix("ERROR:") ? 1 : 0))
        let source = try #require(captured.sources.first)
        let button = try #require(source.range(of: "my findByAttr(chatWin, \"AXIdentifier\", \"\(identifier)\", 0, 30)"))
        let click = try #require(source.range(of: "click ", range: button.upperBound ..< source.endIndex))
        #expect(source.range(of: "return \"\(missing)\"", range: click.upperBound ..< source.endIndex) != nil)
    }

    /// Remove on an address added since the window loaded drops its row, and the pop-up with it, so the wait for the
    /// pop-up to show Remove also ends once the row has gone.
    @Test func `ducko-set-affiliation accepts Remove dropping the row`() throws {
        let captured = try ScriptRunner.capture("ducko-set-affiliation.sh", arguments: ["room@example.com", "bob@example.com", "remove"])
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.compilerExitCode == 0, "AppleScript failed: \(captured.compilerErrors)")
        let source = try #require(captured.sources.last)
        let click = try #require(source.range(of: "click popUpItem"))
        let shown = try #require(source.range(of: "if my isExactly(popUpValue, roleTitle) then exit repeat", range: click.upperBound ..< source.endIndex))
        let gone = "if (roleTitle is \"Remove\" and (my findByAttr(settingsWin, \"AXIdentifier\", rowId, 0, 30)) is missing value) then exit repeat"
        #expect(source.range(of: gone, range: shown.upperBound ..< source.endIndex) != nil)
    }

    /// Save keeps a title and a Return fallback, since SwiftUI may drop the identifier of a default button, and the
    /// script then waits for the window it found to close or to show its error.
    @Test func `ducko-room-config-save presses Save by identifier, then title, then Return`() throws {
        let captured = try ScriptRunner.capture("ducko-room-config-save.sh", arguments: ["room@example.com"])
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.argumentsByCall.last == ["-", "room@example.com", "save"])
        let source = try #require(captured.sources.last)
        let byId = try #require(source.range(of: "set closeButton to my findByAttr(settingsWin, \"AXIdentifier\", \"room-settings-save\", 0, 30)"))
        let byTitle = try #require(source.range(of: "if closeButton is missing value then set closeButton to my findButtonByLabel(settingsWin, \"Save\", 0, 30)", range: byId.upperBound ..< source.endIndex))
        let byReturn = try #require(source.range(of: "keystroke return", range: byTitle.upperBound ..< source.endIndex))
        let wait = try #require(source.range(of: "my isExactly(foundText, settingsPrefix & settingsAccount)", range: byReturn.upperBound ..< source.endIndex))
        #expect(source.range(of: "set windowError to my findByAttr(closingWin, \"AXIdentifier\", \"room-settings-error\", 0, 30)", range: wait.upperBound ..< source.endIndex) != nil)
    }
}
