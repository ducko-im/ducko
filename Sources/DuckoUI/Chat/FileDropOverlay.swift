import SwiftUI

struct FileDropOverlay: ViewModifier {
    let windowState: ChatWindowState
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            // Behind the chat, so its text views keep the drags they take themselves.
            .background {
                ChatDropTarget(isTargeted: $isTargeted, onDrop: windowState.addPastedContent)
            }
            .overlay {
                if isTargeted {
                    VStack(spacing: 12) {
                        Image(systemName: "arrow.down.doc")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)

                        Text("Drop files to send")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.ultraThinMaterial)
                    .accessibilityIdentifier("file-drop-overlay")
                }
            }
    }
}

extension View {
    func fileDropTarget(windowState: ChatWindowState) -> some View {
        modifier(FileDropOverlay(windowState: windowState))
    }
}
