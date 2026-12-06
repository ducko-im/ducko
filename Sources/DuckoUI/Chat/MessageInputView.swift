import DuckoCore
import SwiftUI
import UniformTypeIdentifiers

struct MessageInputView: View {
    @Bindable var windowState: ChatWindowState
    /// Changes whenever the field is to take the keyboard.
    let focusRequest: Int
    /// Lets the chat window find the field.
    let reference: MessageFieldReference
    @State private var isSending = false
    @State private var selection: TextSelection?
    @FocusState private var isInputFocused: Bool

    private var trimmedText: String {
        windowState.draftText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSend: Bool {
        (!trimmedText.isEmpty || !windowState.pendingAttachments.isEmpty) && !isSending && !windowState.blocksRoomSend
    }

    var body: some View {
        VStack(spacing: 0) {
            SendErrorBanner(windowState: windowState)

            PlaintextRequestBanner(windowState: windowState)

            ReplyComposeBar(windowState: windowState)

            PendingAttachmentBar(windowState: windowState)

            HStack(alignment: .bottom, spacing: 8) {
                Button {
                    windowState.showFileImporter()
                } label: {
                    Image(systemName: "paperclip")
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("attachment-button")

                TextField("Message", text: $windowState.draftText, selection: $selection, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1 ... 5)
                    .onKeyPress(keys: [.return, .keypadEnter], phases: .down) { keyPress in
                        if keyPress.modifiers.isDisjoint(with: [.shift, .option]) {
                            sendMessage()
                        } else {
                            insertLineBreak()
                        }
                        return .handled
                    }
                    // Ignored unless it starts an edit, so the arrow still moves the cursor through a draft.
                    .onKeyPress(.upArrow) {
                        windowState.startEditingLastMessage() ? .handled : .ignored
                    }
                    .onChange(of: windowState.draftText) {
                        guard !windowState.draftText.isEmpty else { return }
                        Task { await windowState.userIsTyping() }
                    }
                    .onChange(of: windowState.editingMessage?.id) {
                        if let editing = windowState.editingMessage {
                            // A reply is edited without its quote, which the correction re-sends as it was.
                            windowState.draftText = editing.hidingReplyFallback().body
                            isInputFocused = true
                        }
                    }
                    .onPasteCommand(of: [.image, .fileURL]) { providers in
                        handlePaste(providers)
                    }
                    .focused($isInputFocused)
                    .accessibilityIdentifier("message-field")
                    .background { MessageFieldAnchor(reference: reference) }
                    .onChange(of: focusRequest) { focusField() }

                Button {
                    sendMessage()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityIdentifier("send-button")
            }
            .padding([.horizontal, .bottom], 12)
            // Queued files sit right above the field with no separator, so they are kept close to it.
            .padding(.top, windowState.pendingAttachments.isEmpty ? 12 : 6)
        }
        .fileImporter(
            isPresented: $windowState.isShowingFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            handleFileImporterResult(result)
        }
    }

    /// Gives the field the keyboard with the cursor after the draft. Taking the keyboard selects the whole draft, which
    /// the next key typed would replace, and that selection lands after this call.
    private func focusField() {
        isInputFocused = true
        Task { selection = TextSelection(insertionPoint: windowState.draftText.endIndex) }
    }

    /// The field inserts no line break for these keys itself. Replaces the selection with one and leaves the cursor
    /// after it. Without a single selected range, the line break goes at the end.
    private func insertLineBreak() {
        var text = windowState.draftText
        var selected = text.endIndex ..< text.endIndex
        if case let .selection(range) = selection?.indices {
            selected = range.clamped(to: text.startIndex ..< text.endIndex)
        }
        // Counted in UTF-16, because a line break after a carriage return joins it into one character.
        let cursorOffset = text.utf16.distance(from: text.startIndex, to: selected.lowerBound) + 1
        text.replaceSubrange(selected, with: "\n")
        windowState.draftText = text
        selection = TextSelection(insertionPoint: String.Index(utf16Offset: cursorOffset, in: text))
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
            if windowState.lastSendError != nil || windowState.plaintextRequest != nil, let failedBody = windowState.lastFailedSendBody {
                windowState.draftText = failedBody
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

    private func handlePaste(_ providers: [NSItemProvider]) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                windowState.loadFileURL(from: provider)
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data else { return }
                    let tempDir = FileManager.default.temporaryDirectory
                    let fileName = "pasted-image-\(UUID().uuidString).png"
                    let tempURL = tempDir.appendingPathComponent(fileName)
                    do {
                        try data.write(to: tempURL)
                        Task { @MainActor in
                            windowState.addAttachment(url: tempURL)
                        }
                    } catch {}
                }
            }
        }
    }
}
