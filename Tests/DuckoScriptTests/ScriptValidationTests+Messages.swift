import Testing

/// The checks of the script that sends a message.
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
}
