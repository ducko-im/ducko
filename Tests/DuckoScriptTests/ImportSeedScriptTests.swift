import Foundation
import Testing

/// Hermetic coverage for `ducko-import-account.sh` and its Swift seed helper: where they may run, which profiles they
/// accept, and how they hand the work to the helper. Like `ScriptValidationTests`, they run no app.
struct ImportSeedScriptTests {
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

    @Test(arguments: [["--window", "menu", "seed", "alice@example.com"], ["--window"], ["history", "maybe"], ["untick"], ["list", "extra"]])
    func `ducko-import-account rejects a window for seeding, an unknown switch state or a missing account`(_ arguments: [String]) throws {
        let captured = try ScriptRunner.capture(
            "ducko-import-account.sh", arguments: arguments, vmPresent: true, environment: ["DUCKO_PROFILE": "import-smoke"]
        )
        #expect(captured.result.exitCode == 1)
        #expect(captured.result.stderr.contains("Usage:"))
        #expect(captured.invocations.isEmpty)
    }

    @Test func `ducko-import-account lists the switches the window shows`() throws {
        let captured = try ScriptRunner.capture(
            "ducko-import-account.sh", arguments: ["list"], response: "LIST:1 ticked\n2 unticked, cannot be changed\nhistory on", vmPresent: true
        )
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.result.stdout == "1 ticked\n2 unticked, cannot be changed\nhistory on\n")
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
}

/// A profile name no workflow uses, for the seed helper's check-only runs.
private let checkOnlyProfile = "import-check-only"
