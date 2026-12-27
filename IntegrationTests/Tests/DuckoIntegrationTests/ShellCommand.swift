import Foundation
import Testing

/// Runs the shell commands with which the test server's operator lets a suite change the server's state.
enum ShellCommand {
    /// Runs `command` and requires it to succeed. Its output goes to files, because a child that outlives the shell, such as
    /// `ssh`, could keep a pipe open and block reading it past the wait's bound.
    static func run(_ command: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ducko-command-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stdoutURL = directory.appending(path: "stdout")
        let stderrURL = directory.appending(path: "stderr")
        FileManager.default.createFile(atPath: stdoutURL.path(percentEncoded: false), contents: nil)
        FileManager.default.createFile(atPath: stderrURL.path(percentEncoded: false), contents: nil)

        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", command]
        process.standardOutput = try FileHandle(forWritingTo: stdoutURL)
        process.standardError = try FileHandle(forWritingTo: stderrURL)
        try process.run()

        let exited = await CLIProcess.waitForProcessExit(process, timeout: .seconds(60))
        if !exited {
            await CLIProcess.killProcess(process)
        }
        let stderr = (try? String(contentsOf: stderrURL, encoding: .utf8)) ?? ""
        try #require(exited, "The command did not finish within 60 seconds: \(stderr)")
        try #require(process.terminationStatus == 0, "The command exited with status \(process.terminationStatus): \(stderr)")
    }

    /// Runs `body` while the test server's TURN relay is down, though the server still offers it, and brings the relay
    /// back whatever happens.
    static func withStoppedRelay(isolation: isolated (any Actor)? = #isolation, _ body: () async throws -> Void) async throws {
        try await run("\(TestCredentials.relayCommand) stop")
        do {
            try await body()
        } catch {
            // Not part of this task, whose cancellation may be what ended the body.
            await Task { try? await run("\(TestCredentials.relayCommand) start") }.value
            throw error
        }
        try await run("\(TestCredentials.relayCommand) start")
    }
}
