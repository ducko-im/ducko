import AppKit
import ApplicationServices
import Foundation

/// Where the packaged app and the ducko-ui scripts live, whether this host may drive the GUI, and the
/// reap of earlier runs' leftover app instances and profile folders.
extension AppAccessor {
    /// Path to the packaged `Ducko.app` bundle. Resolved relative to this
    /// file via `#filePath`; mirrors `CLIProcess.binaryPath`'s walk-up.
    /// Canonical input to `NSWorkspace.openApplication` and to
    /// `assertDebugBundle`'s `Info.plist` lookup.
    static var appBundleURL: URL {
        // This file lives at:
        //   IntegrationTests/Tests/DuckoIntegrationTests/UI/AppAccessor+BundleResolution.swift
        // The packaged app bundle lives at:
        //   <repo>/Ducko.app/
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // UI
            .deletingLastPathComponent() // DuckoIntegrationTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // IntegrationTests
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("Ducko.app")
    }

    /// The ducko-ui automation scripts, beside the packaged bundle at the
    /// repo root.
    static var scriptsDirectory: URL {
        appBundleURL.deletingLastPathComponent().appending(path: "Skills/ducko-ui/scripts")
    }

    /// Path to the inner executable inside `appBundleURL`. Used only for the
    /// existence-on-disk skip predicate; `NSWorkspace.openApplication` takes
    /// the bundle URL directly.
    static var executableURL: URL {
        appBundleURL
            .appendingPathComponent("Contents")
            .appendingPathComponent("MacOS")
            .appendingPathComponent("DuckoApp")
    }

    /// Per-test skip predicate — UI tests need a packaged `.app` on disk.
    static var appBundleExists: Bool {
        FileManager.default.isExecutableFile(atPath: executableURL.path)
    }

    /// Per-test skip predicate — UI tests need Accessibility trust granted.
    static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    /// Layer gate for the UI suites, which take the foreground: they run in a
    /// VM (the Lume VM), or on this Mac only when `DUCKO_UI_HOST=1` says the
    /// user asked for that.
    static var mayDriveGUI: Bool {
        ProcessInfo.processInfo.environment["DUCKO_UI_HOST"] == "1" || runsInVM
    }

    static var runsInVM: Bool {
        var hypervisor: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.hv_vmm_present", &hypervisor, &size, nil, 0) == 0 && hypervisor == 1
    }

    /// Per-test skip predicate for the `ducko-import.sh` "app not running"
    /// assertion: true only when no `DuckoUITest` copy from the ducko-ui
    /// scripts is present. The script guards on `exists process "DuckoUITest"`,
    /// so the assertion is valid only when none is running; rather than
    /// terminate a running copy, the test skips. Matches by executable name,
    /// which is the process name the script checks, and by bundle identifier.
    static var noTestCopyRunning: Bool {
        NSWorkspace.shared.runningApplications.allSatisfy { app in
            app.executableURL?.lastPathComponent != "DuckoUITest" && app.bundleIdentifier != "im.ducko.uitest"
        }
    }

    /// Terminates any running `Ducko.app` whose bundle URL matches the one
    /// integration tests launch, then removes any
    /// `~/Library/Application Support/Ducko-Dev-inttest-ui-*` directories
    /// (UI test profiles only — CLI test profiles use `Ducko-Dev-inttest-<UUID>`
    /// and clean themselves up in `CLIProcess.tearDown`) except the one named
    /// by `keep`. Called from `withAppAccessor` before
    /// each new harness so a crashed prior run can't leave orphan sessions
    /// on the test server.
    ///
    /// `keep` excludes the active profile from the directory sweep:
    /// `UISeededApp.withSeededApp` writes credentials to
    /// `Ducko-Dev-<profile>/credentials.json` BEFORE `withAppAccessor`
    /// runs, and an unconditional reap would wipe those creds and the app
    /// would boot to the welcome screen instead of auto-connecting.
    ///
    /// Bundle-URL match — not just bundle-identifier match — so a developer's
    /// installed-from-DMG `Ducko.app` (same `im.ducko` identifier) running
    /// in the user session is never touched.
    static func reapOrphanProcessesAndProfileDirs(keep: String? = nil) async {
        let bundleURL = appBundleURL.standardizedFileURL
        let reaped = NSRunningApplication
            .runningApplications(withBundleIdentifier: "im.ducko")
            .filter { app in
                guard let appURL = app.bundleURL?.standardizedFileURL else { return false }
                return appURL == bundleURL
            }
        for app in reaped {
            app.terminate()
        }
        // Give each reaped instance its own window to honor the unavailable-
        // presence + stream-close path before falling back to forceTerminate.
        // Per-app deadline (not shared) so a slow app #1 doesn't starve app #2
        // of its budget. The 3 s budget mirrors `AppDelegate.disconnectDeadline`.
        for app in reaped where !app.isTerminated {
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while !app.isTerminated, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if !app.isTerminated {
                app.forceTerminate()
            }
        }

        let appSupport = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: appSupport, includingPropertiesForKeys: nil
        )) ?? []
        let keepName = keep.map { "Ducko-Dev-\($0)" }
        // Scope to UI orphans only (`inttest-ui-<UUID>`). CLI tests use the
        // `inttest-<UUID>` prefix without the `ui-` infix and clean up their
        // own profile directories in `CLIProcess.tearDown` — wiping them from
        // here would cross harness ownership and delete profiles belonging to
        // tests that happen to run concurrently in the same Swift Testing
        // process. The `keep` exception below ensures the active UI profile
        // (which already had credentials written before this reap runs) is
        // preserved across the sweep.
        for entry in entries
            where entry.lastPathComponent.hasPrefix("Ducko-Dev-inttest-ui-")
            && entry.lastPathComponent != keepName {
            try? FileManager.default.removeItem(at: entry)
        }
    }
}
