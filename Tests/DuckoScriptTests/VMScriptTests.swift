import Foundation
import Testing

/// Hermetic coverage for the guards in `Skills/lume-vm/scripts/vm.sh`, run
/// from a stand-in checkout against a `lume` that records the guest commands
/// instead of reaching a VM.
struct VMScriptTests {
    @Test func `sync refuses a VM started from another checkout`() throws {
        let run = try runVM(["sync"], servesThisCheckout: false)
        #expect(run.result.exitCode == 1)
        #expect(run.result.stderr.contains("the VM is serving /elsewhere"))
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
        let script = ScriptRunner.skillsDirectory.appendingPathComponent("lume-vm/scripts/fixture-guest.sh").path
        let zsh = Process()
        zsh.executableURL = URL(fileURLWithPath: "/bin/zsh")
        zsh.arguments = ["-f", "-c", #"eval "$(grep -E '^PROXY_(TEST|ONLY)=' "$1")"; print -r -- $PROXY_TEST; print -r -- $PROXY_ONLY"#, "zsh", script]
        let output = Pipe()
        zsh.standardOutput = output
        try zsh.run()
        zsh.waitUntilExit()
        let lines = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n")
        try #require(zsh.terminationStatus == 0 && lines.count == 2)
        let name = try Regex(String(lines[0]))
        let skip = try Regex(String(lines[1]))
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

    /// Runs a copy of `vm.sh` placed in a stand-in checkout, so the paths it
    /// derives from its own location stay inside the temporary folder.
    private func runVM(_ arguments: [String], servesThisCheckout: Bool) throws -> (result: ScriptResult, guestCommands: [String]) {
        try ScriptRunner.withCheckout(skill: "lume-vm", scripts: ["vm.sh"]) { checkout in
            let log = checkout.root.appendingPathComponent("guest.log")
            let result = try ScriptRunner.withStubs(["lume": lumeStub]) { stubs in
                try ScriptRunner.zsh(
                    [checkout.script("vm.sh")] + arguments,
                    environment: [
                        "PATH": "\(stubs.path):/usr/bin:/bin",
                        "LUME_LOG": log.path,
                        "LUME_CHECKOUT": servesThisCheckout ? checkout.resolved : "/elsewhere"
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
    [[ $7 == cat*vm-checkout* ]] && print -r -- "$LUME_CHECKOUT"
    ;;
esac
exit 0
"""
