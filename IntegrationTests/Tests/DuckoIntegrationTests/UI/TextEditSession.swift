import AppKit
import ApplicationServices
import Foundation

/// TextEdit with an empty document, as the app someone types in while Ducko runs behind it.
@MainActor
final class TextEditSession {
    private let app: NSRunningApplication
    private let directory: URL
    private let driver = AXDriver()

    /// Opens an empty document and returns once TextEdit is in front with it.
    init() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ducko-textedit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let document = directory.appending(path: "notes.txt")
        try Data().write(to: document)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = ["-ApplePersistenceIgnoreState", "YES"]
        configuration.createsNewApplicationInstance = true
        self.directory = directory
        self.app = try await NSWorkspace.shared.open(
            [document], withApplicationAt: URL(filePath: "/System/Applications/TextEdit.app"), configuration: configuration
        )
        driver.pid = app.processIdentifier
        do {
            try await waitUntil { self.isFrontmost && self.text != nil }
        } catch {
            close()
            throw error
        }
    }

    func close() {
        app.forceTerminate()
        try? FileManager.default.removeItem(at: directory)
    }

    /// Whether TextEdit is the app in front.
    var isFrontmost: Bool {
        driver.readAttribute(AXUIElementCreateApplication(app.processIdentifier), kAXFrontmostAttribute) as? Bool == true
    }

    /// Types `text`, which goes to whichever app has the keyboard, and waits until the document reads `expected`.
    func type(_ text: String, expecting expected: String) async throws {
        for character in text {
            for isDown in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: isDown)
                let units = Array(String(character).utf16)
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event?.post(tap: .cghidEventTap)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        try await waitUntil { self.text == expected }
    }

    private var text: String? {
        driver.findInWindows(role: kAXTextAreaRole, where: { _ in true }).flatMap { driver.readAttribute($0, kAXValueAttribute) as? String }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: TestTimeout.call)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw TestHarnessError.timeout }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
