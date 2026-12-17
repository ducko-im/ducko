import SwiftUI

/// A sent message's bubble while the user edits it: the message's text in an editor, with Cancel and Save under it.
struct MessageEditBubble: View {
    @Bindable var windowState: ChatWindowState

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            ComposerTextEditor(
                text: $windowState.editText,
                owner: ObjectIdentifier(windowState),
                placeholder: "Message",
                maxLines: 10,
                hugsText: true,
                acceptsAttachments: false,
                accessibilityIdentifier: "message-edit-field",
                takesFocus: windowState.pendsEditFocus,
                onFocusTaken: { windowState.pendsEditFocus = false },
                onSubmit: save,
                onCancel: windowState.cancelEdit,
                onAttachments: windowState.addPastedContent
            )
            // The sent bubble's chrome, so text keeps the size it had, with the outline drawn inside it. The editor's
            // room for the cursor after the last character comes out of the trailing padding.
            .modifier(BubbleChrome(fill: Color(nsColor: .windowBackgroundColor), trailingInset: ComposerTextView.insertionPointWidth))
            .overlay {
                RoundedRectangle(cornerRadius: BubbleChrome.cornerRadius)
                    .strokeBorder(Palette.accent, lineWidth: 2)
            }

            HStack(spacing: 6) {
                if let editError = windowState.editError {
                    Text(joiningLines: editError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .singleLine()
                        .accessibilityIdentifier("message-edit-error")
                }

                Button("Cancel Edit", systemImage: "xmark.circle.fill", action: windowState.cancelEdit)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("message-edit-cancel")

                Button("Save Edit", systemImage: "checkmark.circle.fill", action: save)
                    .foregroundStyle(windowState.canSaveEdit ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.tertiary))
                    .disabled(!windowState.canSaveEdit)
                    .accessibilityIdentifier("message-edit-save")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .font(.title3)
        }
    }

    private func save() {
        Task { await windowState.saveEdit() }
    }
}
