import AppKit
import DuckoCore
import SwiftUI
import UniformTypeIdentifiers

struct AttachmentView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(RemoteImageConsent.self) private var remoteImageConsent
    let attachment: Attachment
    let isOutgoing: Bool
    /// Whether a received remote image is fetched without the viewer asking for it.
    let loadsIncomingImageOnSight: Bool
    /// Whether an image fills the frame it is given, cropped, as a tile of a grid does, rather than being shown whole.
    private let fillsFrame: Bool
    /// The encrypted file the attachment shares (XEP-0454), which is decrypted here and never handed to a browser.
    private let encryptedFile: EncryptedFileLink?
    @State private var showQuickLook = false
    @State private var showSheet = false
    @State private var isHovering = false
    /// Where an encrypted file opened from this card was saved.
    @State private var savedEncryptedFileURL: URL?
    @State private var isOpeningEncryptedFile = false
    @State private var encryptedFileFailure: String?

    /// `isInEncryptedMessage` says whether the message holding the attachment came encrypted. Only such a message can
    /// share an encrypted file: the same link sent in the clear is inert, since the server could read its key.
    init(
        attachment: Attachment, isOutgoing: Bool, loadsIncomingImageOnSight: Bool, isInEncryptedMessage: Bool, fillsFrame: Bool = false
    ) {
        self.attachment = attachment
        self.isOutgoing = isOutgoing
        self.loadsIncomingImageOnSight = loadsIncomingImageOnSight
        self.fillsFrame = fillsFrame
        self.encryptedFile = isInEncryptedMessage ? EncryptedFileLink(link: attachment.url) : nil
    }

    /// Your own image is a link you chose, so fetching it tells nobody anything new.
    private var showsRemoteImage: Bool {
        isOutgoing || loadsIncomingImageOnSight || remoteImageConsent.isRequested(attachment.id)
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
            if localFileURL != nil || encryptedFile != nil {
                QuickLookPreview(fileURL: localFileURL ?? savedEncryptedFileURL, isPresented: $showQuickLook)
            }
        }
        .onHover { isHovering = $0 }
        .sheet(isPresented: $showSheet) {
            ImagePreviewSheet(attachment: attachment, decryptedImage: decryptedImage)
        }
        .containerAccessibilityIdentifier("attachment-view")
    }

    /// A saved file opens the system Quick Look panel. A remote image that is not shown yet is fetched by the first
    /// tap, and one that is shown opens the in-app sheet. An encrypted image opens the sheet once it is decrypted, and
    /// a tap on one that failed tries again.
    private func openPreview() {
        if localFileURL != nil {
            showQuickLook = true
        } else if attachment.isImage, let encryptedFile {
            if !showsRemoteImage {
                remoteImageConsent.request(attachment.id)
            } else if decryptedImage != nil {
                showSheet = true
            } else if case .failed = remoteImageConsent.encryptedImage(attachment.id) {
                Task { await loadEncryptedImage(encryptedFile) }
            }
        } else if attachment.isImage, attachment.remoteURL != nil, !showsRemoteImage {
            remoteImageConsent.request(attachment.id)
        } else if attachment.isImage {
            showSheet = true
        }
    }

    private var imageAttachment: some View {
        Group {
            if fillsFrame {
                Color.clear
                    .overlay {
                        if let localFileURL {
                            filledLocalImage(localFileURL)
                        } else {
                            remoteImage
                        }
                    }
                    .clipped()
                    // A cropped image still takes clicks where it spills over, which would land on the next tile.
                    .contentShape(.rect)
                    .task(id: showsRemoteImage) { await loadEncryptedImageIfShown() }
            } else if let localFileURL {
                localImage(localFileURL)
                    // Aligned to the message's own side: the cap is a maximum, so a smaller image would otherwise
                    // float in the middle of the capped frame.
                    .frame(maxWidth: Self.maxImageSize, maxHeight: Self.maxImageSize, alignment: isOutgoing ? .trailing : .leading)
            } else {
                // One frame whatever a remote image's state, so its row keeps its height while the image waits for
                // a click, loads, or fails. The image has no size to read until it has loaded.
                Color.clear
                    .aspectRatio(4 / 3, contentMode: .fit)
                    .frame(maxWidth: Self.maxImageSize)
                    .overlay { remoteImage }
                    .task(id: showsRemoteImage) { await loadEncryptedImageIfShown() }
            }
        }
        // A grid rounds its own outer corners.
        .clipShape(.rect(cornerRadius: fillsFrame ? 0 : 8))
        .onTapGesture { openPreview() }
        .overlay(alignment: .topTrailing) {
            if let localFileURL, isHovering {
                revealButton(localFileURL)
                    .padding(6)
            }
        }
    }

    @ViewBuilder
    private var remoteImage: some View {
        if encryptedFile != nil {
            encryptedImage
        } else if let imageURL = attachment.remoteURL {
            // Rendering a peer's URL on sight would fetch it, telling the sender the recipient's address and the
            // moment they read the message, so unless told otherwise the viewer asks first.
            if showsRemoteImage {
                AsyncImage(url: imageURL) { phase in
                    switch phase {
                    case let .success(image):
                        image
                            .resizable()
                            .scaledToFill()
                            .accessibilityLabel(attachment.displayFileName)
                    case .failure:
                        imagePlaceholder(systemName: "photo.badge.exclamationmark")
                    case .empty:
                        imagePlaceholder(systemName: "photo")
                            .overlay { ProgressView() }
                    @unknown default:
                        imagePlaceholder(systemName: "photo")
                    }
                }
            } else {
                imagePlaceholder(systemName: "photo.badge.arrow.down")
                    .accessibilityIdentifier("attachment-load-image")
            }
        } else {
            imagePlaceholder(systemName: "photo")
        }
    }

    /// An encrypted image, shown from the bytes decrypted in memory under the same consent as a remote image. It is
    /// never written to disk to be shown.
    @ViewBuilder
    private var encryptedImage: some View {
        if showsRemoteImage {
            switch remoteImageConsent.encryptedImage(attachment.id) {
            case let .loaded(decrypted):
                Image(nsImage: decrypted.image)
                    .resizable()
                    .scaledToFill()
                    .accessibilityLabel(attachment.displayFileName)
            case .failed:
                imagePlaceholder(systemName: "photo.badge.exclamationmark")
            case .loading, nil:
                imagePlaceholder(systemName: "photo")
                    .overlay { ProgressView() }
            }
        } else {
            imagePlaceholder(systemName: "photo.badge.arrow.down")
                .accessibilityIdentifier("attachment-load-image")
        }
    }

    private var decryptedImage: DecryptedImage? {
        guard case let .loaded(decrypted) = remoteImageConsent.encryptedImage(attachment.id) else { return nil }
        return decrypted
    }

    private func loadEncryptedImageIfShown() async {
        guard showsRemoteImage, let encryptedFile else { return }
        await loadEncryptedImage(encryptedFile)
    }

    private func loadEncryptedImage(_ file: EncryptedFileLink) async {
        let service = environment.fileTransferService
        await remoteImageConsent.loadEncryptedImage(attachment.id) { try await service.decryptEncryptedFile(file) }
    }

    /// A saved file is read from disk: `AsyncImage` fetches through URLSession, which does not load `file://` URLs, so
    /// it would show its failure placeholder for every file this app itself saved.
    @ViewBuilder
    private func localImage(_ url: URL) -> some View {
        if let image = NSImage(contentsOf: url) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .alignmentGuide(.imageLeading) { $0[.leading] }
                .messageHoverAnchor()
                .accessibilityLabel(attachment.displayFileName)
                // Bounded by the image's own size as well as the cap, so a small one is shown as it is rather than
                // blown up to fill the frame. A remote image has no size to read until it loads, so it only gets the cap.
                .frame(maxWidth: min(image.size.width, Self.maxImageSize), maxHeight: min(image.size.height, Self.maxImageSize))
        } else {
            // The saved file was moved, deleted, or cannot be decoded.
            imagePlaceholder(systemName: "photo.badge.exclamationmark")
                .frame(minWidth: 120, maxWidth: Self.maxImageSize, minHeight: 80)
                .fixedSize()
        }
    }

    @ViewBuilder
    private func filledLocalImage(_ url: URL) -> some View {
        if let image = NSImage(contentsOf: url) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .accessibilityLabel(attachment.displayFileName)
        } else {
            imagePlaceholder(systemName: "photo.badge.exclamationmark")
        }
    }

    /// Drawn as a bubble of its own, since an image-only message has none around it and a bare icon would float on the
    /// chat background. A tile takes a file card's fill instead. The file's name is all that says what the image is
    /// while it is not shown. Fills the frame it is given.
    private func imagePlaceholder(systemName: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: systemName)
                .font(.largeTitle)

            FileNameText(name: attachment.displayFileName)
                .font(.caption)
        }
        .foregroundStyle(Palette.bubbleText(isOutgoing: isOutgoing).opacity(0.6))
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A tile sits inside the bubble, so it takes a file card's fill to stand apart from it.
        .background(fillsFrame ? Palette.fileCard(isOutgoing: isOutgoing) : Palette.bubble(isOutgoing: isOutgoing), in: .rect(cornerRadius: fillsFrame ? 0 : 8))
    }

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
            if let localFileURL {
                Button {
                    openPreview()
                } label: {
                    fileSummary(showsSymbol: showsSymbol)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("attachment-preview-button")

                // Shown by presence rather than by opacity: an invisible button still takes clicks and still answers
                // to VoiceOver.
                if isHovering {
                    revealButton(localFileURL)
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
                    .disabled(isOpeningEncryptedFile)
                    .tooltip("Open")
                    .accessibilityLabel("Open")
                    .accessibilityIdentifier("encrypted-file-open-button")
                } else if let remoteURL = attachment.remoteURL {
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

    private var localFileURL: URL? {
        attachment.localFileURL
    }

    private var encryptedFileStatus: String {
        if let encryptedFileFailure { return encryptedFileFailure }
        return isOpeningEncryptedFile ? "Opening…" : "Encrypted file"
    }

    /// Decrypts the file, saves it to the downloads folder and opens it in Quick Look. Nothing is written when it cannot
    /// be decrypted. Once saved, the card opens that copy again.
    private func openEncryptedFile(_ file: EncryptedFileLink) {
        if savedEncryptedFileURL != nil {
            showQuickLook = true
            return
        }
        isOpeningEncryptedFile = true
        encryptedFileFailure = nil
        let service = environment.fileTransferService
        let name = attachment.displayFileName
        Task {
            defer { isOpeningEncryptedFile = false }
            do {
                savedEncryptedFileURL = try await service.saveEncryptedFile(file, named: name)
                showQuickLook = true
            } catch {
                encryptedFileFailure = error.localizedDescription
            }
        }
    }

    private func revealButton(_ url: URL) -> some View {
        Button {
            revealInFinder([url])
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
        guard let mimeType = attachment.mimeType,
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
