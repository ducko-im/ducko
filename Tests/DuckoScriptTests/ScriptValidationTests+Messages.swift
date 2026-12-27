import Testing

/// The checks of the scripts that send a message, act on one, and work a call.
extension ScriptValidationTests {
    /// A blank message would empty the composer, and any message that then arrives would pass for it. The script runs
    /// without a locale here, as it does over a bare SSH session.
    @Test(arguments: [" \t ", "\u{A0}", "\u{2003}\n", "\u{85}", "\u{200B}"])
    func `ducko-send refuses a message that is blank`(message: String) throws {
        let captured = try ScriptRunner.capture("ducko-send.sh", arguments: [message])
        #expect(captured.result.exitCode == 1)
        #expect(captured.result.stderr.contains("the message is empty"))
        #expect(captured.sources.isEmpty)
    }

    @Test(arguments: [
        ("ducko-react.sh", []), ("ducko-react.sh", [""]), ("ducko-react.sh", ["👍", "text", "extra"]),
        ("ducko-hover-action.sh", []), ("ducko-hover-action.sh", ["copy"]), ("ducko-hover-action.sh", ["react", "text", "extra"])
    ] as [(String, [String])])
    func `reaction and hover scripts reject a missing or unknown action or a stray argument`(_ script: String, _ arguments: [String]) throws {
        let captured = try ScriptRunner.capture(script, arguments: arguments)
        #expect(captured.result.exitCode == 1)
        #expect(captured.result.stderr.contains("Usage:"))
        #expect(captured.invocations.isEmpty)
    }

    /// The picker toggles, so the script has to say which way the change went.
    @Test(arguments: [("ADDED", "Added 👍\n"), ("REMOVED", "Removed 👍\n")])
    func `ducko-react says whether it added or removed the reaction`(_ response: String, _ shown: String) throws {
        let captured = try ScriptRunner.capture("ducko-react.sh", arguments: ["👍"], response: response)
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.result.stdout == shown)
    }

    @Test func `ducko-hover-action hands the process, the button and the message text to its Swift helper`() throws {
        let captured = try ScriptRunner.capture(
            "ducko-hover-action.sh", arguments: ["more", scriptSpecialArgument],
            environment: ["DUCKO_PID": "4242", "CAPTURE_SWIFT_STDOUT": "Menu opened: Copy"]
        )
        #expect(captured.result.exitCode == 0, "Script failed: \(captured.result.stderr)")
        #expect(captured.result.stdout == "Menu opened: Copy\n")
        #expect(captured.swiftArguments.first?.hasSuffix("/ducko-hover-action.swift") == true)
        #expect(Array(captured.swiftArguments.dropFirst()) == ["4242", "more", scriptSpecialArgument])
    }

    @Test(arguments: [
        ("ducko-call.sh", ["bob@example.com"]), ("ducko-call-answer.sh", []), ("ducko-call-answer.sh", ["ignore"]),
        ("ducko-call-answer.sh", ["decline", "--direct"]), ("ducko-call-answer.sh", ["accept", "bob@example.com"]),
        ("ducko-call-camera.sh", []), ("ducko-call-camera.sh", ["choose"]), ("ducko-call-camera.sh", ["off", "System Default"]),
        ("ducko-call-share.sh", []), ("ducko-call-share.sh", ["off", "--replace-camera"]), ("ducko-call-share.sh", ["show"])
    ] as [(String, [String])])
    func `the call scripts reject anything but their action and agreement`(_ script: String, _ arguments: [String]) throws {
        let captured = try ScriptRunner.capture(script, arguments: arguments)
        #expect(captured.result.exitCode == 1)
        #expect(captured.result.stderr.contains("Usage:"))
        #expect(captured.sources.isEmpty)
    }
}
