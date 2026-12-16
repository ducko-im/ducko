import Foundation
import Testing

/// Hermetic, credential-free coverage for the `ducko-ui` automation scripts'
/// argument validation and generated AppleScript. These run on a plain
/// `swift test` with no GUI, accessibility trust, or running app — the
/// UI integration tests are the live backstop for the AX surfaces the scripts
/// drive; this suite tests the scripts themselves.
struct ScriptValidationTests {
    @Test(arguments: [[], ["only-jid"]])
    func `ducko-login rejects missing arguments`(_ arguments: [String]) throws {
        // The bash `${1:?…}` / `${2:?…}` guards fire before any osascript runs.
        let result = try ScriptRunner.run("ducko-login.sh", arguments: arguments)
        #expect(result.exitCode != 0)
        #expect(result.stderr.contains("Usage:"))
    }

    @Test(arguments: [[], ["server"], ["server", "user"]])
    func `ducko-register rejects fewer than three arguments`(_ arguments: [String]) throws {
        let result = try ScriptRunner.run("ducko-register.sh", arguments: arguments)
        #expect(result.exitCode == 1)
        #expect(result.stderr.contains("Usage:"))
    }

    @Test func `ducko-register points to the next script when the server asks for more`() throws {
        let captured = try ScriptRunner.capture("ducko-register.sh", arguments: ["example.com", "juliet", "secret"], response: "MORE")
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.result.stdout.contains("ducko-register-fields.sh"))
    }

    @Test(arguments: [[], ["submit"], ["fill", "nick"], ["redirect", "extra"]])
    func `ducko-register-fields rejects an unknown action or an unpaired field`(_ arguments: [String]) throws {
        let result = try ScriptRunner.run("ducko-register-fields.sh", arguments: arguments)
        #expect(result.exitCode == 1)
        #expect(result.stderr.contains("Usage:"))
    }

    @Test func `ducko-register-fields prints the page the server names`() throws {
        let captured = try ScriptRunner.capture(
            "ducko-register-fields.sh", arguments: ["redirect"], response: "URL:https://example.com/register"
        )
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.result.stdout == "https://example.com/register\n")
    }

    /// Wrappers whose AppleScript defines no handlers, so they sit outside `handlerScriptCases`.
    @Test(arguments: [
        ("ducko-status-menu.sh", ["away"], ["-", "away", "Away"], ["osascript"]),
        ("ducko-status-menu.sh", ["toggle"], ["-", "toggle", ""], ["osascript"]),
        ("ducko-room-config-save.sh", ["room@example.com"], [], ["ducko-room-settings.sh", "osascript"])
    ])
    func `wrappers without shared handlers compile and pass their arguments`(
        _ script: String, _ arguments: [String], _ appleScriptArguments: [String], _ invocations: [String]
    ) throws {
        let captured = try ScriptRunner.capture(script, arguments: arguments)
        #expect(captured.result.exitCode == 0, "Wrapper failed: \(captured.result.stderr)")
        #expect(captured.compilerExitCode == 0, "AppleScript failed: \(captured.compilerErrors)")
        #expect(captured.argumentsByCall == [appleScriptArguments])
        #expect(captured.invocations == invocations)
    }

    @Test(arguments: [
        ("ducko-room-config-save.sh", ["room@example.com"]),
        ("ducko-destroy-room.sh", ["room@example.com"]),
        ("ducko-add-affiliation.sh", ["room@example.com", "bob@example.com"])
    ])
    func `room wrappers open Room Settings for their room`(_ script: String, _ arguments: [String]) throws {
        let captured = try ScriptRunner.capture(script, arguments: arguments)
        #expect(captured.result.exitCode == 0, "Wrapper failed: \(captured.result.stderr)")
        #expect(captured.siblingArguments["ducko-room-settings.sh"] == ["room@example.com"])
    }

    @Test(arguments: [[], ["busy"]])
    func `ducko-status-menu rejects a missing or unknown action`(_ arguments: [String]) throws {
        let result = try ScriptRunner.run("ducko-status-menu.sh", arguments: arguments)
        #expect(result.exitCode == 1)
        #expect(result.stderr.contains("Usage:"))
    }

    @Test(arguments: [[], ["alice@example.com"], ["alice@example.com", "busy"]])
    func `ducko-account-status rejects a missing account or unknown status`(_ arguments: [String]) throws {
        let result = try ScriptRunner.run("ducko-account-status.sh", arguments: arguments)
        #expect(result.exitCode == 1)
        #expect(result.stderr.contains("Usage:"))
    }

    @Test(arguments: [[], ["alice@example.com"], ["alice@example.com", "first"]])
    func `ducko-move-account rejects a missing account or unknown direction`(_ arguments: [String]) throws {
        let result = try ScriptRunner.run("ducko-move-account.sh", arguments: arguments)
        #expect(result.exitCode == 1)
        #expect(result.stderr.contains("Usage:"))
    }

    @Test func `ducko-move-account fails when the account did not move`() throws {
        let captured = try ScriptRunner.capture("ducko-move-account.sh", arguments: ["alice@example.com", "up"], response: "ERROR: the account did not move")
        #expect(captured.result.exitCode == 1)
        #expect(captured.result.stderr.contains("the account did not move"))
        #expect(!captured.result.stdout.contains("Account moved"))
    }

    @Test func `ducko-move-account prints the accounts in the order the list shows after the move`() throws {
        let captured = try ScriptRunner.capture(
            "ducko-move-account.sh", arguments: ["bob@example.com", "up"], response: "LIST:bob@example.com\nalice@example.com\n"
        )
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.result.stdout == "Account moved, accounts now in this order:\nbob@example.com\nalice@example.com\n")
    }

    @Test(arguments: [[], ["bob@example.com"], ["bob@example.com", "block"]])
    func `ducko-contact-menu rejects a missing or unknown action`(_ arguments: [String]) throws {
        let result = try ScriptRunner.run("ducko-contact-menu.sh", arguments: arguments)
        #expect(result.exitCode == 1)
        #expect(result.stderr.contains("Usage:"))
    }

    @Test(arguments: [[], ["block"], ["add"], ["remove"], ["open", "bob@example.com"], ["list", "bob@example.com"]])
    func `ducko-blocked-contacts rejects an unknown action or a misplaced address`(_ arguments: [String]) throws {
        let result = try ScriptRunner.run("ducko-blocked-contacts.sh", arguments: arguments)
        #expect(result.exitCode == 1)
        #expect(result.stderr.contains("Usage:"))
    }

    @Test func `ducko-blocked-contacts prints the addresses the sheet lists`() throws {
        let captured = try ScriptRunner.capture(
            "ducko-blocked-contacts.sh", arguments: ["list"], response: "LIST:bob@example.com\nbob@example.com/laptop\n"
        )
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.result.stdout == "bob@example.com\nbob@example.com/laptop\n")
        #expect(captured.invocations == ["osascript"])
    }

    @Test(arguments: [[], ["reset"], ["all", "123"], ["device"]])
    func `ducko-omemo-reset rejects an unknown action or a misplaced device ID`(_ arguments: [String]) throws {
        let result = try ScriptRunner.run("ducko-omemo-reset.sh", arguments: arguments)
        #expect(result.exitCode == 1)
        #expect(result.stderr.contains("Usage:"))
    }

    @Test(arguments: [[], ["keep"]])
    func `ducko-sign-in-security rejects a missing or unknown action`(_ arguments: [String]) throws {
        let result = try ScriptRunner.run("ducko-sign-in-security.sh", arguments: arguments)
        #expect(result.exitCode == 1)
        #expect(result.stderr.contains("Usage:"))
    }

    @Test func `ducko-history-search rejects a missing query`() throws {
        let result = try ScriptRunner.run("ducko-history-search.sh", arguments: [])
        #expect(result.exitCode != 0)
        #expect(result.stderr.contains("Usage:"))
    }

    @Test func `ducko-history-search compiles and hands its query to the AppleScript as an argument`() throws {
        let captured = try ScriptRunner.capture("ducko-history-search.sh", arguments: [scriptSpecialArgument])
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.compilerExitCode == 0, "AppleScript failed: \(captured.compilerErrors)")
        #expect(captured.argumentsByCall.last == ["-", scriptSpecialArgument])
    }

    @Test func `ducko_as_handlers compiles as standalone AppleScript`() throws {
        let helpers = ScriptRunner.scriptsDirectory.appendingPathComponent("ducko-helpers.sh").path
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).scpt")
        defer { try? FileManager.default.removeItem(at: output) }

        // Positional `$1`/`$2` carry the paths so a spaced checkout path needs
        // no quoting. Handler-only AppleScript is valid and compiles standalone,
        // so a clean `osacompile` exit proves the emitted handlers parse.
        let result = try ScriptRunner.bash([
            "-c",
            "source \"$1\"; ducko_as_handlers | osacompile -o \"$2\" -",
            "bash", helpers, output.path
        ])
        #expect(result.exitCode == 0, "osacompile failed: \(result.stderr)")
    }

    @Test(arguments: [("", true), ("continue", false)])
    func `ducko_as_click_context_menu_item returns only in its default mode`(_ mode: String, _ expectsReturn: Bool) throws {
        // `ducko-change-password.sh` keeps filling the sheet after the click, so
        // an `ok` return emitted in continue mode would end the script early
        // while reporting success.
        let emitted = try emitContextMenuSnippet(mode: mode)
        #expect(emitted.contains("click menuItem"))
        #expect(emitted.contains("return \"ok\"") == expectsReturn)
    }

    @Test func `ducko_as_click_context_menu_item falls back to AXPress`() throws {
        // A `Menu` hosted in a grouped `Form` advertises no AXShowMenu and
        // returns success without opening the menu, so losing this branch would
        // leave the Actions pull-down shut and every item lookup failing.
        let emitted = try emitContextMenuSnippet(mode: "")
        #expect(emitted.contains("if \"AXShowMenu\" is in (name of actions of targetElem)"))
        #expect(emitted.contains("perform action \"AXPress\" of targetElem"))
    }

    @Test func `ducko_as_click_context_menu_item reports a missing item`() throws {
        let emitted = try emitContextMenuSnippet(mode: "")
        #expect(emitted.contains("return \"ERROR: Reply menu item not found\""))
        #expect(emitted.contains("if frontmost then key code 53"))
    }

    @Test func `ducko-change-password keeps filling the sheet after the menu click`() throws {
        let captured = try ScriptRunner.capture("ducko-change-password.sh", arguments: ["pw"])
        let source = try #require(captured.sources.last)
        #expect(source.contains("keystroke newPw"))
        #expect(source.components(separatedBy: "return \"ok\"").count - 1 == 1)
    }

    @Test(arguments: zip([("0", nil), ("1", nil), ("0", "1"), ("0", "0")] as [(String, String?)], [false, true, true, false]))
    func `location gate passes only in the VM or with the host opt-in`(_ environment: (hypervisor: String, hostOptIn: String?), _ passes: Bool) throws {
        let (hypervisor, hostOptIn) = environment
        let helpers = ScriptRunner.scriptsDirectory.appendingPathComponent("ducko-helpers.sh").path
        let result = try ScriptRunner.withStubs(["sysctl": "#!/bin/bash\necho \(hypervisor)\n"]) { stubs in
            var environment = ["PATH": stubs.path]
            environment["DUCKO_UI_HOST"] = hostOptIn
            return try ScriptRunner.bash(
                ["-c", "source \"$1\"; ducko_require_vm_or_host_opt_in", "bash", helpers],
                environment: environment
            )
        }

        #expect((result.exitCode == 0) == passes)
        if !passes {
            #expect(result.stderr.contains("vm.sh ui"))
            #expect(result.stderr.contains("DUCKO_UI_HOST"))
        }
    }

    @Test func `no script targets the DuckoApp process by name`() throws {
        for script in try automationScripts() {
            let source = try String(contentsOf: ScriptRunner.scriptsDirectory.appendingPathComponent(script), encoding: .utf8)
            #expect(!source.contains("process \"DuckoApp\""), "\(script) can reach an installed Ducko")
        }
    }

    @Test func `every script is executable`() throws {
        // The other tests run each script as `/bin/bash <path>`, which ignores the executable bit, but `vm.sh ui` and
        // direct runs execute the file itself.
        for script in try automationScripts() {
            let path = ScriptRunner.scriptsDirectory.appendingPathComponent(script).path
            let permissions = try #require(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
            #expect(permissions & 0o100 != 0, "\(script) lacks the user-executable bit")
        }
    }

    /// Most scripts run here only up to their location gate or an argument check, so a syntax error further down shows
    /// only in this parse. `/bin/bash` 3.2, which the shebang selects, rejects some heredoc bodies a newer bash accepts.
    @Test(arguments: try automationScripts() + ["ducko-helpers.sh"])
    func `every script parses under /bin/bash`(_ script: String) throws {
        let result = try ScriptRunner.bash(["-n", ScriptRunner.scriptsDirectory.appendingPathComponent(script).path])
        #expect(result.exitCode == 0, "bash -n failed for \(script): \(result.stderr)")
    }

    @Test(arguments: try automationScripts())
    func `every script stops at the location gate before running anything`(_ script: String) throws {
        let captured = try ScriptRunner.capture(script, arguments: [], hostOptIn: false)
        #expect(captured.result.exitCode != 0)
        #expect(captured.result.stderr.contains("vm.sh ui"))
        #expect(captured.invocations.isEmpty)
    }

    @Test func `ducko-attach leaves the panel helper alone when opening the panel failed`() throws {
        let captured = try ScriptRunner.capture(
            "ducko-attach.sh", arguments: ["/etc/hosts"], response: "ERROR: attachment-button not found", environment: ["DUCKO_PID": "4242"]
        )
        #expect(captured.result.exitCode == 1)
        #expect(captured.result.stderr.contains("attachment-button not found"))
        #expect(!captured.result.stdout.contains("File attached"))
        #expect(captured.invocations == ["osascript"])
    }

    @Test func `ducko-attach reports no success when the panel stayed open`() throws {
        let captured = try ScriptRunner.capture(
            "ducko-attach.sh", arguments: ["/etc/hosts"], environment: ["DUCKO_PID": "4242", "CAPTURE_FAILING": "swift"]
        )
        #expect(captured.result.exitCode == 1)
        #expect(!captured.result.stdout.contains("File attached"))
        #expect(captured.invocations == ["osascript", "swift"])
    }

    @Test func `ducko-room-topic refuses a topic with a line break before typing`() throws {
        let captured = try ScriptRunner.capture("ducko-room-topic.sh", arguments: ["two\nlines"])
        #expect(captured.result.exitCode == 1)
        #expect(captured.result.stderr.contains("Usage:"))
        #expect(captured.invocations.isEmpty)
    }

    @Test func `ducko-import-account refuses to seed outside the VM even with the host opt-in`() throws {
        let captured = try ScriptRunner.capture(
            "ducko-import-account.sh", arguments: ["seed", "alice@example.com"], environment: ["DUCKO_PROFILE": "import-smoke"]
        )
        #expect(captured.result.exitCode == 1)
        #expect(captured.result.stderr.contains("vm.sh ui"))
        #expect(captured.invocations.isEmpty)
    }

    @Test(arguments: [["seed", "alice@example.com"], ["clean"]], [nil, "uitest", "UITEST", "UiTest", "../x"] as [String?])
    func `ducko-import-account refuses to seed or clean without a fresh profile of its own`(_ arguments: [String], _ profile: String?) throws {
        var environment: [String: String] = [:]
        environment["DUCKO_PROFILE"] = profile
        let captured = try ScriptRunner.capture("ducko-import-account.sh", arguments: arguments, vmPresent: true, environment: environment)
        #expect(captured.result.exitCode == 1)
        #expect(captured.result.stderr.contains("DUCKO_PROFILE"))
        #expect(captured.invocations.isEmpty)
    }

    /// Runs the real seed helper in its check-only mode, which stops after the argument checks.
    @Test(arguments: [
        (["seed", "UITEST", "alice@example.com"], "PROFILE must be"),
        (["clean", "uitest"], "PROFILE must be"),
        (["clean", "UiTest"], "PROFILE must be"),
        (["seed", "../x", "alice@example.com"], "PROFILE must be"),
        (["seed", checkOnlyProfile], "usage:"),
        (["clean", checkOnlyProfile, "extra"], "usage:"),
        (["seed", checkOnlyProfile, "alice@example.com,host"], "UID or UID,SERVER,PORT"),
        (["seed", checkOnlyProfile, ",example.com,5222"], "UID or UID,SERVER,PORT"),
        (["seed", checkOnlyProfile, "alice@example.com,1234,5222"], "SERVER must be"),
        (["seed", checkOnlyProfile, "alice@example.com,example.com,0"], "PORT must be"),
        (["seed", checkOnlyProfile, "alice@example.com,example.com,65536"], "PORT must be")
    ] as [([String], String)])
    func `ducko-import-seed refuses bad arguments before it checks for the VM`(_ arguments: [String], _ message: String) throws {
        let result = try runSeedHelperCheckOnly(arguments)
        #expect(result.exitCode == 1)
        #expect(result.stderr.contains(message), "Unexpected refusal: \(result.stderr)")
        #expect(!result.stdout.contains("arguments accepted"))
    }

    @Test(arguments: [["seed", checkOnlyProfile, "alice@example.com", "other@example.com,127.0.0.1,1"], ["clean", checkOnlyProfile]])
    func `ducko-import-seed accepts valid arguments in its check-only mode`(_ arguments: [String]) throws {
        let result = try runSeedHelperCheckOnly(arguments)
        #expect(result.exitCode == 0, "Helper refused: \(result.stderr)")
        #expect(result.stdout == "arguments accepted\n")
    }

    @Test func `ducko-import-account seeds through the Swift helper alone`() throws {
        let accounts = ["alice@example.com", "other@example.com,127.0.0.1,1"]
        let captured = try ScriptRunner.capture(
            "ducko-import-account.sh", arguments: ["seed"] + accounts, vmPresent: true, environment: ["DUCKO_PROFILE": "import-smoke"]
        )
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.invocations == ["swift"])
        // The fixture runs the wrapper from its own folder, so the helper must sit beside the wrapper, as it does in the repo.
        let helper = try URL(fileURLWithPath: #require(captured.swiftArguments.first))
        #expect(helper.lastPathComponent == "ducko-import-seed.swift")
        #expect(helper.deletingLastPathComponent().path == captured.scriptDirectory.path)
        #expect(FileManager.default.fileExists(atPath: ScriptRunner.scriptsDirectory.appendingPathComponent(helper.lastPathComponent).path))
        #expect(Array(captured.swiftArguments.dropFirst()) == ["seed", "import-smoke"] + accounts)
    }

    @Test func `ducko-import-account stops the app before cleaning`() throws {
        let captured = try ScriptRunner.capture(
            "ducko-import-account.sh", arguments: ["clean"], vmPresent: true, environment: ["DUCKO_PROFILE": "import-smoke"]
        )
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.invocations == ["ducko-stop.sh", "swift"])
        let helper = try #require(captured.swiftArguments.first)
        #expect(helper.hasSuffix("/ducko-import-seed.swift"))
        #expect(Array(captured.swiftArguments.dropFirst()) == ["clean", "import-smoke"])
    }

    @Test(arguments: ["contacts", "\"$DUCKO_SETTINGS_SCENE\""])
    func `ducko_as_await_sheet_closed compiles and reports a sheet left open or its error`(_ scene: String) throws {
        let compiled = try compileSnippet("ducko_as_await_sheet_closed targetWin \(scene) '\"field-id\"' '\"error-id\"' 5 \"Sheet stayed open\"")
        #expect(compiled.exitCode == 0, "AppleScript failed: \(compiled.errors)")
        #expect(compiled.source.contains("return \"ERROR: Sheet stayed open\""))
        #expect(compiled.source.contains("set sheetError to my findInSheets(targetWin, \"error-id\")"))
        #expect(!compiled.source.contains("return \"ok\""))
    }

    @Test func `ducko_as_await_window_closed compiles and reports a window left open or its error`() throws {
        let compiled = try compileSnippet("ducko_as_await_window_closed add-contact '\"error-id\"' 5 \"Window stayed open\"")
        #expect(compiled.exitCode == 0, "AppleScript failed: \(compiled.errors)")
        #expect(compiled.source.contains("return \"ERROR: Window stayed open\""))
        #expect(compiled.source.contains("if (value of attribute \"AXIdentifier\" of candidateWin) is \"add-contact\" then"))
        #expect(compiled.source.contains("set windowError to my findByAttr(closingWin, \"AXIdentifier\", \"error-id\", 0, 30)"))
        #expect(!compiled.source.contains("return \"ok\""))
    }

    /// A window opened for a value has no scene id of its own, so the wait finds it by the identifier on its content.
    @Test func `ducko_as_await_window_closed given content finds the window by its content`() throws {
        let compiled = try compileSnippet("ducko_as_await_window_closed invitePrefix '\"error-id\"' 5 \"Window stayed open\" content inviteAccount")
        #expect(compiled.exitCode == 0, "AppleScript failed: \(compiled.errors)")
        #expect(compiled.source.contains("repeat with foundId in (my collectIdentifiers(candidateWin, invitePrefix, 0, 4))"))
        #expect(compiled.source.contains("(my isExactly(inviteAccount, \"\") or my isExactly(foundText, invitePrefix & inviteAccount))"))
        #expect(!compiled.source.contains("value of attribute \"AXIdentifier\" of candidateWin"))
        #expect(compiled.source.contains("return \"ERROR: Window stayed open\""))
    }

    /// Two windows for one value on two accounts carry the same prefix, so the wait stops rather than pick one.
    @Test func `ducko_as_await_content_window compiles and stops when several windows match`() throws {
        let compiled = try compileSnippet(
            "ducko_as_await_content_window '\"info-\"' '\"\"' 5 'Window did not open' 'Several windows match' infoWin infoId"
        )
        #expect(compiled.exitCode == 0, "AppleScript failed: \(compiled.errors)")
        let source = compiled.source
        let deadline = try #require(source.range(of: "set contentDeadline to (current date) + 5"))
        // Each window counts once, with its first matching identifier, so two windows sharing an identifier count as two.
        let first = try #require(source.range(of: "if windowContentId is missing value and (", range: deadline.upperBound ..< source.endIndex))
        let counted = try #require(source.range(of: "if windowContentId is not missing value then", range: first.upperBound ..< source.endIndex))
        let lookup = try #require(source.range(of: "set end of contentIds to windowContentId", range: counted.upperBound ..< source.endIndex))
        #expect(!source.contains("countOf(windowContentId, contentIds)"))
        #expect(!source.contains("countOf(foundText, contentIds)"))
        #expect(source.range(of: "set infoId to windowContentId", range: lookup.upperBound ..< source.endIndex) != nil)
        let ambiguous = try #require(source.range(of: "if (count of contentIds) > 1 then return \"ERROR: Several windows match\"", range: lookup.upperBound ..< source.endIndex))
        #expect(source.range(of: "if infoWin is not missing value then exit repeat", range: ambiguous.upperBound ..< source.endIndex) != nil)
        #expect(source.contains("return \"ERROR: Window did not open\""))
    }

    /// Each room has an Invite window of its own, so the script waits on the window of the room it invited to, on the
    /// account the window was found for.
    @Test func `ducko-invite-user waits for its room's Invite window to close`() throws {
        let captured = try ScriptRunner.capture("ducko-invite-user.sh", arguments: ["room@example.com", "bob@example.com"])
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.compilerExitCode == 0, "AppleScript failed: \(captured.compilerErrors)")
        let source = try #require(captured.sources.first)
        let prefix = try #require(source.range(of: "set invitePrefix to \"invite-window-\" & roomJID & \"|\""))
        let opened = try #require(source.range(of: "my collectIdentifiers(candidateWin, invitePrefix, 0, 4)", range: prefix.upperBound ..< source.endIndex))
        let account = try #require(source.range(of: "set inviteAccount to my idSuffix(invitePrefix, inviteId)", range: opened.upperBound ..< source.endIndex))
        let submit = try #require(source.range(of: "keystroke return", range: account.upperBound ..< source.endIndex))
        #expect(source.range(of: "my isExactly(foundText, invitePrefix & inviteAccount)", range: submit.upperBound ..< source.endIndex) != nil)
    }

    /// A room listed for several accounts has one row id for each, so the script stops before opening a menu on one.
    @Test func `ducko-invite-user stops on a room listed for several accounts`() throws {
        let captured = try ScriptRunner.capture("ducko-invite-user.sh", arguments: ["room@example.com", "bob@example.com"])
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        let source = try #require(captured.sources.first)
        let check = try #require(source.range(of: "if my countOf(targetId, my collectIdentifiers(contactWin, targetId, 0, 30)) > 1 then return \"ERROR: \" & roomJID & \" is listed for more than one account\""))
        #expect(source.range(of: "perform action \"AXShowMenu\" of targetRow", range: check.upperBound ..< source.endIndex) != nil)
    }

    @Test(arguments: [[], ["--group"], ["--group", "Friends", "--new-group", "Ducks", "carol@example.com"]])
    func `ducko-add-contact rejects a missing address or both group options`(_ arguments: [String]) throws {
        let result = try ScriptRunner.run("ducko-add-contact.sh", arguments: arguments)
        #expect(result.exitCode == 1)
        #expect(result.stderr.contains("Usage:"))
    }

    @Test(arguments: [
        [], ["--account"], ["bob@example.com", "rename"], ["bob@example.com", "block", "extra"], ["bob@example.com", "edit"],
        ["bob@example.com", "edit", "Bob", "Friends", "extra"]
    ])
    func `ducko-contact-info rejects an unknown action or misplaced arguments`(_ arguments: [String]) throws {
        let captured = try ScriptRunner.capture("ducko-contact-info.sh", arguments: arguments)
        #expect(captured.result.exitCode == 1)
        #expect(captured.result.stderr.contains("Usage:"))
        #expect(captured.invocations.isEmpty)
    }

    /// Block… asks first, so the script presses the confirmation inside the dialog, which must have appeared.
    @Test func `ducko-contact-info confirms a block inside the dialog`() throws {
        let captured = try ScriptRunner.capture("ducko-contact-info.sh", arguments: ["bob@example.com", "block"])
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        let source = try #require(captured.sources.last)
        let click = try #require(source.range(of: "if buttonId is \"contact-info-block\" then"))
        let dialog = try #require(source.range(of: "set confirmSheet to sheet 1 of infoWin", range: click.upperBound ..< source.endIndex))
        #expect(source.range(of: "my findButtonByLabel(confirmSheet, \"Block\", 0, 30)", range: dialog.upperBound ..< source.endIndex) != nil)
    }

    /// A blocked contact's button reads Unblock and the contact's name, and carries its own identifier, so the script
    /// finds it by that identifier. Unblock acts without a dialog.
    @Test func `ducko-contact-info presses Unblock by its identifier`() throws {
        let captured = try ScriptRunner.capture("ducko-contact-info.sh", arguments: ["bob@example.com", "block"])
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        let source = try #require(captured.sources.last)
        let unblock = try #require(source.range(of: "\"contact-info-unblock\", 0, 30)) is not missing value then set buttonId to \"contact-info-unblock\""))
        #expect(source.range(of: "set actionButton to my findByAttr(infoWin, \"AXIdentifier\", buttonId, 0, 30)", range: unblock.upperBound ..< source.endIndex) != nil)
    }

    /// A confirmed action reaches the server afterwards, so the script reports success only once the window shows the
    /// outcome. Each pass finds the window again by its account, so a closed window fails.
    @Test func `ducko-contact-info waits for the outcome in the window found again`() throws {
        let captured = try ScriptRunner.capture("ducko-contact-info.sh", arguments: ["bob@example.com", "block"])
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.compilerExitCode == 0, "AppleScript failed: \(captured.compilerErrors)")
        let source = try #require(captured.sources.last)
        let confirm = try #require(source.range(of: "set confirmSheet to sheet 1 of infoWin"))
        let wait = try #require(source.range(of: "set settleDeadline to (current date) + 10", range: confirm.upperBound ..< source.endIndex))
        #expect(!source[confirm.lowerBound ..< wait.lowerBound].contains("return \"ok\""))
        let tail = source[wait.upperBound...]
        let refind = try #require(tail.range(of: "my isExactly(foundText, infoPrefix & infoAccount)"))
        let closed = try #require(tail.range(of: "if infoWin is missing value then return \"ERROR: the Contact Info window closed\"", range: refind.upperBound ..< tail.endIndex))
        #expect(tail.range(of: "set outcomeMessage to my missingOutcome(infoWin, infoAction, buttonId, expectedName, groupName)", range: closed.upperBound ..< tail.endIndex) != nil)
        // A block shows as the Unblock button appearing, not as the Block button going away.
        #expect(source.contains("if buttonId is \"contact-info-block\" then set wantedId to \"contact-info-unblock\""))
    }

    /// Sharing and asking are read from the Status row and the lines under it, each in the branch of the action
    /// pressed, so swapped or missing branches fail. The lines are read through their own identifier, not by walking
    /// the window's texts.
    @Test(arguments: [
        ("share-status", "set sharedMessage to my missingSharedStatus(infoWin)", "my showsStatusLine(infoWin, \"\", \" can see your status as soon as \", \" asks.\")"),
        ("ask-to-see", "statusLabel is \"Only you see theirs\"", "my showsStatusLine(infoWin, \"Waiting for \", \"\", \" to answer.\")")
    ])
    func `ducko-contact-info reads sharing from the Status row`(_ action: String, _ labelCheck: String, _ lineCheck: String) throws {
        let captured = try ScriptRunner.capture("ducko-contact-info.sh", arguments: ["bob@example.com", action])
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.argumentsByCall.last?[3] == action)
        let source = try #require(captured.sources.last)
        let handler = try #require(source.range(of: "on missingOutcome("))
        let branch = try #require(source.range(of: "\n    else if infoAction is \"\(action)\" then\n", range: handler.upperBound ..< source.endIndex))
        // The branches of missingOutcome sit at its first indent, so the next one starts the next line found there.
        let branchEnd = try #require(source.range(of: "\n    e", range: branch.upperBound ..< source.endIndex))
        let label = try #require(source.range(of: labelCheck, range: branch.upperBound ..< source.endIndex))
        let line = try #require(source.range(of: lineCheck, range: branch.upperBound ..< source.endIndex))
        #expect(label.upperBound <= branchEnd.lowerBound)
        #expect(line.upperBound <= branchEnd.lowerBound)
        #expect(source.contains("set statusLines to my textValueById(infoWin, \"contact-info-status-lines\")"))
        #expect(source.contains("set statusLabel to my textValueById(infoWin, \"contact-info-status\")"))
        #expect(!source.contains("my collectStaticTexts(infoWin"))
        #expect(!source.contains("my messageTextsContaining(infoWin"))
    }

    /// An outcome the window shows before the press cannot tell that the press worked, so the button must then also go
    /// away.
    @Test(arguments: ["share-status", "ask-to-see"])
    func `ducko-contact-info needs the button gone when the outcome showed before the press`(_ action: String) throws {
        let captured = try ScriptRunner.capture("ducko-contact-info.sh", arguments: ["bob@example.com", action])
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        let source = try #require(captured.sources.last)
        let run = try #require(source.range(of: "on run argv"))
        let branch = try #require(source.range(of: "else if infoAction is \"share-status\" or infoAction is \"ask-to-see\" then", range: run.upperBound ..< source.endIndex))
        let before = try #require(source.range(of: "set outcomeShownBefore to ((my missingOutcome(infoWin, infoAction, buttonId, expectedName, groupName)) is \"\")", range: branch.upperBound ..< source.endIndex))
        let press = try #require(source.range(of: "click actionButton", range: before.upperBound ..< source.endIndex))
        let wait = try #require(source.range(of: "set settleDeadline to (current date) + 10", range: press.upperBound ..< source.endIndex))
        let outcome = try #require(source.range(of: "set outcomeMessage to my missingOutcome(", range: wait.upperBound ..< source.endIndex))
        let buttonGone = try #require(source.range(of: "if outcomeMessage is \"\" and outcomeShownBefore and (my findByAttr(infoWin, \"AXIdentifier\", buttonId, 0, 30)) is not missing value then set outcomeMessage to", range: outcome.upperBound ..< source.endIndex))
        #expect(source.range(of: "if outcomeMessage is \"\" then return \"ok\"", range: buttonGone.upperBound ..< source.endIndex) != nil)
    }

    /// Share My Status beside the pre-approval line approves the request of a contact who has also asked. The app drops
    /// the request, and the button with it, before the server confirms, so only the Status row counts then.
    @Test func `ducko-contact-info waits for the Status row after approving a pending request`() throws {
        let captured = try ScriptRunner.capture("ducko-contact-info.sh", arguments: ["bob@example.com", "share-status"])
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.compilerExitCode == 0, "AppleScript failed: \(captured.compilerErrors)")
        let source = try #require(captured.sources.last)
        let run = try #require(source.range(of: "on run argv"))
        let before = try #require(source.range(of: "set outcomeShownBefore to ((my missingOutcome(", range: run.upperBound ..< source.endIndex))
        let approves = try #require(source.range(of: "set approvesPendingRequest to (infoAction is \"share-status\" and outcomeShownBefore)", range: before.upperBound ..< source.endIndex))
        let press = try #require(source.range(of: "click actionButton", range: approves.upperBound ..< source.endIndex))
        let wait = try #require(source.range(of: "set settleDeadline to (current date) + 10", range: press.upperBound ..< source.endIndex))
        let status = try #require(source.range(of: "if outcomeMessage is \"\" and approvesPendingRequest then set outcomeMessage to my missingSharedStatus(infoWin)", range: wait.upperBound ..< source.endIndex))
        #expect(source.range(of: "if outcomeMessage is \"\" then return \"ok\"", range: status.upperBound ..< source.endIndex) != nil)
        // Only the labels that say the contact sees your status pass, never the pre-approval line.
        let handler = try #require(source.range(of: "on missingSharedStatus(infoWin)"))
        let handlerEnd = try #require(source.range(of: "end missingSharedStatus", range: handler.upperBound ..< source.endIndex))
        let body = source[handler.upperBound ..< handlerEnd.lowerBound]
        #expect(body.contains("if statusLabel is \"Shared both ways\" or (statusLabel starts with \"Only \" and statusLabel ends with \" sees yours\") then return \"\""))
        #expect(!body.contains("showsStatusLine"))
    }

    /// The edit outcome compares the read-only Name row with the name as the app saves it, trimmed. It first requires
    /// the window to still show the contact in your contacts, since a removed contact leaves no Name row, which reads
    /// as no name.
    @Test func `ducko-contact-info compares the Name row with the trimmed name`() throws {
        let captured = try ScriptRunner.capture("ducko-contact-info.sh", arguments: ["bob@example.com", "edit", " \t Bob \n"])
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.argumentsByCall.last?.last == "Bob")
        let source = try #require(captured.sources.last)
        let branch = try #require(source.range(of: "\n    else if infoAction is \"edit\" then\n"))
        let inContacts = try #require(source.range(of: "if (my findByAttr(infoWin, \"AXIdentifier\", \"contact-info-status\", 0, 30)) is missing value then return", range: branch.upperBound ..< source.endIndex))
        let name = try #require(source.range(of: "set shownName to my nameRowValue(infoWin)", range: inContacts.upperBound ..< source.endIndex))
        #expect(source.range(of: "if shownName is missing value then return", range: name.upperBound ..< source.endIndex) != nil)
        #expect(source.contains("set namesDiffer to not (my isExactly(shownName, expectedName))"))
        #expect(source.contains("\"contact-info-name\""))
    }

    /// An edit given a group also waits for the Group row to show it.
    @Test(arguments: ["Friends", "None"])
    func `ducko-contact-info compares the Group row with the group picked`(_ group: String) throws {
        let captured = try ScriptRunner.capture("ducko-contact-info.sh", arguments: ["bob@example.com", "edit", "Bob", group])
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.argumentsByCall.last?[6] == group)
        let source = try #require(captured.sources.last)
        let branch = try #require(source.range(of: "\n    else if infoAction is \"edit\" then\n"))
        let branchEnd = try #require(source.range(of: "\n    e", range: branch.upperBound ..< source.endIndex))
        let read = try #require(source.range(of: "set shownGroup to my textValueById(infoWin, \"contact-info-group\")", range: branch.upperBound ..< source.endIndex))
        let compare = try #require(source.range(of: "if not (my isExactly(shownGroup, expectedGroup)) then return", range: read.upperBound ..< source.endIndex))
        #expect(compare.upperBound <= branchEnd.lowerBound)
        #expect(source.contains("on missingOutcome(infoWin, infoAction, buttonId, expectedName, expectedGroup)"))
    }

    /// Block… asks first, so the script confirms inside the dialog, then waits for the row to read Blocked or for the
    /// Contacts notice. Unblock acts at once. The direction comes from the action argument, and only the block branch
    /// presses the confirmation. A row value that cannot be read is no outcome.
    @Test(arguments: ["block", "unblock"])
    func `ducko-block-contact confirms in the dialog and waits for the row`(_ action: String) throws {
        let captured = try ScriptRunner.capture("ducko-block-contact.sh", arguments: [action, "bob@example.com"])
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.compilerExitCode == 0, "AppleScript failed: \(captured.compilerErrors)")
        #expect(captured.argumentsByCall.last == ["-", action, "bob@example.com"])
        let source = try #require(captured.sources.last)
        let direction = try #require(source.range(of: "set blockAction to item 1 of argv"))
        let wants = try #require(source.range(of: "set wantsBlocked to (blockAction is \"block\")", range: direction.upperBound ..< source.endIndex))
        let menuItem = action == "block" ? "Block\u{2026}" : "Unblock"
        // A contact row's menu holds group submenus, so only the menu's own items are searched.
        let click = try #require(source.range(of: "my findMenuItemByName(m, \"\(menuItem)\")", range: wants.upperBound ..< source.endIndex))
        #expect(!source.contains("my findByRoleAndName(contactWin, \"AXMenuItem\""))
        let branch = try #require(source.range(of: "if wantsBlocked then", range: click.upperBound ..< source.endIndex))
        let dialog = try #require(source.range(of: "set confirmSheet to sheet 1 of contactWin", range: branch.upperBound ..< source.endIndex))
        let confirm = try #require(source.range(of: "my findButtonByLabel(confirmSheet, \"Block\", 0, 30)", range: dialog.upperBound ..< source.endIndex))
        let branchEnd = try #require(source.range(of: "end if", range: confirm.upperBound ..< source.endIndex))
        #expect(!source[branch.upperBound ..< confirm.lowerBound].contains("end if"))
        let tail = source[branchEnd.upperBound...]
        let notice = try #require(tail.range(of: "set noticeElem to my findByAttr(contactWin, \"AXIdentifier\", \"roster-notice\", 0, 30)"))
        let unknown = try #require(tail.range(of: "if blockState is \"unknown\" then", range: notice.upperBound ..< tail.endIndex))
        #expect(tail.range(of: "else if (blockState is \"blocked\") is wantsBlocked then", range: unknown.upperBound ..< tail.endIndex) != nil)
        #expect(source.contains("on error\n            return \"unknown\""))
    }

    /// The row lookup and the read-back go through findByAttr, which compares the identifier exactly, so a JID that
    /// differs only in case or by "ß" for "ss" acts on no other contact.
    @Test(arguments: ["ducko-block-contact.sh", "ducko-contact-info.sh"])
    func `contact scripts compare the target identifier exactly`(_ script: String) throws {
        let arguments = script == "ducko-block-contact.sh" ? ["unblock", "bob@example.com"] : ["bob@example.com", "block"]
        let captured = try ScriptRunner.capture(script, arguments: arguments)
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        for source in captured.sources {
            #expect(source.contains("if my isExactly(value of attribute attrName of c, attrValue) then return c"))
        }
        if script == "ducko-contact-info.sh" {
            let rowLookup = try #require(captured.sources.first)
            #expect(rowLookup.contains("set rowMatches to (my isExactly(rowText, rowPrefix)) or (my startsExactly(rowText, rowPrefix & \"|\"))"))
            #expect(rowLookup.contains("set rowMatches to my isExactly(rowText, rowPrefix & \"|\" & acct)"))
        }
    }

    /// Both contact scripts end their outcome wait with the text of the window's roster notice, and press a dialog's
    /// confirmation inside the dialog, through the shared generators.
    @Test(arguments: [
        ("ducko-contact-info.sh", ["bob@example.com", "remove"], "infoWin", "contact-info-roster-notice", "Remove Contact"),
        ("ducko-contact-info.sh", ["bob@example.com", "block"], "infoWin", "contact-info-roster-notice", "Block"),
        ("ducko-block-contact.sh", ["block", "bob@example.com"], "contactWin", "roster-notice", "Block")
    ])
    func `contact scripts share the notice reader and the dialog confirmation`(
        _ script: String, _ arguments: [String], _ window: String, _ notice: String, _ confirmLabel: String
    ) throws {
        let captured = try ScriptRunner.capture(script, arguments: arguments)
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.compilerExitCode == 0, "AppleScript failed: \(captured.compilerErrors)")
        let source = try #require(captured.sources.last)
        let dialog = try #require(source.range(of: "set confirmSheet to sheet 1 of \(window)"))
        let confirm = try #require(source.range(of: "my findButtonByLabel(confirmSheet, \"\(confirmLabel)\", 0, 30)", range: dialog.upperBound ..< source.endIndex))
        let wait = try #require(source.range(of: "set settleDeadline to (current date) + 10", range: confirm.upperBound ..< source.endIndex))
        let noticeLookup = try #require(source.range(of: "set noticeElem to my findByAttr(\(window), \"AXIdentifier\", \"\(notice)\", 0, 30)", range: wait.upperBound ..< source.endIndex))
        let noticeText = try #require(source.range(of: "set noticeMessage to (value of item 1 of (my collectStaticTexts(noticeElem, 0, 5))) as text", range: noticeLookup.upperBound ..< source.endIndex))
        #expect(source.range(of: "return \"ERROR: \" & noticeMessage", range: noticeText.upperBound ..< source.endIndex) != nil)
    }

    @Test func `ducko_as_confirm_in_dialog compiles and presses inside the dialog`() throws {
        let compiled = try compileSnippet("ducko_as_confirm_in_dialog targetWin 'Remove Contact' remove")
        #expect(compiled.exitCode == 0, "AppleScript failed: \(compiled.errors)")
        let source = compiled.source
        let missing = try #require(source.range(of: "if (count of sheets of targetWin) is 0 then return \"ERROR: remove confirmation did not appear\""))
        let dialog = try #require(source.range(of: "set confirmSheet to sheet 1 of targetWin", range: missing.upperBound ..< source.endIndex))
        #expect(source.range(of: "my findButtonByLabel(confirmSheet, \"Remove Contact\", 0, 30)", range: dialog.upperBound ..< source.endIndex) != nil)
        #expect(source.contains("return \"ERROR: remove confirmation button not found\""))
    }

    @Test func `ducko_as_return_notice compiles and returns the notice text`() throws {
        let compiled = try compileSnippet("ducko_as_return_notice targetWin '\"roster-notice\"' 'the window shows a notice'")
        #expect(compiled.exitCode == 0, "AppleScript failed: \(compiled.errors)")
        let source = compiled.source
        let notice = try #require(source.range(of: "set noticeElem to my findByAttr(targetWin, \"AXIdentifier\", \"roster-notice\", 0, 30)"))
        let fallback = try #require(source.range(of: "set noticeMessage to \"the window shows a notice\"", range: notice.upperBound ..< source.endIndex))
        let text = try #require(source.range(of: "set noticeMessage to (value of item 1 of (my collectStaticTexts(noticeElem, 0, 5))) as text", range: fallback.upperBound ..< source.endIndex))
        #expect(source.range(of: "return \"ERROR: \" & noticeMessage", range: text.upperBound ..< source.endIndex) != nil)
    }

    @Test(arguments: [[], ["bob@example.com"], ["--none"], ["bob@example.com", "--new"], ["bob@example.com", "--new", "   "], ["bob@example.com", "--none", "--add"], ["bob@example.com", "Work", "--from"]])
    func `ducko-move-to-group rejects a missing contact, target or option value`(_ arguments: [String]) throws {
        let captured = try ScriptRunner.capture("ducko-move-to-group.sh", arguments: arguments)
        #expect(captured.result.exitCode == 1)
        #expect(captured.result.stderr.contains("Usage:"))
        #expect(captured.invocations.isEmpty)
    }

    @Test(arguments: [[], ["block"], ["mute", "bob@example.com"], ["block", "bob@example.com", "extra"]])
    func `ducko-block-contact rejects an unknown action or misplaced arguments`(_ arguments: [String]) throws {
        let captured = try ScriptRunner.capture("ducko-block-contact.sh", arguments: arguments)
        #expect(captured.result.exitCode == 1)
        #expect(captured.result.stderr.contains("Usage:"))
        #expect(captured.invocations.isEmpty)
    }

    /// A group named like a built-in item matches its title twice, so the pick stops unless the caller asked for the
    /// built-in item.
    @Test(arguments: [("", false), ("true", true)])
    func `ducko_as_pick_group stops on a title that matches twice`(_ builtin: String, _ picksBuiltin: Bool) throws {
        let compiled = try compileSnippet("ducko_as_pick_group '\"group-picker\"' targetWin wantedGroup \(builtin)")
        #expect(compiled.exitCode == 0, "AppleScript failed: \(compiled.errors)")
        #expect(compiled.source.contains("if not (\(picksBuiltin ? "true" : "false")) then"))
        #expect(compiled.source.contains("return \"ERROR: the Group pop-up has more than one item named \" & wantedGroup"))
        #expect(compiled.source.contains("click menu item groupIndex of menu 1 of groupPicker"))
    }

    /// Asked for a real group, a title that matches only a built-in item, such as None with no group named None, stops
    /// the pick rather than choosing the built-in item.
    @Test(arguments: [("", false), ("true", true)])
    func `ducko_as_pick_group stops when only a built-in item matches a real group`(_ builtin: String, _ picksBuiltin: Bool) throws {
        let compiled = try compileSnippet("ducko_as_pick_group '\"group-picker\"' targetWin wantedGroup \(builtin)")
        #expect(compiled.exitCode == 0, "AppleScript failed: \(compiled.errors)")
        let source = compiled.source
        let real = try #require(source.range(of: "if noneIndex is not 0 and itemIndex > noneIndex and itemIndex < (count of groupItemNames) then set end of realGroupIndexes to itemIndex"))
        let refusal = try #require(source.range(of: "if (count of realGroupIndexes) is 0 and not (\(picksBuiltin ? "true" : "false")) then", range: real.upperBound ..< source.endIndex))
        #expect(source.range(of: "return \"ERROR: the Group pop-up has no group named \" & wantedGroup", range: refusal.upperBound ..< source.endIndex) != nil)
    }

    @Test(arguments: ["window", "sheets"])
    func `ducko_as_await_element compiles and reports an element that never appears`(_ scope: String) throws {
        let compiled = try compileSnippet("ducko_as_await_element '\"field-id\"' targetWin \(scope) 5 'field-id not found' foundField")
        #expect(compiled.exitCode == 0, "AppleScript failed: \(compiled.errors)")
        #expect(compiled.source.contains("return \"ERROR: field-id not found\""))
        #expect(compiled.source.contains(scope == "sheets" ? "my findInSheets(targetWin, \"field-id\")" : "my findByAttr(targetWin, \"AXIdentifier\", \"field-id\", 0, 30)"))
        // A sheet settles before the wait ends, and the element is looked up again after the settle.
        #expect(compiled.source.contains("if elementSettled then exit repeat") == (scope == "sheets"))
    }

    /// The Room Settings opener refuses while a sheet is open, then waits for the sheet its menu item opens.
    @Test func `ducko-room-settings waits for its sheet after the menu click`() throws {
        let captured = try ScriptRunner.capture("ducko-room-settings.sh", arguments: ["room@example.com"])
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        let source = try #require(captured.sources.first)
        let refusal = try #require(source.range(of: "a Room Settings sheet is open already"))
        let click = try #require(source.range(of: "Room Settings\u{2026}", range: refusal.upperBound ..< source.endIndex))
        let wait = try #require(source.range(of: "my findInSheets(contactWin, \"room-settings-view\")", range: click.upperBound ..< source.endIndex))
        #expect(source.range(of: "return \"ok\"", range: wait.upperBound ..< source.endIndex) != nil)
    }

    /// A window found by its scene id is held by its title, so a wait given the scene finds the window again inside its
    /// loop, before each lookup.
    @Test func `ducko_as_await_element given a scene finds the window again on each pass`() throws {
        let compiled = try compileSnippet("ducko_as_await_element '\"field-id\"' chatWin sheets 5 'field-id not found' foundField '\"chat\"'")
        #expect(compiled.exitCode == 0, "AppleScript failed: \(compiled.errors)")
        let source = compiled.source
        let deadline = try #require(source.range(of: "set elementDeadline"))
        let loop = try #require(source.range(of: "\n            repeat\n", range: deadline.upperBound ..< source.endIndex))
        let refind = try #require(source.range(of: "set chatWin to contents of candidateWin", range: loop.upperBound ..< source.endIndex))
        let lookup = try #require(source.range(of: "set foundField to my findInSheets(chatWin, \"field-id\")", range: refind.upperBound ..< source.endIndex))
        let loopEnd = try #require(source.range(of: "\n            end repeat", range: lookup.upperBound ..< source.endIndex))
        #expect(lookup.upperBound <= loopEnd.lowerBound)
        #expect(source.contains("if chatWin is not missing value then set foundField to"))
    }

    /// A loop that matches nothing leaves its variable at the last window, so the lookups must not loop with the
    /// variable they set.
    @Test(arguments: ["ducko_as_raise_scene_window welcome 'Welcome window not found' win", "ducko_as_find_content_window '\"info-\"' '\"\"' win winId"])
    func `window lookups keep their loop variable apart from the window they set`(_ helperCall: String) throws {
        let compiled = try compileSnippet(helperCall)
        #expect(compiled.exitCode == 0, "AppleScript failed: \(compiled.errors)")
        #expect(compiled.source.contains("set win to missing value"))
        #expect(!compiled.source.contains("repeat with win in"))
    }

    @Test func `ducko-status refuses an unknown status before osascript`() throws {
        let captured = try ScriptRunner.capture("ducko-status.sh", arguments: ["busy"])
        #expect(captured.result.exitCode == 1)
        #expect(captured.result.stderr.contains("unknown status: busy"))
        #expect(captured.invocations.isEmpty)
    }

    @Test func `ducko-room-topic refuses a topic with a carriage return before typing`() throws {
        let captured = try ScriptRunner.capture("ducko-room-topic.sh", arguments: ["two\rlines"])
        #expect(captured.result.exitCode == 1)
        #expect(captured.result.stderr.contains("Usage:"))
        #expect(captured.invocations.isEmpty)
    }

    @Test func `ducko_as_fill_element compiles and clears the field for an empty value`() throws {
        let compiled = try compileSnippet("ducko_as_fill_element typedField typedText")
        #expect(compiled.exitCode == 0, "AppleScript failed: \(compiled.errors)")
        #expect(compiled.source.contains("if typedText is \"\" then\n                key code 51\n            else\n                keystroke typedText"))
        #expect(compiled.source.contains("return \"ERROR: the field did not take the keyboard focus\""))
    }

    @Test func `ducko_as_await_field_value compiles and reports a field without the typed text`() throws {
        let compiled = try compileSnippet("ducko_as_await_field_value typedField typedText")
        #expect(compiled.exitCode == 0, "AppleScript failed: \(compiled.errors)")
        #expect(compiled.source.contains("return \"ERROR: the field does not hold the typed text\""))
        #expect(compiled.source.contains("if my isExactly(fieldValue, typedText) then exit repeat"))
    }

    @Test(arguments: [
        ("DONE:Import Complete\nAccounts connected: 1/1", true),
        ("DONE:Import Complete", true),
        ("ERROR: No Accounts Connected\nunreach@example.com: Connection refused", false),
        ("ERROR: 1: the server offers only PLAIN", false)
    ])
    func `ducko-import reports the outcome of the import`(_ response: String, _ succeeds: Bool) throws {
        let captured = try ScriptRunner.capture("ducko-import.sh", arguments: [], response: response)
        #expect((captured.result.exitCode == 0) == succeeds)
        if succeeds {
            #expect(captured.result.stdout == "\(response.dropFirst("DONE:".count))\n")
        } else {
            #expect(captured.result.stderr == "\(response)\n")
        }
    }

    @Test(arguments: [
        ("REPORT:room@muc.example.com\nother@muc.example.com\n", "room@muc.example.com\nother@muc.example.com\n", true),
        ("REPORT:0 results\n", "0 results\n", true),
        ("ERROR: The server is limiting channel searches, try again in 30 s", "ERROR: The server is limiting channel searches, try again in 30 s\n", false)
    ])
    func `ducko-channel-search prints the rooms found or the reason it failed`(_ response: String, _ shown: String, _ succeeds: Bool) throws {
        let captured = try ScriptRunner.capture("ducko-channel-search.sh", arguments: ["ducko"], response: response)
        #expect((captured.result.exitCode == 0) == succeeds)
        #expect((succeeds ? captured.result.stdout : captured.result.stderr) == shown)
    }

    /// Runs the row choice of ducko-join-room through osascript.
    @Test(arguments: [
        RoomRowCase(matching: ["room-row-a@x"], prior: [], isJid: true, pastDeadline: false, picked: "room-row-a@x"),
        RoomRowCase(matching: ["room-row-a@x"], prior: ["room-row-a@x"], isJid: true, pastDeadline: false, picked: "room-row-a@x"),
        RoomRowCase(matching: [], prior: [], isJid: true, pastDeadline: false, picked: ""),
        RoomRowCase(matching: [], prior: [], isJid: true, pastDeadline: true, picked: "none"),
        RoomRowCase(matching: ["room-row-a@x", "room-row-a@y"], prior: ["room-row-a@x"], isJid: false, pastDeadline: false, picked: "room-row-a@y"),
        RoomRowCase(matching: ["room-row-a@x"], prior: ["room-row-a@x"], isJid: false, pastDeadline: false, picked: ""),
        RoomRowCase(matching: ["room-row-a@x"], prior: ["room-row-a@x"], isJid: false, pastDeadline: true, picked: "room-row-a@x"),
        RoomRowCase(matching: ["room-row-a@x", "room-row-a@y"], prior: ["room-row-a@x", "room-row-a@y"], isJid: false, pastDeadline: true, picked: "ambiguous"),
        RoomRowCase(matching: [], prior: [], isJid: false, pastDeadline: true, picked: "none"),
        RoomRowCase(
            matching: ["room-row-lobby@x", "room-row-lobby@x", "room-row-lobby@y"], prior: ["room-row-lobby@x", "room-row-lobby@y"],
            isJid: false, pastDeadline: false, picked: "room-row-lobby@x"
        ),
        RoomRowCase(matching: ["room-row-a@x", "room-row-a@x"], prior: ["room-row-a@x", "room-row-a@x"], isJid: false, pastDeadline: true, picked: "room-row-a@x")
    ])
    func `ducko-join-room picks the row its join produced`(_ fixture: RoomRowCase) throws {
        func list(_ ids: [String]) -> String {
            "{" + ids.map { "\"\($0)\"" }.joined(separator: ", ") + "}"
        }
        let call = "return my pickRoomRow(\(list(fixture.matching)), \(list(fixture.prior)), \(fixture.isJid), \(fixture.pastDeadline))"
        let result = try runHandlers(call)
        #expect(result.exitCode == 0, "osascript failed: \(result.stderr)")
        #expect(result.stdout == "\(fixture.picked)\n")
    }

    @Test func `ducko-search prints the match total`() throws {
        let captured = try ScriptRunner.capture("ducko-search.sh", arguments: ["nonsense"], response: "MATCHES:0")
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.result.stdout == "Matches: 0\n")
    }

    /// On a host that is a VM, as CI runners are, a helper whose check-only exit regressed gets past its VM check. So
    /// this points Foundation's home folder at an empty temporary one, where such a run writes its folders. That leaves
    /// the defaults domain where it is, which is why the cases that pass the profile check use `checkOnlyProfile`.
    private func runSeedHelperCheckOnly(_ arguments: [String]) throws -> ScriptResult {
        let helper = ScriptRunner.scriptsDirectory.appendingPathComponent("ducko-import-seed.swift").path
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("Ducko seed home \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        var environment = ProcessInfo.processInfo.environment
        environment["DUCKO_IMPORT_SEED_CHECK_ONLY"] = "1"
        environment["CFFIXED_USER_HOME"] = home.path
        return try ScriptRunner.bash(["-c", "exec swift \"$@\"", "bash", helper] + arguments, environment: environment)
    }

    /// Runs body in a run handler after the shared handlers, which needs no app, with the lowercasing handler first when
    /// lowercase is set.
    private func runHandlers(_ body: String, lowercase: Bool = false) throws -> ScriptResult {
        let helpers = ScriptRunner.scriptsDirectory.appendingPathComponent("ducko-helpers.sh").path
        let lowercaseHandler = lowercase ? "ducko_as_lowercase_handler; " : ""
        return try ScriptRunner.bash([
            "-c", "source \"$1\"; { \(lowercaseHandler)ducko_as_handlers; echo 'on run'; echo \"$2\"; echo 'end run'; } | /usr/bin/osascript -",
            "bash", helpers, body
        ])
    }

    /// Wraps a helper's output in a script that targets the app's process, as the scripts emit it, and compiles it.
    private func compileSnippet(_ helperCall: String) throws -> CompiledSnippet {
        let helpers = ScriptRunner.scriptsDirectory.appendingPathComponent("ducko-helpers.sh").path
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).scpt")
        defer { try? FileManager.default.removeItem(at: output) }
        let emitted = try ScriptRunner.bash([
            "-c",
            "source \"$1\"; ducko_as_handlers; echo 'on run'; echo 'tell application \"System Events\"'; echo 'tell process \"DuckoUITest\"'; eval \"$2\"; echo 'end tell'; echo 'end tell'; echo 'end run'",
            "bash", helpers, helperCall
        ])
        let compiled = try ScriptRunner.bash([
            "-c", "printf '%s' \"$1\" | osacompile -o \"$2\" -", "bash", emitted.stdout, output.path
        ])
        return CompiledSnippet(source: emitted.stdout, exitCode: compiled.exitCode, errors: compiled.stderr)
    }

    func emitContextMenuSnippet(mode: String, scope: String = "") throws -> String {
        let helpers = ScriptRunner.scriptsDirectory.appendingPathComponent("ducko-helpers.sh").path
        let result = try ScriptRunner.bash([
            "-c",
            "source \"$1\"; ducko_as_click_context_menu_item Reply targetElem targetWin \"\" \"$2\" \"$3\"",
            "bash", helpers, mode, scope
        ])
        return result.stdout
    }
}

/// Identifiers, JIDs and names compared code point by code point, by the shared handlers and the lookups built on them.
extension ScriptValidationTests {
    /// AppleScript's default comparison equates what its collation does, such as "ß" and "ss", case, or hiragana and
    /// katakana, which the exact handlers must tell apart. Identical text still matches.
    @Test(arguments: [
        ("\"stra\" & (character id 223) & \"e@x\"", "\"strasse@x\"", false),
        ("\"Bob@x\"", "\"bob@x\"", false),
        ("(character id 12354) & \"@example.com\"", "(character id 12450) & \"@example.com\"", false),
        ("\"bob@x\"", "\"bob@x\"", true),
        ("(character id 12354) & \"@example.com\"", "(character id 12354) & \"@example.com\"", true)
    ])
    func `exact handlers tell apart what the default comparison equates`(_ left: String, _ right: String, _ matches: Bool) throws {
        let bodies = [
            ("return my isExactly(\(left), \(right))", matches),
            ("return my startsExactly(\(left) & \"|a\", \(right))", matches),
            ("return (my countOf(\(left), {\(right)})) is 1", matches),
            // The default comparison equates every pair, so each one differs only in what the exact handlers must see.
            ("return (\(left)) is (\(right))", true)
        ]
        for (body, expected) in bodies {
            let result = try runHandlers(body)
            #expect(result.exitCode == 0, "osascript failed: \(result.stderr)")
            #expect(result.stdout == "\(expected)\n", "\(body)")
        }
    }

    /// A value that is not text matches nothing, and every text starts with an empty prefix.
    @Test(arguments: [
        ("my isExactly(missing value, missing value)", false),
        ("my isExactly(\"\", \"\")", true),
        ("my startsExactly(missing value, \"a\")", false),
        ("my startsExactly(\"abc\", \"\")", true),
        ("my startsExactly(\"ab\", \"abc\")", false)
    ])
    func `exact handlers treat missing and empty values plainly`(_ call: String, _ expected: Bool) throws {
        let result = try runHandlers("return \(call)")
        #expect(result.exitCode == 0, "osascript failed: \(result.stderr)")
        #expect(result.stdout == "\(expected)\n", "\(call)")
    }

    /// A chat tab or account row is picked by its identifier compared exactly, so a JID that differs only in ways the
    /// default comparison ignores, or that a longer JID starts with, picks no other tab or row.
    @Test(arguments: [
        ("my isChatTabId(\"chat-tab-bob@x\", \"bob@x\")", true),
        ("my isChatTabId(\"chat-tab-bob@x|alice@y\", \"bob@x\")", true),
        ("my isChatTabId(\"chat-tab-Bob@x\", \"bob@x\")", false),
        ("my isChatTabId(\"chat-tab-bob@xy\", \"bob@x\")", false),
        ("my isChatTabId(\"chat-tab-stra\" & (character id 223) & \"e@x\", \"strasse@x\")", false),
        ("my isAccountRowId(\"account-row-alice@x\", \"alice@x\")", true),
        ("my isAccountRowId(\"account-row-Alice@x\", \"alice@x\")", false),
        ("my isAccountRowId(\"account-row-alice@xy\", \"alice@x\")", false),
        ("my isAccountRowId(\"account-row-alice@x\", \"\")", true),
        ("my isAccountRowId(\"Account-Row-alice@x\", \"\")", false)
    ])
    func `chat tab and account row checks match identifiers exactly`(_ call: String, _ expected: Bool) throws {
        let result = try runHandlers("return \(call)")
        #expect(result.exitCode == 0, "osascript failed: \(result.stderr)")
        #expect(result.stdout == "\(expected)\n", "\(call)")
    }

    /// findChatTab, findAccountRow and collectIdentifiers walk System Events elements, so each is pinned to its exact
    /// check by its text.
    @Test(arguments: [
        ("findChatTab", "if my isChatTabId(value of attribute \"AXIdentifier\" of c, jid) then return contents of c"),
        ("findAccountRow", "if my isAccountRowId(value of attribute \"AXIdentifier\" of c, accountJid) then return c"),
        ("collectIdentifiers", "if my startsExactly(elemId, prefixWanted) then")
    ])
    func `chat tab and account row lookups go through the exact checks`(_ handler: String, _ check: String) throws {
        let helpers = ScriptRunner.scriptsDirectory.appendingPathComponent("ducko-helpers.sh").path
        let source = try ScriptRunner.bash(["-c", "source \"$1\"; ducko_as_handlers", "bash", helpers]).stdout
        let start = try #require(source.range(of: "on \(handler)("))
        let end = try #require(source.range(of: "end \(handler)", range: start.upperBound ..< source.endIndex))
        let body = source[start.upperBound ..< end.lowerBound]
        #expect(body.contains(check))
        #expect(!body.contains(" starts with "))
        #expect(!body.contains("AXIdentifier\" of c) is "))
    }

    /// The window lowercases a bare room name without regard to the locale, so the script lowercases the row prefix the
    /// same way before it matches rows exactly.
    @Test(arguments: [
        ("\"room-row-My--Room@\"", "\"room-row-my--room@\""),
        ("\"room-row-\" & (character id 201) & \"T@\"", "\"room-row-\" & (character id 233) & \"t@\""),
        ("\"room-row-I@\"", "\"room-row-i@\""),
        ("\"room-row-\" & (character id 927) & (character id 916) & (character id 927) & (character id 931) & \"-Room@\"", "\"room-row-\" & (character id 959) & (character id 948) & (character id 959) & (character id 963) & \"-room@\"")
    ])
    func `lowercasedText lowercases as the Join Room window does`(_ input: String, _ expected: String) throws {
        let result = try runHandlers("return my isExactly(my lowercasedText(\(input)), \(expected))", lowercase: true)
        #expect(result.exitCode == 0, "osascript failed: \(result.stderr)")
        #expect(result.stdout == "true\n")
    }

    @Test func `ducko-join-room matches the lowercased row of a bare name exactly`() throws {
        let captured = try ScriptRunner.capture("ducko-join-room.sh", arguments: ["My Room"], response: "JOINED:my-room@muc.example.com")
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.compilerExitCode == 0, "AppleScript failed: \(captured.compilerErrors)")
        #expect(captured.argumentsByCall.last?[3] == "room-row-My-Room@")
        #expect(captured.argumentsByCall.last?[4] == "false")
        let source = try #require(captured.sources.last)
        #expect(source.hasPrefix("use AppleScript version"))
        let run = try #require(source.range(of: "on run argv"))
        let kind = try #require(source.range(of: "set isJid to my isExactly(item 4 of argv, \"true\")", range: run.upperBound ..< source.endIndex))
        let lowercase = try #require(source.range(of: "if not isJid then set rowPrefix to my lowercasedText(rowPrefix)", range: kind.upperBound ..< source.endIndex))
        #expect(source.range(of: "if not isJid then set priorRows to my roomRows(contactWin, rowPrefix, isJid)", range: lowercase.upperBound ..< source.endIndex) != nil)
        #expect(source.contains("if (not isJid) or (my isExactly(rowText, rowPrefix)) then set end of matches to rowText"))
    }
}

private extension ScriptValidationTests {
    @Test(arguments: handlerScriptCases)
    func `shared handler wrappers compile and preserve argv without running the app`(_ fixture: HandlerScriptCase) throws {
        let result = try ScriptRunner.capture(
            fixture.script, arguments: fixture.arguments, response: fixture.response, vmPresent: fixture.vmPresent, environment: fixture.environment
        )
        #expect(result.result.exitCode == 0, "Wrapper failed: \(result.result.stderr)")
        #expect(result.compilerExitCode == 0, "AppleScript failed: \(result.compilerErrors)")
        #expect(result.argumentsByCall == fixture.earlierCallArguments + [fixture.appleScriptArguments])
        #expect(result.invocations == fixture.invocations)
        for source in result.sources {
            #expect(source.contains("on findByAttr("))
            #expect(source.contains("on findByRoleAndName("))
            #expect(!source.contains(scriptSpecialArgument))
            #expect(!source.contains(scriptSpecialLine))
            // osacompile accepts a call to a handler nobody defines, which fails only when it runs.
            for call in source.matches(of: /my ([A-Za-z][A-Za-z0-9]*)\(/) {
                #expect(source.contains("on \(call.1)("), "\(fixture.script) calls an undefined handler \(call.1)")
            }
        }
    }

    @Test(arguments: handlerScriptCases)
    func `wrappers cannot bypass the inert command path`(_ fixture: HandlerScriptCase) throws {
        let source = try String(contentsOf: ScriptRunner.scriptsDirectory.appendingPathComponent(fixture.script), encoding: .utf8)
        let body = source.split(separator: "\n").dropFirst().joined(separator: "\n")
        for prefix in ["/bin/", "/sbin/", "/usr/", "/Applications/", "/System/"] {
            #expect(!body.contains(prefix), "Absolute execution needs a fixture safety review: \(fixture.script)")
        }
        #expect(body.contains("source \"$SCRIPT"))
        #expect(body.contains("$(ducko_as_handlers)"))
    }
}

/// A helper's output wrapped in a script for the app's process, with the result of compiling it.
private struct CompiledSnippet {
    let source: String
    let exitCode: Int32
    let errors: String
}

/// The matching row ids, the ids listed before the submit, whether the input was a room JID, whether the deadline has
/// passed, and the row ducko-join-room should pick.
struct RoomRowCase {
    let matching: [String]
    let prior: [String]
    let isJid: Bool
    let pastDeadline: Bool
    let picked: String
}

private struct HandlerScriptCase {
    let script: String
    let arguments: [String]
    let appleScriptArguments: [String]
    var response = "ok"
    var invocations = ["osascript"]
    /// Arguments of the osascript calls before the last, for scripts that call it more than once.
    var earlierCallArguments: [[String]] = []
    var environment: [String: String] = [:]
    var vmPresent = false
}

/// Every `ducko-*.sh` the skill runs, leaving out the sourced helper library.
private func automationScripts() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: ScriptRunner.scriptsDirectory.path)
        .filter { $0.hasPrefix("ducko-") && $0.hasSuffix(".sh") && $0 != "ducko-helpers.sh" }
        .sorted()
}

/// A profile name no workflow uses, for the seed helper's check-only runs.
private let checkOnlyProfile = "import-check-only"

private let scriptSpecialArgument = "quote\" and ' newline\n dollar$ backtick` backslash\\ $(not-a-command)"

/// The same characters on one line, for a script that types its argument and refuses a line break.
private let scriptSpecialLine = "quote\" and ' dollar$ backtick` backslash\\ $(not-a-command)"

private let handlerScriptCases: [HandlerScriptCase] = [
    HandlerScriptCase(script: "ducko-add-affiliation.sh", arguments: ["room@example.com", scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument], invocations: ["ducko-room-settings.sh", "ducko-room-settings-tab.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-account-status.sh", arguments: [scriptSpecialArgument, "xa"], appleScriptArguments: ["-", scriptSpecialArgument, "Extended Away"]),
    HandlerScriptCase(script: "ducko-add-bookmark.sh", arguments: [scriptSpecialArgument, scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, scriptSpecialArgument, scriptSpecialArgument, "off"], invocations: ["ducko-bookmarks.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-add-bookmark.sh", arguments: ["--autojoin", scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, "", "", "on"], invocations: ["ducko-bookmarks.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-add-contact.sh", arguments: [scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, scriptSpecialArgument, "", ""]),
    HandlerScriptCase(script: "ducko-add-contact.sh", arguments: ["--group", scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, "", scriptSpecialArgument, ""]),
    HandlerScriptCase(script: "ducko-add-contact.sh", arguments: ["--new-group", scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, "", "", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-attach.sh", arguments: ["/etc/hosts"], appleScriptArguments: [], invocations: ["osascript", "swift"], environment: ["DUCKO_PID": "4242"]),
    HandlerScriptCase(script: "ducko-avatar.sh", arguments: ["/etc/hosts"], appleScriptArguments: [], invocations: ["ducko-profile.sh", "osascript", "swift"], environment: ["DUCKO_PID": "4242"]),
    HandlerScriptCase(script: "ducko-avatar-remove.sh", arguments: [], appleScriptArguments: [], invocations: ["ducko-profile.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-bookmarks.sh", arguments: [], appleScriptArguments: []),
    HandlerScriptCase(script: "ducko-block-contact.sh", arguments: ["block", scriptSpecialArgument], appleScriptArguments: ["-", "block", scriptSpecialArgument], invocations: ["pgrep", "osascript"]),
    HandlerScriptCase(script: "ducko-block-contact.sh", arguments: ["unblock", scriptSpecialArgument], appleScriptArguments: ["-", "unblock", scriptSpecialArgument], invocations: ["pgrep", "osascript"]),
    HandlerScriptCase(script: "ducko-blocked-contacts.sh", arguments: ["open"], appleScriptArguments: ["-", "open", ""], invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-blocked-contacts.sh", arguments: ["add", scriptSpecialArgument], appleScriptArguments: ["-", "add", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-blocked-contacts.sh", arguments: ["remove", scriptSpecialArgument], appleScriptArguments: ["-", "remove", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-channel-search.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument], response: "REPORT:0 results\n"),
    HandlerScriptCase(script: "ducko-chat-header.sh", arguments: ["history"], appleScriptArguments: ["-", "history-button"]),
    HandlerScriptCase(script: "ducko-chat-tabs.sh", arguments: ["close-all"], appleScriptArguments: ["-", "close-all", ""]),
    HandlerScriptCase(script: "ducko-chat-tabs.sh", arguments: ["select", scriptSpecialArgument], appleScriptArguments: ["-", "select", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-change-nickname.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-change-password.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument], invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "sleep", "osascript"]),
    HandlerScriptCase(script: "ducko-contact-info.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, "", "__none__", "", "", "", ""], invocations: ["osascript", "osascript"], earlierCallArguments: [["-", scriptSpecialArgument, ""]]),
    HandlerScriptCase(script: "ducko-contact-info.sh", arguments: [scriptSpecialArgument, "block"], appleScriptArguments: ["-", scriptSpecialArgument, "", "block", "contact-info-block", "", "", ""], invocations: ["pgrep", "osascript", "osascript"], earlierCallArguments: [["-", scriptSpecialArgument, ""]]),
    HandlerScriptCase(script: "ducko-contact-info.sh", arguments: [scriptSpecialArgument, "remove"], appleScriptArguments: ["-", scriptSpecialArgument, "", "remove", "contact-info-remove", "", "", ""], invocations: ["pgrep", "osascript", "osascript"], earlierCallArguments: [["-", scriptSpecialArgument, ""]]),
    HandlerScriptCase(script: "ducko-contact-info.sh", arguments: [scriptSpecialArgument, "share-status"], appleScriptArguments: ["-", scriptSpecialArgument, "", "share-status", "contact-info-share-status", "", "", ""], invocations: ["osascript", "osascript"], earlierCallArguments: [["-", scriptSpecialArgument, ""]]),
    HandlerScriptCase(script: "ducko-contact-info.sh", arguments: ["--account", scriptSpecialArgument, scriptSpecialArgument, "ask-to-see"], appleScriptArguments: ["-", scriptSpecialArgument, scriptSpecialArgument, "ask-to-see", "contact-info-ask-to-see", "", "", ""], invocations: ["osascript", "osascript"], earlierCallArguments: [["-", scriptSpecialArgument, scriptSpecialArgument]]),
    HandlerScriptCase(script: "ducko-contact-info.sh", arguments: [scriptSpecialArgument, "edit", scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, "", "edit", "contact-info-edit", scriptSpecialArgument, scriptSpecialArgument, scriptSpecialArgument], invocations: ["osascript", "osascript"], earlierCallArguments: [["-", scriptSpecialArgument, ""]]),
    HandlerScriptCase(script: "ducko-contact-info.sh", arguments: [scriptSpecialArgument, "edit", ""], appleScriptArguments: ["-", scriptSpecialArgument, "", "edit", "contact-info-edit", "", "", ""], invocations: ["osascript", "osascript"], earlierCallArguments: [["-", scriptSpecialArgument, ""]]),
    HandlerScriptCase(script: "ducko-move-to-group.sh", arguments: [scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, "group", scriptSpecialArgument, "", "false", ""], invocations: ["pgrep", "osascript"]),
    HandlerScriptCase(script: "ducko-move-to-group.sh", arguments: [scriptSpecialArgument, "--new", scriptSpecialArgument, "--from", scriptSpecialArgument, "--add", "--account", scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, "new", scriptSpecialArgument, scriptSpecialArgument, "true", scriptSpecialArgument], invocations: ["pgrep", "osascript"]),
    // The trimmed name is typed and expected, as the New Group window saves it.
    HandlerScriptCase(script: "ducko-move-to-group.sh", arguments: [scriptSpecialArgument, "--new", "  Close Friends  "], appleScriptArguments: ["-", scriptSpecialArgument, "new", "Close Friends", "", "false", ""], invocations: ["pgrep", "osascript"]),
    HandlerScriptCase(script: "ducko-move-to-group.sh", arguments: [scriptSpecialArgument, "--none"], appleScriptArguments: ["-", scriptSpecialArgument, "none", "", "", "false", ""], invocations: ["pgrep", "osascript"]),
    HandlerScriptCase(script: "ducko-contact-menu.sh", arguments: [scriptSpecialArgument, "history"], appleScriptArguments: ["-", scriptSpecialArgument, "history", "History"]),
    HandlerScriptCase(script: "ducko-contact-menu.sh", arguments: [scriptSpecialArgument, "remove"], appleScriptArguments: ["-", scriptSpecialArgument, "remove", "Remove Contact…"], invocations: ["pgrep", "osascript"]),
    HandlerScriptCase(script: "ducko-contact-search.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument], response: "REPORT:Matches: 0\n"),
    HandlerScriptCase(script: "ducko-destroy-room.sh", arguments: [scriptSpecialArgument], appleScriptArguments: [], invocations: ["ducko-room-settings.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-device-trust.sh", arguments: [scriptSpecialArgument, "trust"], appleScriptArguments: ["-", scriptSpecialArgument, "trust"]),
    HandlerScriptCase(script: "ducko-edit-account.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument], invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "sleep", "osascript"]),
    HandlerScriptCase(script: "ducko-edit-profile.sh", arguments: ["--fullname", scriptSpecialArgument, "--nickname", scriptSpecialArgument, "--email", scriptSpecialArgument, "--save"], appleScriptArguments: ["-", scriptSpecialArgument, scriptSpecialArgument, scriptSpecialArgument, "yes"], invocations: ["ducko-profile.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-encrypt.sh", arguments: ["fingerprints"], appleScriptArguments: ["-", "fingerprints"], response: "ok"),
    HandlerScriptCase(script: "ducko-focus-contacts.sh", arguments: [], appleScriptArguments: []),
    HandlerScriptCase(script: "ducko-history-search.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-import.sh", arguments: [], appleScriptArguments: [], response: "DONE:Import Complete"),
    HandlerScriptCase(script: "ducko-import-account.sh", arguments: ["fill", "1", scriptSpecialArgument], appleScriptArguments: ["-", "1", scriptSpecialArgument], vmPresent: true),
    HandlerScriptCase(script: "ducko-invite-user.sh", arguments: ["room@example.com", scriptSpecialArgument], appleScriptArguments: ["-", "room@example.com", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-join-room.sh", arguments: [scriptSpecialArgument, scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument.replacingOccurrences(of: " ", with: "-"), scriptSpecialArgument, "room-row-\(scriptSpecialArgument.replacingOccurrences(of: " ", with: "-"))@", "false", scriptSpecialArgument], response: "JOINED:room@example.com"),
    HandlerScriptCase(script: "ducko-join-room.sh", arguments: ["  My  Room  ", ""], appleScriptArguments: ["-", "My--Room", "", "room-row-My--Room@", "false", ""], response: "JOINED:my--room@muc.example.com"),
    HandlerScriptCase(script: "ducko-join-room.sh", arguments: ["  room@muc.example.com "], appleScriptArguments: ["-", "room@muc.example.com", "", "room-row-room@muc.example.com", "true", ""], response: "JOINED:room@muc.example.com"),
    HandlerScriptCase(script: "ducko-join-room.sh", arguments: ["Room@muc.example.com"], appleScriptArguments: ["-", "Room@muc.example.com", "", "room-row-Room@muc.example.com", "true", ""], response: "JOINED:Room@muc.example.com"),
    HandlerScriptCase(script: "ducko-leave-room.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-login.sh", arguments: [scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-message-list.sh", arguments: ["jump"], appleScriptArguments: ["-", "jump-to-newest"]),
    HandlerScriptCase(
        script: "ducko-move-account.sh", arguments: [scriptSpecialArgument, "down"], appleScriptArguments: ["-", scriptSpecialArgument, "1"],
        response: "LIST:alice@example.com\n", invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "sleep", "osascript"]
    ),
    HandlerScriptCase(
        script: "ducko-move-account.sh", arguments: [scriptSpecialArgument, "up"], appleScriptArguments: ["-", scriptSpecialArgument, "-1"],
        response: "LIST:alice@example.com\n", invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "sleep", "osascript"]
    ),
    HandlerScriptCase(script: "ducko-new-chat.sh", arguments: [scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-omemo-reset.sh", arguments: ["all"], appleScriptArguments: ["-", "all", ""]),
    HandlerScriptCase(script: "ducko-omemo-reset.sh", arguments: ["device", scriptSpecialArgument], appleScriptArguments: ["-", "device", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-open-encrypted-file.sh", arguments: [], appleScriptArguments: ["-", "encrypted-file-open-button"]),
    HandlerScriptCase(script: "ducko-register.sh", arguments: [scriptSpecialArgument, scriptSpecialArgument, scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, scriptSpecialArgument, scriptSpecialArgument, scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-register-fields.sh", arguments: ["fill", "nick", scriptSpecialArgument], appleScriptArguments: ["-", "fill", "nick", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-remove-contact.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-"], invocations: ["pgrep", "osascript", "osascript"], earlierCallArguments: [["-", scriptSpecialArgument]]),
    HandlerScriptCase(script: "ducko-remove-bookmark.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, ""], invocations: ["ducko-bookmarks.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-remove-bookmark.sh", arguments: [scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, scriptSpecialArgument], invocations: ["ducko-bookmarks.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-preferences.sh", arguments: [], appleScriptArguments: []),
    HandlerScriptCase(script: "ducko-preferences-tab.sh", arguments: ["Accounts"], appleScriptArguments: ["-", "Accounts"]),
    HandlerScriptCase(script: "ducko-profile.sh", arguments: [], appleScriptArguments: ["-", ""]),
    HandlerScriptCase(script: "ducko-profile.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-room-banner-rejoin.sh", arguments: [], appleScriptArguments: [], response: "Join Room sheet open, nickname: alice, room fixed: yes, room list: no"),
    HandlerScriptCase(script: "ducko-room-settings.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-room-settings-tab.sh", arguments: ["Members"], appleScriptArguments: ["-", "Members"]),
    HandlerScriptCase(script: "ducko-room-topic.sh", arguments: [scriptSpecialLine], appleScriptArguments: ["-", scriptSpecialLine, scriptSpecialLine]),
    HandlerScriptCase(script: "ducko-room-topic.sh", arguments: [], appleScriptArguments: ["-"], response: "TOPIC:No topic set"),
    HandlerScriptCase(script: "ducko-room-topic.sh", arguments: [" \t topic  "], appleScriptArguments: ["-", " \t topic  ", "topic"]),
    HandlerScriptCase(script: "ducko-room-topic.sh", arguments: ["  "], appleScriptArguments: ["-", "  ", "No topic set"]),
    HandlerScriptCase(script: "ducko-search.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument], response: "MATCHES:0"),
    HandlerScriptCase(script: "ducko-select-mode.sh", arguments: ["Register"], appleScriptArguments: ["-", "Register"]),
    HandlerScriptCase(script: "ducko-send.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-send-unencrypted.sh", arguments: [], appleScriptArguments: []),
    HandlerScriptCase(script: "ducko-sign-in-security.sh", arguments: ["dont-allow"], appleScriptArguments: ["-", "dont-allow"]),
    HandlerScriptCase(script: "ducko-sign-in-security.sh", arguments: ["allow"], appleScriptArguments: ["-", "allow"], invocations: ["pgrep", "osascript"]),
    HandlerScriptCase(script: "ducko-status.sh", arguments: ["away", scriptSpecialArgument], appleScriptArguments: ["-", "Away", scriptSpecialArgument, scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-status.sh", arguments: ["dnd", "  busy \n"], appleScriptArguments: ["-", "Do Not Disturb", "  busy \n", "busy"]),
    HandlerScriptCase(script: "ducko-status.sh", arguments: ["xa", "   "], appleScriptArguments: ["-", "Extended Away", "   ", "Extended Away"]),
    HandlerScriptCase(script: "ducko-status.sh", arguments: ["offline", "gone"], appleScriptArguments: ["-", "Offline", "gone", "Offline"]),
    HandlerScriptCase(script: "ducko-sort.sh", arguments: ["byStatus"], appleScriptArguments: ["-", "byStatus"]),
    HandlerScriptCase(script: "ducko-toggle-preference.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-reply.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-connection-info.sh", arguments: [], appleScriptArguments: [], invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "osascript"])
]
