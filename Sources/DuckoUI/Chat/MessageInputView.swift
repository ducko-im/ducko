import DuckoCore
import SwiftUI
import UniformTypeIdentifiers

struct MessageInputView: View {
    @Bindable var windowState: ChatWindowState
    /// Lets the chat window find the field.
    let reference: MessageFieldReference
    @State private var isSending = false

    private var trimmedText: String {
        windowState.draftText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSend: Bool {
        (!trimmedText.isEmpty || !windowState.pendingAttachments.isEmpty) && !isSending && !windowState.blocksRoomSend
    }

    var body: some View {
        let canSend = canSend
        VStack(spacing: 0) {
            SendErrorBanner(windowState: windowState)

            PlaintextRequestBanner(windowState: windowState)

            ReplyComposeBar(windowState: windowState)

            PendingAttachmentBar(windowState: windowState)

            HStack(alignment: .composerLastLine, spacing: 8) {
                Button {
                    windowState.showFileImporter()
                } label: {
                    Image(systemName: "paperclip")
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .tooltip("Attach File")
                .accessibilityLabel("Attach File")
                .accessibilityIdentifier("attachment-button")

                ComposerTextEditor(
                    text: $windowState.draftText,
                    owner: ObjectIdentifier(windowState),
                    placeholder: "Message",
                    maxLines: 5,
                    acceptsAttachments: true,
                    reference: reference,
                    accessibilityIdentifier: "message-field",
                    onSubmit: sendMessage,
                    onCancel: windowState.cancelReply,
                    onUpArrow: windowState.startEditingLastMessage,
                    onAttachments: windowState.addPastedContent
                )
                .onChange(of: windowState.draftText) {
                    guard !windowState.draftText.isEmpty else { return }
                    Task { await windowState.userIsTyping() }
                }

                Button {
                    sendMessage()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                        .foregroundStyle(canSend ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.tertiary))
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .tooltip("Send")
                .accessibilityLabel("Send")
                .accessibilityIdentifier("send-button")
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            // Queued files sit right above the field with no separator, so they are kept close to it.
            .padding(.top, windowState.pendingAttachments.isEmpty ? 8 : 6)
        }
        .fileImporter(
            isPresented: $windowState.isShowingFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            windowState.addPickedFiles(result)
        }
    }

    private func sendMessage() {
        guard canSend else { return }
        isSending = true
        let submission = windowState.submit(trimmedText)
        Task {
            await submission.value
            isSending = false
        }
    }
}
