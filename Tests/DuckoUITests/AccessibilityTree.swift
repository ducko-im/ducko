import AppKit

/// What accessibility reads in a window, also in one that is not on screen.
@MainActor
struct AccessibilityTree {
    private static let attribute = "AXEnhancedUserInterface"
    /// Tests run side by side in the one application that the attribute belongs to.
    private static var openCount = 0
    private let window: NSWindow

    /// SwiftUI builds the tree only once an app that reads it said so.
    init(of window: NSWindow) {
        self.window = window
        Self.openCount += 1
        Self.set(true)
    }

    /// To be called once.
    func close() {
        Self.openCount -= 1
        if Self.openCount == 0 { Self.set(false) }
    }

    private static func set(_ isRead: Bool) {
        _ = NSApplication.shared.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: isRead as NSNumber, with: attribute as NSString)
    }

    func holds(_ identifier: String) -> Bool {
        element(identifier) != nil
    }

    func holds(_ role: NSAccessibility.Role) -> Bool {
        element { read("accessibilityRole", of: $0) as? String == role.rawValue } != nil
    }

    func holds(text: String) -> Bool {
        element { read("accessibilityValue", of: $0) as? String == text } != nil
    }

    func value(of identifier: String) -> String? {
        element(identifier).flatMap { read("accessibilityValue", of: $0) as? String }
    }

    /// What Voice Control takes for the element's name.
    func inputLabels(of identifier: String) -> [String]? {
        element(identifier).flatMap { read("accessibilityUserInputLabels", of: $0) as? [String] }
    }

    func isEnabled(_ identifier: String) -> Bool? {
        element(identifier).flatMap { $0.value(forKey: "accessibilityEnabled") as? Bool }
    }

    func press(_ identifier: String) -> Bool {
        press(element(identifier))
    }

    /// Presses a `Link`. A link within a text can't be pressed.
    func pressLink(to address: String) -> Bool {
        press(element { (read("accessibilityURL", of: $0) as? URL)?.absoluteString == address })
    }

    private func press(_ element: NSObject?) -> Bool {
        guard let element else { return false }
        _ = element.perform(NSSelectorFromString("accessibilityPerformPress"))
        return true
    }

    func element(_ identifier: String) -> NSObject? {
        element { read("accessibilityIdentifier", of: $0) as? String == identifier }
    }

    private func element(where isWanted: (NSObject) -> Bool) -> NSObject? {
        window.layoutIfNeeded()
        window.displayIfNeeded()
        var pending: [Any] = [window]
        while let next = pending.popLast() as? NSObject {
            if isWanted(next) { return next }
            // The rows a table lists as its children tell nothing about what is in them, so its row views stand in for them.
            pending += (next as? NSTableView)?.subviews ?? read("accessibilityChildren", of: next) as? [Any] ?? []
        }
        return nil
    }

    private func read(_ name: String, of element: NSObject) -> Any? {
        let selector = NSSelectorFromString(name)
        return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
    }
}
