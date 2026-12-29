import AppKit
import DuckoCore
import SwiftUI

/// The top of a message's bubble that shows the page its text links to: the title, the host a click opens, and the
/// page's picture. It reaches the bubble's edges, and the bubble clips it.
struct LinkPreviewCard: View {
    let preview: LinkPreview
    let isOutgoing: Bool
    /// Drawn beside the host when the bubble shows nothing below the card.
    let metadata: MessageMetadataView?

    @State private var picture: NSImage?

    /// Less than the bubble's own padding, for the card as for the text right below it.
    static let topPadding: CGFloat = 7
    private static let pictureWidth: CGFloat = 60
    private static let pictureSpacing: CGFloat = 10

    private var url: URL? {
        URL(string: preview.url).flatMap { $0.isWebAddress ? $0 : nil }
    }

    private var host: String? {
        url?.host()
    }

    /// Known from the data, so the card keeps its size while the picture is decoded.
    private var hasPicture: Bool {
        preview.imageData != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title = preview.shownTitle {
                Text(title)
                    .font(.callout)
                    .fontWeight(.semibold)
                    .lineLimit(2)
                    .modifier(DrawnOverButton())
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let host {
                    Text(host)
                        .font(.subheadline)
                        .foregroundStyle(Palette.bubbleSecondaryText(isOutgoing: isOutgoing))
                        // The card's tooltip has the host in full. Its end says whose site it is, so its start is cut.
                        .lineLimit(1)
                        .truncationMode(.head)
                        .modifier(DrawnOverButton())
                }

                Spacer(minLength: 0)

                metadata?.fixedSize()
            }
        }
        .padding(.leading, BubbleChrome.horizontalPadding)
        .padding(.trailing, hasPicture ? Self.pictureSpacing + Self.pictureWidth : BubbleChrome.horizontalPadding)
        .padding(.top, Self.topPadding)
        .padding(.bottom, BubbleChrome.verticalPadding)
        .frame(maxWidth: .infinity, minHeight: hasPicture ? Self.pictureWidth : nil, alignment: .leading)
        .overlay(alignment: .trailing) {
            if hasPicture {
                pictureView
                    .modifier(DrawnOverButton())
            }
        }
        .background { openButton }
        .task(id: preview.imageData) {
            picture = preview.imageData.flatMap { AvatarImageDecoder.decode($0, maxPixelSize: LinkPreviewPicture.maxPixelSize) }
        }
    }

    /// Behind the card's content, so that the metadata keeps its own tooltips and stays apart for assistive tech.
    private var openButton: some View {
        Button {
            if let url {
                NSWorkspace.shared.open(url)
            }
        } label: {
            Palette.linkPreviewTint(isOutgoing: isOutgoing)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .tooltip(preview.url)
        .accessibilityLabel([preview.shownTitle, host].compactMap(\.self).joined(separator: ", "))
        .accessibilityIdentifier("link-preview")
    }

    private var pictureView: some View {
        Color.clear
            .frame(width: Self.pictureWidth)
            .overlay {
                if let picture {
                    Image(nsImage: picture)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
    }
}

extension LinkPreview {
    /// The page's title on one line, or nil when it has none to show.
    var shownTitle: String? {
        guard let title = title?.joiningLines.trimmingCharacters(in: .whitespaces), !title.isEmpty else { return nil }
        return title
    }
}

/// Lets clicks through to the button behind, whose label already says what this shows.
private struct DrawnOverButton: ViewModifier {
    func body(content: Content) -> some View {
        content
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
