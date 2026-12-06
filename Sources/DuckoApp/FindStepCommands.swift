import DuckoUI
import SwiftUI

/// Edit ▸ Find Next and Find Previous for the focused chat or Chat History window. A view of its own, so the find text
/// these items read while deciding whether they are enabled rebuilds only them as it is typed, not the whole menu bar.
struct FindStepCommands: View {
    @FocusedValue(\.chatWindowState) private var chat
    @FocusedValue(\.transcriptViewerState) private var history

    var body: some View {
        let canStep = chat?.canStepFind ?? history?.canStepFind ?? false

        Button("Find Next") {
            if let chat {
                chat.findNext()
            } else {
                history?.findNext()
            }
        }
        .keyboardShortcut("g")
        .accessibilityIdentifier("edit-menu-find-next")
        .disabled(!canStep)

        Button("Find Previous") {
            if let chat {
                chat.findPrevious()
            } else {
                history?.findPrevious()
            }
        }
        .keyboardShortcut("g", modifiers: [.command, .shift])
        .accessibilityIdentifier("edit-menu-find-previous")
        .disabled(!canStep)
    }
}
