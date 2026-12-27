import AppKit
import DuckoCore
import DuckoUI
import SwiftUI

/// Where the video window opens the first time. From then on it comes back where the user left it.
enum CallWindowPlacement {
    @MainActor
    static func initial(for call: Call?) -> WindowPlacement {
        guard let screen = NSScreen.main else { return WindowPlacement() }
        let window = (NSApp.keyWindow ?? NSApp.orderedWindows.first { $0.isVisible && $0.styleMask.contains(.titled) }).flatMap { window in
            window.screen == screen ? window.frame : nil
        }
        let frame = CallWindowFrame.initial(for: call, atScale: screen.backingScaleFactor, beside: window, on: screen.visibleFrame)
        // SwiftUI counts from the top left corner of the screen.
        return WindowPlacement(CGPoint(x: frame.minX - screen.frame.minX, y: screen.frame.maxY - frame.maxY), size: frame.size)
    }
}
