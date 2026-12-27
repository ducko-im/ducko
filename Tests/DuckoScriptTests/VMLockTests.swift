import Darwin
import Foundation
import Testing

/// Drives `Skills/lume-vm/scripts/vm-locked.sh` with real processes against a temporary lock file, to pin how the
/// guest's run lock treats a second caller and a holder that dies.
struct VMLockTests {
    @Test func `a second caller is refused without running its command while the lock is held`() throws {
        try withLock { lock in
            let holder = try lock.startHolder()
            defer { kill(-holder.wrapper, SIGKILL) }

            let marker = lock.directory.appendingPathComponent("second-ran")
            let second = try lock.run("sync", "/other/checkout", ["/usr/bin/touch", marker.path])
            #expect(second.exitCode == 1)
            #expect(second.stderr.contains("/holding/checkout (itest) since "), "\(second.stderr)")
            #expect(!FileManager.default.fileExists(atPath: marker.path))
        }
    }

    @Test func `the lock outlives its wrapper and frees once the holder's process group is gone`() throws {
        try withLock { lock in
            let holder = try lock.startHolder()
            defer { kill(-holder.wrapper, SIGKILL) }

            // Killing only the wrapper leaves lockf and the command running, so the lock stays held.
            kill(holder.wrapper, SIGKILL)
            #expect(kill(holder.command, 0) == 0)
            #expect(try lock.run("sync", "/other/checkout", ["/usr/bin/true"]).exitCode == 1)

            kill(-holder.wrapper, SIGKILL)
            let deadline = ContinuousClock.now + .seconds(5)
            while kill(holder.command, 0) == 0, ContinuousClock.now < deadline {
                usleep(20000)
            }
            let next = try lock.run("sync", "/other/checkout", ["/usr/bin/true"])
            #expect(next.exitCode == 0, "\(next.stderr)")
        }
    }

    @Test(arguments: [(Int32(3), Int32(3)), (Int32(75), Int32(1))])
    func `a free lock relays the command's output and passes its exit status through`(code: Int32, expected: Int32) throws {
        try withLock { lock in
            let result = try lock.run("itest", "/this/checkout", ["/bin/sh", "-c", "echo relayed; exit \(code)"])
            #expect(result.exitCode == expected)
            #expect(result.stdout.contains("relayed"), "\(result.stdout)")
            #expect(!result.stderr.contains("busy"), "\(result.stderr)")
        }
    }

    /// On a busy Mac, the program that prints the output can start only after the command has ended.
    @Test func `output is relayed in full when the relay starts late`() throws {
        let stubs = ["cat": "#!/bin/sh\nsleep 1\nexec /bin/cat \"$@\"\n", "tail": "#!/bin/sh\nsleep 1\nexec /usr/bin/tail \"$@\"\n"]
        try ScriptRunner.withStubs(stubs) { bin in
            try withLock { lock in
                let result = try lock.run("itest", "/this/checkout", ["/bin/sh", "-c", "echo first; echo last"], path: "\(bin.path):/usr/bin:/bin")

                #expect(result.exitCode == 0, "\(result.stderr)")
                #expect(result.stdout == "first\nlast\n")
            }
        }
    }

    private struct Holder {
        /// Leads a process group of its own, so `-wrapper` signals the whole holder.
        let wrapper: pid_t
        let command: pid_t
    }

    private struct Lock {
        let directory: URL
        let script = ScriptRunner.skillsDirectory.appendingPathComponent("lume-vm/scripts/vm-locked.sh").path

        var environment: [String: String] {
            ["PATH": "/usr/bin:/bin", "DUCKO_VM_LOCK": directory.appendingPathComponent("lock").path]
        }

        func run(_ subcommand: String, _ checkout: String, _ command: [String], path: String = "/usr/bin:/bin") throws -> ScriptResult {
            try ScriptRunner.zsh([script, subcommand, checkout, "--"] + command, environment: environment.merging(["PATH": path]) { $1 })
        }

        /// Starts a holder in a process group of its own whose command records its PID and then sleeps, and returns
        /// once that command runs, which it does only while holding the lock.
        func startHolder() throws -> Holder {
            let pidFile = directory.appendingPathComponent("command.pid")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
            process.arguments = [
                "-e", "setpgrp(0, 0); exec @ARGV", "/bin/zsh", "-f", script, "itest", "/holding/checkout", "--",
                "/bin/sh", "-c", "echo $$ > \"$1\"; exec sleep 30", "sh", pidFile.path
            ]
            process.environment = environment
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()

            let deadline = ContinuousClock.now + .seconds(10)
            var command: pid_t?
            while command == nil, ContinuousClock.now < deadline {
                command = (try? String(contentsOf: pidFile, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                if command == nil { usleep(20000) }
            }
            let pid = try #require(command, "the holder never ran its command")
            return Holder(wrapper: process.processIdentifier, command: pid)
        }
    }

    private func withLock(_ body: (Lock) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Ducko lock \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(Lock(directory: directory))
    }
}
