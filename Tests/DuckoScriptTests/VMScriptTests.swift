import Foundation
import Testing

/// Hermetic coverage for the guards in `Skills/lume-vm/scripts/vm.sh`, run
/// from a stand-in checkout against a `lume` that records the guest commands
/// instead of reaching a VM.
struct VMScriptTests {
    @Test(arguments: [true, false])
    func `start calls a VM that already runs ready only when it was started from this checkout`(servesThisCheckout: Bool) throws {
        let run = try runVM(["start"], servesThisCheckout: servesThisCheckout)
        #expect(run.result.exitCode == (servesThisCheckout ? 0 : 1))
        #expect(run.result.stdout.contains("ready") == servesThisCheckout)
        #expect(run.result.stderr.contains("the VM is serving /elsewhere") == !servesThisCheckout)
        // Muting it would change another session's guest.
        #expect(run.guestCommands.contains { $0.contains("osascript") } == servesThisCheckout)
    }

    @Test func `sync refuses a VM started from another checkout`() throws {
        let run = try runVM(["sync"], servesThisCheckout: false)
        #expect(run.result.exitCode == 1)
        #expect(run.result.stderr.contains("the VM is serving /elsewhere"))
        #expect(!run.guestCommands.contains { $0.contains("rsync") })
    }

    @Test func `sync tells a VM that does not answer from one started from another checkout`() throws {
        let run = try runVM(["sync"], servesThisCheckout: true, answers: false)
        #expect(run.result.exitCode == 1)
        #expect(run.result.stderr.contains("the VM did not answer over SSH"))
        #expect(!run.result.stderr.contains("serving"))
        #expect(!run.guestCommands.contains { $0.contains("rsync") })
    }

    @Test func `sync copies the tree without the credentials file and keeps the build folders`() throws {
        let run = try runVM(["sync"], servesThisCheckout: true)
        #expect(run.result.exitCode == 0, "sync failed: \(run.result.stderr)")
        // The copy reaches the guest quoted twice over, once for each shell it passes through.
        let copy = try #require(run.guestCommands.first { $0.contains("rsync") })
            .replacingOccurrences(of: "'\\''", with: "").replacingOccurrences(of: "'", with: "")
        #expect(copy.contains("rsync -an") && copy.contains("rsync -a --delete"))
        #expect(copy.contains("--exclude /IntegrationTests/.env.test"))
        #expect(copy.contains("rm -f /Users/lume/work/ducko/IntegrationTests/.env.test"))
        #expect(!copy.contains("--delete-excluded"))
    }

    @Test(arguments: [["sync"], ["ui", "ducko-launch.sh"], ["itest"], ["tlstest"], ["fixture", "reset"]])
    func `a subcommand that changes the guest copies and resets only under the run lock`(_ arguments: [String]) throws {
        let run = try runVM(arguments, servesThisCheckout: true)
        #expect(run.result.exitCode == 0, "\(arguments) failed: \(run.result.stderr)")
        let subcommand = arguments == ["fixture", "reset"] ? "fixture-reset" : arguments[0]
        let changing = run.guestCommands.filter { $0.contains("rsync") || $0.contains("fixture-guest.sh") }
        #expect(!changing.isEmpty)
        for command in changing {
            #expect(command.contains("vm-locked.sh \(subcommand) "), "unlocked: \(command)")
            // The copy runs first, inside the same locked command.
            let copy = try #require(command.range(of: "rsync -a --delete"))
            if let fixture = command.range(of: "fixture-guest.sh") {
                #expect(copy.lowerBound < fixture.lowerBound)
            }
        }
    }

    @Test(arguments: [[], ["--skip", "Foo"], ["--filter", "Foo"], ["--filter=Foo"]])
    func `itest passes the caller's arguments through without a default filter`(_ arguments: [String]) throws {
        let run = try runVM(["itest"] + arguments, servesThisCheckout: true)
        #expect(run.result.exitCode == 0, "itest failed: \(run.result.stderr)")
        let test = try #require(run.guestCommands.last { $0.contains("fixture-guest.sh") })
        #expect(test.contains(" itest "))
        #expect(!test.contains("UILayer"))
        for argument in arguments {
            #expect(test.contains(argument))
        }
    }

    @Test(arguments: [
        (["fixture", "reset"], "prosody"),
        (["fixture", "reset", "--server", "openfire"], "openfire"),
        (["fixture", "reset", "--server=all"], "all")
    ])
    func `fixture reset hands the selected servers to the guest's reset`(_ arguments: [String], server: String) throws {
        let run = try runVM(arguments, servesThisCheckout: true)
        #expect(run.result.exitCode == 0, "\(arguments) failed: \(run.result.stderr)")
        // The command reaches the guest quoted twice over, once for each shell it passes through.
        let reset = try #require(run.guestCommands.last { $0.contains("fixture-guest.sh") })
            .replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "'", with: "")
        #expect(reset.hasSuffix("fixture-guest.sh reset /Users/lume/work/ducko/Skills/lume-vm/fixture \(server)"))
    }

    @Test(arguments: [["fixture", "reset", "--server", "ejabberd"], ["fixture", "reset", "--server"], ["fixture", "reset", "openfire"]])
    func `fixture reset refuses an unknown server selection`(_ arguments: [String]) throws {
        let run = try runVM(arguments, servesThisCheckout: true)
        #expect(run.result.exitCode == 2)
        #expect(!run.guestCommands.contains { $0.contains("fixture-guest.sh") })
    }

    /// Provisioning copies Peekaboo and Xcode from the host, so it is read rather than run.
    @Test func `provisioning builds the test servers under the run lock`() throws {
        let script = try String(contentsOf: ScriptRunner.skillsDirectory.appendingPathComponent("lume-vm/scripts/vm.sh"), encoding: .utf8)
        let fixtureLines = script.split(separator: "\n").filter { $0.contains("fixture-guest.sh provision") }
        #expect(!fixtureLines.isEmpty)
        for line in fixtureLines {
            // `locked gui provision` runs the command as `vm-locked.sh provision`.
            #expect(line.contains("locked gui provision "), "unlocked: \(line)")
        }
    }

    /// swift test matches `--skip` against each test's ID as a Swift regular expression, which this test uses too.
    /// itest finds the proxy-only test in the main pass's xUnit report by its name.
    @Test func `the proxy-only pass skips every test function but the proxy-only transfer, and no suite`() throws {
        let name = try Regex(fixtureGuestDefinition("PROXY_(TEST|ONLY)", printing: "$PROXY_TEST"))
        let skip = try Regex(fixtureGuestDefinition("PROXY_(TEST|ONLY)", printing: "$PROXY_ONLY"))
        let tests = try String(
            contentsOf: ScriptRunner.skillsDirectory.deletingLastPathComponent()
                .appendingPathComponent("IntegrationTests/Tests/DuckoIntegrationTests/Protocol/FileTransferTests.swift"),
            encoding: .utf8
        )
        let suite = "DuckoIntegrationTests.DuckoIntegrationTests/ProtocolLayer/FileTransferTests"
        let names = tests.matches(of: /func `([^`]+)`\(/).map { String($0.output.1) }
        let kept = names.filter { !"\(suite)/`\($0)`()/FileTransferTests.swift:10:5".contains(skip) }
        // A parameterized test's ID carries its argument labels.
        let parameterized = "\(suite)/`Chat state reaches the peer`(chatState:)/FileTransferTests.swift:42:9"

        #expect(names.count > 1)
        #expect(kept == ["Jingle transfer completes over the server's proxy"])
        #expect(names.filter { $0.contains(name) } == kept)
        #expect(parameterized.contains(skip))
        for id in ["DuckoIntegrationTests", "DuckoIntegrationTests.DuckoIntegrationTests/ProtocolLayer", suite] {
            #expect(!id.contains(skip))
        }
    }

    @Test func `the Openfire passes skip every test function outside the Protocol and CLI layers, and no suite`() throws {
        let skip = try Regex(fixtureGuestDefinition("OPENFIRE_ONLY", printing: "$OPENFIRE_ONLY"))
        let root = "DuckoIntegrationTests.DuckoIntegrationTests"
        let kept = [
            "\(root)/ProtocolLayer/BookmarksTests/`Bookmark add and remove round-trips via PEP`()/BookmarksTests.swift:10:9",
            "\(root)/CLILayer/CLIAccountTests/`account list`()/CLIAccountTests.swift:12:9",
            // A parameterized test's ID carries its argument labels.
            "\(root)/ProtocolLayer/ChatTests/`Chat state reaches the peer`(chatState:)/ChatTests.swift:42:9"
        ]
        let skipped = [
            "\(root)/UILayer/UIChatTests/`Sends a message`()/UIChatTests.swift:20:9",
            "DuckoIntegrationTests.RosterReopenedCacheTests/`A reopened roster keeps its cache`()/RosterReopenedCacheTests.swift:8:5",
            "DuckoIntegrationTests.AXTraversalTests/`Traversal stops at the depth limit`()/AXTraversalTests.swift:15:5"
        ]
        let suites = ["DuckoIntegrationTests", root, "\(root)/UILayer", "\(root)/UILayer/UIChatTests", "DuckoIntegrationTests.RosterReopenedCacheTests"]

        for id in kept {
            #expect(!id.contains(skip), "skipped: \(id)")
        }
        for id in skipped {
            #expect(id.contains(skip), "kept: \(id)")
        }
        for id in suites {
            #expect(!id.contains(skip), "skips the suite \(id)")
        }
    }

    @Test(arguments: [("1 2", "1"), ("0 2", "2"), ("0 0", "0")])
    func `itest keeps the first failing unit's status`(_ statuses: String, first: String) throws {
        let result = try fixtureGuestDefinition("first_failure", printing: "$(first_failure \(statuses))")
        #expect(result == first)
    }

    /// One call of itest's `integration_passes`: the report suffix and the caller's arguments, and what each
    /// `swift test` pass gets after `--package-path IntegrationTests`. `F/` stands for the fixture folder and `PO` for
    /// the proxy-only skip pattern.
    struct PassesCase: Sendable, CustomTestStringConvertible {
        let label: String
        let suffix: String
        let arguments: [String]
        let main: [String]
        let proxy: [String]

        var testDescription: String {
            label
        }
    }

    nonisolated static let passesCases = [
        PassesCase(
            label: "default report", suffix: "", arguments: ["--filter", "X"],
            main: ["--xunit-output=F/logs/itest-selection.xml", "--filter", "X"], proxy: ["--skip", "PO", "--filter", "X"]
        ),
        PassesCase(
            label: "suffixed reports before a trailing --", suffix: "openfire", arguments: ["--xunit-output", "F/r.xml", "--filter", "X", "--"],
            main: ["--xunit-output=F/r-openfire.xml", "--filter", "X", "--"],
            proxy: ["--skip", "PO", "--xunit-output=F/r-openfire-proxy.xml", "--filter", "X", "--"]
        ),
        PassesCase(
            label: "a report option after --", suffix: "", arguments: ["--", "--xunit-output=F/kept.xml"],
            main: ["--xunit-output=F/logs/itest-selection.xml", "--", "--xunit-output=F/kept.xml"],
            proxy: ["--skip", "PO", "--", "--xunit-output=F/kept.xml"]
        ),
        PassesCase(
            label: "an empty report option", suffix: "", arguments: ["--xunit-output=", "--xunit-output=F/r.xml"],
            main: ["--xunit-output=", "--xunit-output=F/r.xml"], proxy: ["--skip", "PO", "--xunit-output=", "--xunit-output=F/r-proxy.xml"]
        )
    ]

    /// swift test reads a `--` and a repeated or empty --xunit-output by position, so each pass keeps the caller's order
    /// with only its report option rewritten, and never reads an option after the `--`.
    @Test(arguments: passesCases)
    func `itest's passes keep the caller's argument order and give each pass its own report`(_ testCase: PassesCase) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("itest-passes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let kept = folder.appendingPathComponent("kept.xml")
        try Data().write(to: kept)
        let script = ScriptRunner.skillsDirectory.appendingPathComponent("lume-vm/scripts/fixture-guest.sh").path
        // Each stubbed `swift test` call writes its arguments one per line and an end marker, and leaves no report, so
        // the proxy pass always runs.
        let driver = #"""
        set -eu
        eval "$(grep -E '^PROXY_(TEST|ONLY)=|^(pass_report|first_failure)\(\) ' "$1")"
        eval "$(sed -n '/^integration_passes() {/,/^}/p' "$1")"
        F=$2 suffix=$3
        shift 3
        step() { :; }
        swift() { print -rl -- "$@" --end-- >>$F/calls; }
        integration_passes "$suffix" "$@"
        """#
        let proxyOnly = try fixtureGuestDefinition("PROXY_(TEST|ONLY)", printing: "$PROXY_ONLY")
        func resolved(_ arguments: [String]) -> [String] {
            arguments.map { $0 == "PO" ? proxyOnly : $0.replacingOccurrences(of: "F/", with: folder.path + "/") }
        }
        let result = try ScriptRunner.zsh(["-c", driver, "zsh", script, folder.path, testCase.suffix] + resolved(testCase.arguments))
        try #require(result.exitCode == 0, "\(result.stderr)")
        let calls = try String(contentsOf: folder.appendingPathComponent("calls"), encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            .split(separator: "--end--").map(Array.init)
        func expected(_ arguments: [String]) -> [String] {
            ["test", "--package-path", "IntegrationTests"] + resolved(arguments)
        }
        #expect(calls.prefix(2).map(Array.init) == [expected(testCase.main), expected(testCase.proxy)])
        #expect(FileManager.default.fileExists(atPath: kept.path))
    }

    @Test func `the zsh runner keeps startup files from changing the stub PATH`() throws {
        // zsh reads `$ZDOTDIR/.zshenv` on every start unless told not to.
        let result = try ScriptRunner.withStubs([".zshenv": "PATH=/startup-file:$PATH\n"]) { startup in
            try ScriptRunner.zsh(["-c", "print -r -- $PATH"], environment: ["ZDOTDIR": startup.path, "PATH": "/stubs"])
        }
        #expect(result.stdout == "/stubs\n")
    }

    @Test func `a changed helper source runs under a new binary name`() throws {
        let swiftc = """
        #!/bin/zsh -f
        while (( $# )); do [[ $1 == -o ]] && { : > $2; chmod +x $2; }; shift; done
        """
        let commands = try ScriptRunner.withCheckout(skill: "lume-vm", scripts: ["vm.sh", "axbuttons.swift"]) { checkout in
            let log = checkout.root.appendingPathComponent("guest.log")
            try ScriptRunner.withStubs(["lume": lumeStub, "swiftc": swiftc]) { stubs in
                let environment = ["PATH": "\(stubs.path):/usr/bin:/bin", "LUME_LOG": log.path, "LUME_CHECKOUT": checkout.resolved]
                let first = try ScriptRunner.zsh([checkout.script("vm.sh"), "ax", "list"], environment: environment)
                #expect(first.exitCode == 0, "ax failed: \(first.stderr)")
                let source = try FileHandle(forWritingTo: URL(fileURLWithPath: checkout.script("axbuttons.swift")))
                try source.seekToEnd()
                try source.write(contentsOf: Data("// changed\n".utf8))
                try source.close()
                let second = try ScriptRunner.zsh([checkout.script("vm.sh"), "ax", "list"], environment: environment)
                #expect(second.exitCode == 0, "ax failed: \(second.stderr)")
            }
            return try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        }
        try #require(commands.count == 2)
        #expect(commands[0] != commands[1])
    }

    /// Evaluates the one-line definitions in `fixture-guest.sh` whose name matches the regular expression `name`,
    /// variables or functions, without running the script, and returns what `expression` prints.
    private func fixtureGuestDefinition(_ name: String, printing expression: String) throws -> String {
        let script = ScriptRunner.skillsDirectory.appendingPathComponent("lume-vm/scripts/fixture-guest.sh").path
        let result = try ScriptRunner.zsh(["-c", #"eval "$(grep -E "^$2(=|\(\) )" "$1")"; print -r -- "# + expression, "zsh", script, name])
        try #require(result.exitCode == 0 && result.stdout.hasSuffix("\n"), "\(result.stderr)")
        return String(result.stdout.dropLast())
    }

    /// Runs a copy of `vm.sh` placed in a stand-in checkout, so the paths it
    /// derives from its own location stay inside the temporary folder.
    private func runVM(
        _ arguments: [String], servesThisCheckout: Bool, answers: Bool = true
    ) throws -> (result: ScriptResult, guestCommands: [String]) {
        try ScriptRunner.withCheckout(skill: "lume-vm", scripts: ["vm.sh"]) { checkout in
            let log = checkout.root.appendingPathComponent("guest.log")
            let result = try ScriptRunner.withStubs(["lume": lumeStub]) { stubs in
                try ScriptRunner.zsh(
                    [checkout.script("vm.sh")] + arguments,
                    environment: [
                        "PATH": "\(stubs.path):/usr/bin:/bin",
                        "LUME_LOG": log.path,
                        "LUME_CHECKOUT": servesThisCheckout ? checkout.resolved : "/elsewhere",
                        "LUME_SSH_STATUS": answers ? "0" : "1"
                    ]
                )
            }
            let commands = (try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
            return (result, commands)
        }
    }
}

/// `ssh <vm> --storage <storage> -t <timeout> <command>` puts the guest command seventh.
private let lumeStub = """
#!/bin/zsh -f
case $1 in
ls) print "ducko macOS running" ;;
ssh)
    print -r -- "$7" >> "$LUME_LOG"
    (( LUME_SSH_STATUS == 0 )) || { print "Error: SSH is not available on VM 'ducko'"; exit $LUME_SSH_STATUS }
    [[ $7 == cat*vm-checkout* ]] && print -r -- "$LUME_CHECKOUT"
    ;;
esac
exit 0
"""
