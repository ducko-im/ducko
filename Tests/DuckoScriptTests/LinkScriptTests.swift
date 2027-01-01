import Foundation
import Testing

/// Hermetic coverage for `ducko-open-link.sh` and `ducko-link-handler.sh`: what they hand to `open` and to the Swift
/// helper, and where the second may run. Like `ScriptValidationTests`, they open no link and run no app.
struct LinkScriptTests {
    private static let link = "xmpp:room@example.com?join;password=a%20b"

    @Test(arguments: zip([nil, "custom"] as [String?], ["uitest", "custom"]))
    func `ducko-open-link launches the copy with the link, its profile and no saved windows`(_ profile: String?, _ expected: String) throws {
        let run = try openLink([Self.link], profile: profile)
        #expect(run.result.exitCode == 0, "Script failed: \(run.result.stderr)")
        #expect(run.opened == ["-a", run.copy, "--env", "DUCKO_PROFILE=\(expected)", Self.link, "--args", "-ApplePersistenceIgnoreState", "YES"])
        #expect(run.result.stdout.contains("under the profile \(expected)"))
    }

    @Test func `ducko-open-link leaves the saved windows to macOS when asked`() throws {
        let run = try openLink(["--restore-windows", Self.link])
        #expect(run.result.exitCode == 0, "Script failed: \(run.result.stderr)")
        #expect(run.opened == ["-a", run.copy, "--env", "DUCKO_PROFILE=uitest", Self.link])
    }

    @Test func `ducko-open-link hands the link to a running copy, but refuses to restore its windows`() throws {
        let handed = try openLink([Self.link], running: true)
        #expect(handed.result.exitCode == 0, "Script failed: \(handed.result.stderr)")
        #expect(handed.result.stdout == "Link handed to the running DuckoUITest\n")
        #expect(handed.opened.contains(Self.link))

        let refused = try openLink(["--restore-windows", Self.link], running: true)
        #expect(refused.result.exitCode == 1)
        #expect(refused.result.stderr.contains("ducko-stop.sh"))
        #expect(refused.opened.isEmpty)
    }

    @Test(arguments: [[], ["https://example.com"], ["--restore-windows"], [link, "extra"]])
    func `ducko-open-link rejects anything but one xmpp link`(_ arguments: [String]) throws {
        let run = try openLink(arguments)
        #expect(run.result.exitCode == 1)
        #expect(run.result.stderr.contains("Usage:"))
        #expect(run.opened.isEmpty)
    }

    @Test(arguments: [[], ["use"], ["stage-other"], ["clean"]])
    func `ducko-link-handler refuses to run outside the VM even with the host opt-in`(_ arguments: [String]) throws {
        let captured = try ScriptRunner.capture("ducko-link-handler.sh", arguments: arguments)
        #expect(captured.result.exitCode == 1)
        #expect(captured.result.stderr.contains("vm.sh ui"))
        #expect(captured.invocations.isEmpty)
    }

    @Test(arguments: [["other"], ["use", "extra"], ["clean", "extra"]])
    func `ducko-link-handler rejects an unknown action or a stray argument`(_ arguments: [String]) throws {
        let captured = try ScriptRunner.capture("ducko-link-handler.sh", arguments: arguments, vmPresent: true)
        #expect(captured.result.exitCode == 1)
        #expect(captured.result.stderr.contains("Usage:"))
        #expect(captured.invocations.isEmpty)
    }

    @Test(arguments: ["stage-other", "clean"])
    func `ducko-link-handler leaves the stand-in app to its Swift helper`(_ action: String) throws {
        let captured = try ScriptRunner.capture("ducko-link-handler.sh", arguments: [action], vmPresent: true)
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.invocations == ["swift"])
        let helper = try URL(fileURLWithPath: #require(captured.swiftArguments.first))
        #expect(helper.lastPathComponent == "ducko-link-handler.swift")
        #expect(FileManager.default.fileExists(atPath: ScriptRunner.scriptsDirectory.appendingPathComponent(helper.lastPathComponent).path))
        #expect(captured.swiftArguments.dropFirst().first == action)
        #expect(captured.swiftArguments.last?.hasSuffix("/.build/ducko-ui") == true)
    }

    @Test func `ducko-link-handler prints the row, or fails with the reason`() throws {
        let row = "Default XMPP app: Other App"
        let shown = try ScriptRunner.capture("ducko-link-handler.sh", arguments: [], response: "REPORT:\(row)", vmPresent: true)
        #expect(shown.result.exitCode == 0, "Script failed: \(shown.result.stderr)")
        #expect(shown.result.stdout == "\(row)\n")

        let failed = try ScriptRunner.capture("ducko-link-handler.sh", arguments: ["use"], response: "ERROR: no Default XMPP app row", vmPresent: true)
        #expect(failed.result.exitCode == 1)
        #expect(failed.result.stdout.isEmpty)
        #expect(failed.result.stderr.contains("no Default XMPP app row"))
    }

    @Test(arguments: [("DuckoUITest", 0), ("Other App", 1)] as [(String, Int32)])
    func `ducko-link-handler use succeeds only while the row shows the copy`(_ app: String, _ exitCode: Int32) throws {
        let row = "Default XMPP app: \(app)"
        let used = try ScriptRunner.capture("ducko-link-handler.sh", arguments: ["use"], response: "REPORT:\(row)", vmPresent: true)
        #expect(used.result.exitCode == exitCode)
        #expect(used.result.stdout == (exitCode == 0 ? "\(row)\n" : ""))
        #expect(used.result.stderr.contains(app) == (exitCode != 0))
    }

    /// Runs `ducko-open-link.sh` in a stand-in checkout that holds a copy, with an `open` that only records its arguments.
    private func openLink(_ arguments: [String], profile: String? = nil, running: Bool = false) throws -> OpenLinkRun {
        try ScriptRunner.withCheckout(skill: "ducko-ui", scripts: ["ducko-helpers.sh", "ducko-open-link.sh"]) { checkout in
            let copy = "\(checkout.resolved)/.build/ducko-ui/DuckoUITest.app"
            try FileManager.default.createDirectory(atPath: copy, withIntermediateDirectories: true)
            try ScriptRunner.writeExecutable("#!/bin/bash\necho 77\n", to: URL(fileURLWithPath: checkout.script("ducko-window-id.sh")))
            let log = URL(fileURLWithPath: "\(checkout.resolved)/open.log")
            let stubs = [
                "open": "#!/bin/bash\nprintf '%s\\0' \"$@\" > \"$OPEN_LOG\"\n",
                "pgrep": running ? "#!/bin/bash\necho 4242\n" : "#!/bin/bash\nexit 1\n"
            ]
            return try ScriptRunner.withStubs(stubs) { folder in
                var environment = ScriptRunner.hostEnvironment
                environment["PATH"] = "\(folder.path):\(environment["PATH"] ?? "/usr/bin:/bin")"
                environment["OPEN_LOG"] = log.path
                environment["DUCKO_PROFILE"] = profile
                let result = try ScriptRunner.bash([checkout.script("ducko-open-link.sh")] + arguments, environment: environment)
                let recorded = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
                return OpenLinkRun(result: result, opened: recorded.split(separator: "\0").map(String.init), copy: copy)
            }
        }
    }
}

/// A run of `ducko-open-link.sh` with the arguments its `open` got, none when it opened nothing, and the copy's path.
private struct OpenLinkRun {
    let result: ScriptResult
    let opened: [String]
    let copy: String
}
