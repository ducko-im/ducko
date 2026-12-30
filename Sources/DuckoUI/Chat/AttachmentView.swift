import AppKit
import DuckoCore
import SwiftUI
import UniformTypeIdentifiers

/// Cuts a picture off at its frame, for the eye and for clicks, which would otherwise land on it beside what is drawn.
private struct CroppedPicture: ViewModifier {
    var cornerRadius: CGFloat = 8

    func body(content: Content) -> some View {
        content
            .clipShape(.rect(cornerRadius: cornerRadius))
            .contentShape(.rect)
    }
}

struct AttachmentView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(TranscriptAttachments.self) private var transcriptAttachments
    let attachment: Attachment
    let isOutgoing: Bool
    /// Whether a received remote image is fetched without the viewer asking for it.
    let loadsIncomingImageOnSight: Bool
    /// The file the user uploaded, or nil when it can't stand for what was sent.
    private let sentFile: SentFile?
    /// Whether an image fills the frame it is given, cropped, as a tile of a grid does, rather than being shown whole.
    private let fillsFrame: Bool
    /// What the attachment's link leads to. An encrypted file (XEP-0454) is decrypted here and never handed to a browser.
    private let remoteFile: RemoteFile?
    @State private var quickLookRequest: UUID?
    @State private var isHovering = false
    /// The file Quick Look shows for an attachment that has none on this Mac: a downloaded picture, or where an encrypted
    /// file opened from this card was saved.
    @State private var openedFileURL: URL?
    @State private var isSentFileChecked = false
    @State private var isOpening = false
    @State private var encryptedFileFailure: String?

    /// `isInEncryptedMessage` says whether the message holding the attachment came encrypted. Only such a message can
    /// share an encrypted file.
    init(
        attachment: Attachment, isOutgoing: Bool, loadsIncomingImageOnSight: Bool, isInEncryptedMessage: Bool, sentFile: SentFile?,
        fillsFrame: Bool = false
    ) {
        self.attachment = attachment
        self.isOutgoing = isOutgoing
        self.loadsIncomingImageOnSight = loadsIncomingImageOnSight
        self.sentFile = sentFile
        self.fillsFrame = fillsFrame
        self.remoteFile = attachment.remoteFile(isInEncryptedMessage: isInEncryptedMessage)
    }

    /// The file on this Mac: one that was received or sent directly, or the one the user uploaded.
    private var localFileURL: URL? {
        attachment.localFileURL ?? sentFile?.url
    }

    /// The file Quick Look gets. A picture the user uploaded has to be checked first, since its file can have changed.
    private var previewedFileURL: URL? {
        if let file = attachment.localFileURL { return file }
        if let sentFile, !attachment.isImage || isSentFileChecked { return sentFile.url }
        return openedFileURL
    }

    private var encryptedFile: EncryptedFileLink? {
        guard case let .encrypted(link) = remoteFile?.source else { return nil }
        return link
    }

    private var pictureSource: TranscriptAttachments.PictureSource? {
        if let file = attachment.localFileURL { return .local(file) }
        return sentFile.map { .sent($0) } ?? remoteFile.map { .remote($0) }
    }

    /// Whether the picture is drawn, rather than waiting for the viewer's click. Rendering a peer's link on sight would
    /// fetch it, telling the sender the recipient's address and the moment they read the message, so unless told
    /// otherwise the viewer asks first. Your own image is a link you chose, so fetching it tells nobody anything new.
    private var showsPicture: Bool {
        localFileURL != nil || isOutgoing || loadsIncomingImageOnSight || transcriptAttachments.isRequested(attachment.id)
    }

    /// Whether Quick Look's arrow keys reach the picture. They do from when it was loaded, even if it is too large to draw,
    /// until it fails. Nil leaves that as it was while the picture is still to be loaded, for the first time or again. A
    /// picture already shown gets there too, when a closing tab hands its rows the next chat's attachments.
    private var isPictureReachable: Bool? {
        guard attachment.isImage else { return false }
        return switch transcriptAttachments.picture(attachment.id) {
        case .loaded, .tooLargeToShow: true
        case .failed: false
        case .loading, nil: nil
        }
    }

    nonisolated static let maxImageSize: CGFloat = 240

    var body: some View {
        Group {
            if attachment.isImage {
                imageAttachment
            } else {
                fileAttachment
            }
        }
        .background {
            if localFileURL != nil || encryptedFile != nil || (attachment.isImage && remoteFile != nil) {
                QuickLookPreview(
                    id: attachment.id, fileURL: previewedFileURL, fileName: attachment.displayFileName, request: $quickLookRequest,
                    isReachable: isPictureReachable,
                    prepare: { Task { await readyPictureFile() } }
                )
            }
        }
        .onHover { isHovering = $0 }
        .containerAccessibilityIdentifier("attachment-view")
    }

    // MARK: - Pictures

    /// What loading the picture depends on, so it starts once the picture is to be shown, when the cache let go of it, and
    /// when it is to come from the link after all.
    private struct PictureLoad: Equatable {
        let isNeeded: Bool
        let sentFile: SentFile?
    }

    private var imageAttachment: some View {
        Group {
            if fillsFrame {
                Color.clear
                    .overlay { picture }
                    // A grid rounds its own outer corners.
                    .modifier(CroppedPicture(cornerRadius: 0))
            } else if let localFileURL, let size = transcriptAttachments.size(ofLocalPicture: localFileURL, for: attachment.id) {
                localPicture(size: size)
            } else {
                // One frame whatever a remote image's state, so its row keeps its height while the image waits for a click,
                // loads, or fails. Its size is not known until it has loaded. A file on this Mac gets the same frame when its
                // size can't be read.
                Color.clear
                    .aspectRatio(4 / 3, contentMode: .fit)
                    .frame(maxWidth: Self.maxImageSize)
                    .overlay { picture }
                    .modifier(CroppedPicture())
            }
        }
        .overlay {
            if isOpening { ProgressView() }
        }
        .task(id: PictureLoad(isNeeded: showsPicture && transcriptAttachments.needsLoading(attachment.id), sentFile: sentFile)) {
            if showsPicture, transcriptAttachments.needsLoading(attachment.id) { loadPicture() }
        }
        .onTapGesture { openPicture() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(attachment.displayFileName)
        .accessibilityValue(pictureStatus)
        .accessibilityAddTraits(pictureSource == nil ? .isImage : [.isImage, .isButton])
        .accessibilityAction { openPicture() }
        .accessibilityIdentifier(showsPicture || pictureSource == nil ? "attachment-picture" : "attachment-load-image")
        .overlay(alignment: .topTrailing) {
            if isHovering, hasRoomForRevealButton {
                revealButton
                    .padding(6)
            }
        }
    }

    private func loadPicture() {
        guard let pictureSource else { return }
        transcriptAttachments.loadPicture(attachment.id, from: pictureSource, in: environment.fileTransferService.pictures)
    }

    /// Opens the picture in Quick Look, or first fetches one that waits for the click. One that failed is tried again, and one
    /// that is loading takes no click. A file received or sent directly opens whatever became of its picture.
    private func openPicture() {
        if attachment.localFileURL != nil {
            if case .failed = transcriptAttachments.picture(attachment.id) { loadPicture() }
            openQuickLook()
            return
        }
        guard pictureSource != nil, !isOpening else { return }
        guard showsPicture else {
            transcriptAttachments.request(attachment.id)
            return
        }
        switch transcriptAttachments.picture(attachment.id) {
        case .loading, nil: return
        case .failed: loadPicture()
        case .loaded, .tooLargeToShow: openShownPicture()
        }
    }

    private func openShownPicture() {
        isOpening = true
        Task {
            defer { isOpening = false }
            if await readyPictureFile() { openQuickLook() }
        }
    }

    /// Gets the file ready that Quick Look shows the picture from, and returns whether there is one.
    @discardableResult
    private func readyPictureFile() async -> Bool {
        if await transcriptAttachments.currentLocalFile(of: attachment) != nil {
            isSentFileChecked = true
            return true
        }
        guard let remoteFile else { return false }
        do {
            openedFileURL = try await environment.fileTransferService.pictures.openableFile(for: remoteFile)
            return true
        } catch {
            transcriptAttachments.failPicture(attachment.id, error)
            return false
        }
    }

    private func openQuickLook() {
        quickLookRequest = UUID()
    }

    /// The picture as it fills the frame it is given, or what stands in for it.
    @ViewBuilder
    private var picture: some View {
        if let thumbnail = transcriptAttachments.thumbnail(attachment.id) {
            filling(thumbnail)
        } else if pictureSource == nil {
            imagePlaceholder(systemName: "photo")
        } else if !showsPicture {
            imagePlaceholder(systemName: "photo.badge.arrow.down")
        } else {
            switch transcriptAttachments.picture(attachment.id) {
            case .failed:
                imagePlaceholder(systemName: "photo.badge.exclamationmark")
            case .tooLargeToShow:
                imagePlaceholder(systemName: "photo")
            case .loading, .loaded, nil:
                imagePlaceholder(systemName: nil)
            }
        }
    }

    private func filling(_ thumbnail: NSImage) -> some View {
        Image(nsImage: thumbnail)
            .resizable()
            .scaledToFill()
    }

    /// What a picture that is not drawn waits for, or why it isn't.
    private var pictureStatus: String {
        guard pictureSource != nil, transcriptAttachments.thumbnail(attachment.id) == nil else { return "" }
        guard showsPicture else { return "Not loaded" }
        return switch transcriptAttachments.picture(attachment.id) {
        case .failed: "Couldn't be loaded"
        case .tooLargeToShow: "Too large to show"
        case .loading, .loaded, nil: "Loading"
        }
    }

    /// A picture on this Mac, shown whole. Its frame follows the picture's own size, which is known before the picture is
    /// decoded, so the row keeps its height while it loads.
    private func localPicture(size: CGSize) -> some View {
        let drawnSize = drawnSize(ofLocalPicture: size)
        return Color.clear
            .aspectRatio(size, contentMode: .fit)
            .overlay { localPictureContent }
            .modifier(CroppedPicture())
            .alignmentGuide(.imageLeading) { $0[.leading] }
            // No wider than the picture, since the Reveal in Finder button stands in the frame's corner.
            .frame(maxWidth: drawnSize.width, maxHeight: drawnSize.height)
    }

    /// A small picture is shown as it is rather than blown up to fill the frame.
    private func drawnSize(ofLocalPicture size: CGSize) -> CGSize {
        let scale = min(1, Self.maxImageSize / size.width, Self.maxImageSize / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    /// The shortest side of a picture that Reveal in Finder leaves room to click on. A smaller one has it in its context menu.
    private static let minSideWithRevealButton: CGFloat = 60

    private var hasRoomForRevealButton: Bool {
        guard let localFileURL else { return false }
        guard !fillsFrame, let size = transcriptAttachments.size(ofLocalPicture: localFileURL, for: attachment.id) else { return true }
        let drawnSize = drawnSize(ofLocalPicture: size)
        return min(drawnSize.width, drawnSize.height) >= Self.minSideWithRevealButton
    }

    /// The thumbnail, or a plain fill while it loads, since a small picture has no room for a placeholder's symbol and name.
    /// One that can't be shown gets the placeholder all the same, which says so.
    @ViewBuilder
    private var localPictureContent: some View {
        if let thumbnail = transcriptAttachments.thumbnail(attachment.id) {
            // The file can have been edited since its size was read.
            filling(thumbnail)
        } else {
            switch transcriptAttachments.picture(attachment.id) {
            case .failed, .tooLargeToShow: picture
            case .loading, .loaded, nil: Palette.bubble(isOutgoing: isOutgoing)
            }
        }
    }

    /// Drawn as a bubble of its own, since an image-only message has none around it and a bare icon would float on the chat
    /// background. The file's name is all that says what the image is while it is not shown. Without a symbol, a spinner takes
    /// its place. Fills the frame it is given.
    private func imagePlaceholder(systemName: String?) -> some View {
        VStack(spacing: 6) {
            if let systemName {
                Image(systemName: systemName)
                    .font(.largeTitle)
            } else {
                ProgressView()
            }

            FileNameText(name: attachment.displayFileName)
                .font(.caption)
        }
        .foregroundStyle(Palette.bubbleText(isOutgoing: isOutgoing).opacity(0.6))
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A tile sits inside the bubble, so it takes a file card's fill to stand apart from it.
        .background(fillsFrame ? Palette.fileCard(isOutgoing: isOutgoing) : Palette.bubble(isOutgoing: isOutgoing), in: .rect(cornerRadius: fillsFrame ? 0 : 8))
    }

    // MARK: - Files

    /// The narrowest card that shows its file symbol. A narrower one leaves the room to the name.
    private static let minWidthWithSymbol: CGFloat = 180

    private var fileAttachment: some View {
        ViewThatFits(in: .horizontal) {
            fileCard(showsSymbol: true)
                .frame(idealWidth: Self.minWidthWithSymbol)
            fileCard(showsSymbol: false)
        }
    }

    private func fileCard(showsSymbol: Bool) -> some View {
        HStack(spacing: 8) {
            if localFileURL != nil {
                Button {
                    openLocalFile()
                } label: {
                    fileSummary(showsSymbol: showsSymbol)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("attachment-preview-button")

                // Shown by presence rather than by opacity: an invisible button still takes clicks and still answers
                // to VoiceOver.
                if isHovering {
                    revealButton
                }
            } else {
                fileSummary(showsSymbol: showsSymbol)

                if let encryptedFile {
                    Button {
                        openEncryptedFile(encryptedFile)
                    } label: {
                        Image(systemName: "arrow.down.circle")
                            .font(.title3)
                    }
                    .buttonStyle(.plain)
                    .disabled(isOpening)
                    .tooltip("Open")
                    .accessibilityLabel("Open")
                    .accessibilityIdentifier("encrypted-file-open-button")
                } else if case let .web(remoteURL) = remoteFile?.source {
                    Button {
                        NSWorkspace.shared.open(remoteURL)
                    } label: {
                        Image(systemName: "arrow.down.circle")
                            .font(.title3)
                    }
                    .buttonStyle(.plain)
                    .tooltip("Open")
                    .accessibilityLabel("Open")
                    .accessibilityIdentifier("attachment-open-button")
                }
            }
        }
        .padding(8)
        .background(Palette.fileCard(isOutgoing: isOutgoing), in: .rect(cornerRadius: 8))
    }

    private func fileSummary(showsSymbol: Bool) -> some View {
        HStack(spacing: 8) {
            if showsSymbol {
                fileSymbol
            }

            ZStack(alignment: .leading) {
                // Keeps the card as tall without its symbol as with it.
                fileSymbol
                    .hidden()

                VStack(alignment: .leading, spacing: 2) {
                    FileNameText(name: attachment.displayFileName)
                        .font(.callout)

                    if let oobDescription = attachment.oobDescription, !oobDescription.isEmpty {
                        Text(oobDescription)
                            .font(.caption)
                            .foregroundStyle(Palette.bubbleSecondaryText(isOutgoing: isOutgoing))
                            .lineLimit(2)
                    }

                    if let size = attachment.formattedFileSize {
                        Text(size)
                            .font(.caption)
                            .foregroundStyle(Palette.bubbleSecondaryText(isOutgoing: isOutgoing))
                    }

                    // One line in every state, so the card keeps the height its row was measured at.
                    if encryptedFile != nil {
                        Text(encryptedFileStatus)
                            .font(.caption)
                            .foregroundStyle(encryptedFileFailure == nil ? Palette.bubbleSecondaryText(isOutgoing: isOutgoing) : AnyShapeStyle(.orange))
                            .singleLine()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(.rect)
    }

    private var fileSymbol: some View {
        Image(systemName: fileIcon)
            .font(.title2)
            .foregroundStyle(Palette.bubbleSecondaryText(isOutgoing: isOutgoing))
            .accessibilityHidden(true)
    }

    private var encryptedFileStatus: String {
        if let encryptedFileFailure { return encryptedFileFailure }
        return isOpening ? "Opening…" : "Encrypted file"
    }

    /// Opens the file in Quick Look. An uploaded one that is gone gives way to its link.
    private func openLocalFile() {
        Task {
            if await transcriptAttachments.currentLocalFile(of: attachment) != nil {
                openQuickLook()
            } else {
                quickLookRequest = nil
            }
        }
    }

    /// Decrypts the file, saves it to the downloads folder and opens it in Quick Look. Nothing is written when it cannot
    /// be decrypted. Once saved, the card opens that copy again.
    private func openEncryptedFile(_ file: EncryptedFileLink) {
        if openedFileURL != nil {
            openQuickLook()
            return
        }
        isOpening = true
        encryptedFileFailure = nil
        let service = environment.fileTransferService
        let name = attachment.displayFileName
        Task {
            defer { isOpening = false }
            do {
                openedFileURL = try await service.saveEncryptedFile(file, named: name)
                openQuickLook()
            } catch {
                encryptedFileFailure = error.localizedDescription
            }
        }
    }

    private var revealButton: some View {
        Button {
            Task {
                if let file = await transcriptAttachments.currentLocalFile(of: attachment) {
                    revealInFinder([file])
                }
            }
        } label: {
            Image(systemName: "folder")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tooltip("Reveal in Finder")
        .accessibilityLabel("Reveal in Finder")
        .accessibilityIdentifier("attachment-reveal-button")
    }

    private var fileIcon: String {
        guard let mimeType = attachment.mimeType?.bareMediaType,
              let utType = UTType(mimeType: mimeType) else {
            return "doc"
        }

        if utType.conforms(to: .pdf) { return "doc.richtext" }
        if utType.conforms(to: .audio) { return "music.note" }
        if utType.conforms(to: .movie) { return "film" }
        if utType.conforms(to: .archive) { return "doc.zipper" }
        if utType.conforms(to: .text) { return "doc.text" }
        return "doc"
    }
}
