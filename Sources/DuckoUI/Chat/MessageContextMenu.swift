import DuckoCore
import SwiftUI

struct MessageContextMenu: View {
    let message: ChatMessage
    let windowState: ChatWindowState
    /// The bar whose "…" opens the menu, which then leaves out what that bar shows. The right-click menu lists every action.
    var bar: MessageBarContent?
    /// Opens the emoji to react with.
    let pickReaction: () -> Void

    /// Buttons inside `.contextMenu { }` carry no `.accessibilityIdentifier`:
    /// SwiftUI does not reliably propagate the modifier to the bridged
    /// `kAXMenuItemRole` element on macOS 26, so identifier-based AX lookups
    /// can land on a sibling. UI integration tests select context-menu items
    /// by title via `AppAccessor.contextMenuItem(title:)`, which matches
    /// `kAXTitleAttribute` directly.
    var body: some View {
        ForEach(bar?.more ?? windowState.actions(on: message), id: \.self) { action in
            switch action {
            case .copy:
                // A shared file's body is its link, and nothing of it shows as text.
                Button(message.bodyIsAttachmentLink ? "Copy Link" : "Copy") {
                    copyToPasteboard(message.body)
                }
            case .reply:
                Button("Reply") {
                    windowState.startReply(to: message)
                }
            case .react:
                Button("React…", action: pickReaction)
            case .revealInFinder:
                Button("Reveal in Finder") {
                    Task { await revealInFinder(windowState.transcriptAttachments.currentLocalFiles(of: message)) }
                }
            case .saveToDownloads:
                Button("Save to Downloads") {
                    Task {
                        await windowState.saveToDownloads(message)
                    }
                }
            case .edit:
                Button("Edit") {
                    windowState.startEdit(of: message)
                }
            case .retract:
                Button("Retract") {
                    Task {
                        await windowState.retractMessage(message)
                    }
                }
            case .moderate:
                Button("Remove Message") {
                    Task {
                        await windowState.moderateMessage(message, reason: nil)
                    }
                }
            }
        }
    }
}
