import AppKit
import DuckoTestSupport
import Observation
import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct UpdatesPreferencesSectionTests {
    /// How long a write that is not meant to happen is given to happen anyway.
    private static let settleTime = Duration.milliseconds(300)

    /// Stands in for the app's updater mirror: an observed value read through the section's closures.
    @MainActor @Observable
    final class Updater {
        var automaticallyChecks = true
        var automaticallyDownloads = false
        @ObservationIgnored var writes: [String] = []

        var settings: UpdateSettings {
            UpdateSettings(
                automaticallyChecks: { self.automaticallyChecks },
                setAutomaticallyChecks: { self.writes.append("checks \($0)"); self.automaticallyChecks = $0 },
                automaticallyDownloads: { self.automaticallyDownloads },
                setAutomaticallyDownloads: { self.writes.append("downloads \($0)"); self.automaticallyDownloads = $0 }
            )
        }
    }

    private static func show(_ updater: Updater) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Form { UpdatesPreferencesSection(settings: updater.settings) }.formStyle(.grouped))
        window.layoutIfNeeded()
        window.displayIfNeeded()
        return window
    }

    /// The section's switches after the window has caught up with its view, checks first.
    private static func switches(in window: NSWindow) -> [NSSwitch] {
        window.layoutIfNeeded()
        window.displayIfNeeded()
        return window.contentView.map(switches(in:)) ?? []
    }

    private static func switches(in view: NSView) -> [NSSwitch] {
        view.subviews.flatMap { subview in
            (subview as? NSSwitch).map { [$0] } ?? switches(in: subview)
        }
    }

    /// Whether the checks and downloads switches show these states, with the downloads switch enabled exactly while
    /// checks are on.
    private static func shows(checks: Bool, downloads: Bool, in window: NSWindow) -> Bool {
        let switches = switches(in: window)
        guard switches.count == 2 else { return false }
        return switches[0].state == (checks ? .on : .off)
            && switches[1].state == (downloads ? .on : .off)
            && switches[1].isEnabled == checks
    }

    @Test func `showing the section writes nothing to the updater`() async throws {
        let updater = Updater()
        let window = Self.show(updater)
        defer { window.close() }
        try await eventually { Self.shows(checks: true, downloads: false, in: window) }

        try await Task.sleep(for: Self.settleTime)
        #expect(updater.writes.isEmpty)
    }

    @Test func `a change the updater makes itself is shown without being written back`() async throws {
        let updater = Updater()
        let window = Self.show(updater)
        defer { window.close() }
        try await eventually { Self.shows(checks: true, downloads: false, in: window) }

        updater.automaticallyDownloads = true
        try await eventually { Self.shows(checks: true, downloads: true, in: window) }
        updater.automaticallyChecks = false
        try await eventually { Self.shows(checks: false, downloads: true, in: window) }

        try await Task.sleep(for: Self.settleTime)
        #expect(updater.writes.isEmpty)
    }

    @Test func `flipping each toggle records each choice once`() async throws {
        let updater = Updater()
        let window = Self.show(updater)
        defer { window.close() }
        try await eventually { Self.shows(checks: true, downloads: false, in: window) }

        Self.switches(in: window)[1].performClick(nil)
        try await eventually { Self.shows(checks: true, downloads: true, in: window) }
        Self.switches(in: window)[1].performClick(nil)
        try await eventually { Self.shows(checks: true, downloads: false, in: window) }
        Self.switches(in: window)[0].performClick(nil)
        try await eventually { Self.shows(checks: false, downloads: false, in: window) }
        Self.switches(in: window)[0].performClick(nil)
        try await eventually { Self.shows(checks: true, downloads: false, in: window) }

        #expect(updater.writes == ["downloads true", "downloads false", "checks false", "checks true"])
    }
}
