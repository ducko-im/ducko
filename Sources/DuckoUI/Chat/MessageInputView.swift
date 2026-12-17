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
            handleFileImporterResult(result)
        }
    }

    private func sendMessage() {
        guard canSend else { return }
        let body = trimmedText
        let hasAttachments = !windowState.pendingAttachments.isEmpty
        windowState.draftText = ""
        isSending = true

        Task {
            // A room can put the user out between the key press and the send. The draft and the files then stay.
            guard !windowState.blocksRoomSend else {
                windowState.keepUnsentRoomMessage(body)
                isSending = false
                return
            }
            if hasAttachments {
                await windowState.sendAttachments()
            }
            // A text that then sends fine clears the send error, which would hide a file that failed just before it.
            let attachmentError = hasAttachments ? windowState.lastSendError : nil
            if windowState.blocksRoomSend {
                windowState.keepUnsentRoomMessage(body)
            } else if !body.isEmpty {
                await windowState.sendMessage(body)
            }
            if windowState.lastSendError == nil {
                windowState.lastSendError = attachmentError
            }
            isSending = false
        }
    }

    private func handleFileImporterResult(_ result: Result<[URL], Error>) {
        guard case let .success(urls) = result else { return }
        for url in urls {
            guard url.startAccessingSecurityScopedResource() else { continue }
            defer { url.stopAccessingSecurityScopedResource() }

            // Copy to temp so the security-scoped bookmark isn't needed later. The copy keeps the file's own name, in a
            // folder of its own, because that name is what the recipient is shown.
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let dest = folder.appendingPathComponent(url.lastPathComponent)
            guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
                  (try? FileManager.default.copyItem(at: url, to: dest)) != nil else { continue }
            windowState.addAttachment(url: dest)
        }
    }
}
