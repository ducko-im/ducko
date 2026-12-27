import Foundation
import Testing

/// Drives the relay checks of `Skills/lume-vm/scripts/fixture-guest.sh` with stand-ins for the servers and for coturn's
/// test client.
struct FixtureRelayTests {
    /// What the servers and the relay answer, and what the check says about it. `expected` is nil when it passes.
    struct CheckCase: Sendable, CustomTestStringConvertible {
        let testDescription: String
        var prosody = "turn udp 192.0.2.7 3478 1798 cGFzcw==\nstun udp 192.0.2.7 3478"
        var ejabberd = ""
        var relayStatus = 0
        var expected: String?
    }

    nonisolated static let checkCases = [
        CheckCase(testDescription: "everything in place"),
        CheckCase(
            testDescription: "an address from before the last boot", prosody: "turn udp 192.0.2.6 3478 1798 cGFzcw==\nstun udp 192.0.2.6 3478",
            expected: "ducko.test offers 'turn udp 192.0.2.6 3478,stun udp 192.0.2.6 3478', not stun and turn over udp at 192.0.2.7 3478"
        ),
        CheckCase(testDescription: "no services", prosody: "", expected: "ducko.test offers '', not stun and turn over udp at 192.0.2.7 3478"),
        CheckCase(testDescription: "another secret", relayStatus: 255, expected: "coturn relays nothing with the credentials Prosody gives: Cannot complete Allocation"),
        CheckCase(
            testDescription: "a server that should have none", ejabberd: "stun udp 192.0.2.7 3478",
            expected: "ejabberd.ducko.test offers STUN or TURN services, but has to stand for a server without any"
        )
    ]

    @Test(arguments: checkCases)
    func `a reset passes only when the relay works and every server offers what it should`(_ testCase: CheckCase) throws {
        try withFixtureFolder { folder in
            let client = folder.appendingPathComponent("coturn/bin/turnutils_uclient")
            try ScriptRunner.writeExecutable("""
            #!/bin/zsh -f
            print -r -- "$*" >$0.arguments
            (( \(testCase.relayStatus) )) && print "Cannot complete Allocation" || print "Total lost packets 0 (0.000000%)"
            exit \(testCase.relayStatus)
            """, to: client)

            let result = try run("check_relay", in: folder, stubs: #"""
            relay_address() { print 192.0.2.7; }
            services() { [[ $1 == *@ejabberd.ducko.test ]] && print -rn -- "$EJABBERD" || print -r -- "$PROSODY"; }
            """#, environment: ["PROSODY": testCase.prosody, "EJABBERD": testCase.ejabberd])

            #expect(result.stderr == testCase.expected.map { "fixture: \($0)\n" } ?? "")
            #expect(result.exitCode == (testCase.expected == nil ? 0 : 1))
            if testCase.expected == nil {
                let arguments = try String(contentsOf: client.appendingPathExtension("arguments"), encoding: .utf8)
                #expect(arguments == "-y -n 1 -u 1798 -w cGFzcw== 192.0.2.7\n")
            }
        }
    }

    @Test func `a reset on a VM without the pinned coturn says to provision it`() throws {
        try withFixtureFolder { folder in
            let result = try run("require_coturn", in: folder, stubs: "")
            #expect(result.exitCode == 1)
            #expect(result.stderr.contains("run vm.sh provision"))
        }
    }

    /// A folder that holds the fixture's settings as a deploy leaves them.
    private func withFixtureFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fixture-relay-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("coturn/bin"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: ScriptRunner.skillsDirectory.appendingPathComponent("lume-vm/fixture"), to: folder.appendingPathComponent("etc")
        )
        try body(folder)
    }

    /// Runs one function of the script, with the script's own helpers and `stubs` in place of those that need the VM.
    private func run(_ function: String, in folder: URL, stubs: String, environment: [String: String] = [:]) throws -> ScriptResult {
        let script = ScriptRunner.skillsDirectory.appendingPathComponent("lume-vm/scripts/fixture-guest.sh").path
        let driver = #"""
        set -eu
        eval "$(grep -E '^(fail|coturn_marker|COTURN_LABEL)(\(\) |=)' "$1")"
        eval "$(sed -n "/^$3() {/,/^}/p" "$1")"
        F=$2
        """# + "\n\(stubs)\n\(function)"
        return try ScriptRunner.zsh(["-c", driver, "zsh", script, folder.path, function], environment: environment)
    }
}
