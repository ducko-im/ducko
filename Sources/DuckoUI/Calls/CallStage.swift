import DuckoCore
import SwiftUI

/// The content of the video window: the peer's screen, or else their camera, as large as it goes, and in the corner the user's
/// camera and that of a peer whose screen is shown.
struct CallStage: View {
    private struct SizedPicture {
        let id: ObjectIdentifier
        let size: CGSize
    }

    @Environment(CallVideoModel.self) private var video
    @State private var latest: SizedPicture?
    let call: Call?
    let partnerName: String

    private var picture: (any CallPicture)? {
        call?.peerScreen ?? call?.peerPicture
    }

    private var size: CGSize? {
        guard let picture else { return nil }
        // The last size can still be that of another picture.
        return latest.flatMap { $0.id == ObjectIdentifier(picture) ? $0.size : nil } ?? picture.size
    }

    private var isShowingScreen: Bool {
        call?.peerScreen != nil
    }

    /// The picture stands still while the call reconnects, and is not to pass for a live one.
    private var opacity: Double {
        call?.isReconnecting == true ? 0.4 : 1
    }

    var body: some View {
        Palette.pictureBackground
            .overlay {
                if let picture {
                    video.drawPicture(picture, false)
                        .opacity(opacity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityAddTraits(.isImage)
                        .accessibilityLabel(isShowingScreen ? "Screen of \(partnerName)" : "Video of \(partnerName)")
                        .accessibilityIdentifier(isShowingScreen ? "call-peer-screen" : "call-peer-picture")
                }
            }
            .overlay(alignment: .topTrailing) { corner }
            .background {
                CallWindowShaper(
                    shown: size.map { CallWindowShape(size: $0, isScreen: isShowingScreen) }, isOpen: video.isWindowOpen, onClose: video.windowClosed
                )
            }
            .task(id: picture.map(ObjectIdentifier.init)) {
                guard let picture else { return }
                for await size in picture.sizes() {
                    latest = SizedPicture(id: ObjectIdentifier(picture), size: size)
                }
            }
            .containerAccessibilityIdentifier("call-video")
    }

    private var corner: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if let camera = call?.camera, camera.isOn {
                OwnPictureTile(camera: camera, size: .small)
                    .modifier(FloatingTile())
            }
            if isShowingScreen, let picture = call?.peerPicture {
                Palette.pictureBackground
                    .overlay { video.drawPicture(picture, false).opacity(opacity) }
                    .frame(width: OwnPictureTile.Size.small.dimensions.width, height: OwnPictureTile.Size.small.dimensions.height)
                    .clipShape(.rect(cornerRadius: FloatingTile.cornerRadius))
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isImage)
                    .accessibilityLabel("Video of \(partnerName)")
                    .accessibilityIdentifier("call-peer-picture")
                    .modifier(FloatingTile())
            }
            if let notice = call.flatMap(CallNotice.init), notice.canBeDismissed {
                CallNoticeView(notice: notice, color: .white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Palette.pictureCaptionShade, in: .rect(cornerRadius: FloatingTile.cornerRadius))
                    .frame(maxWidth: 240)
            }
        }
        .padding(12)
    }
}

/// Sets a small picture apart from the large one behind it.
private struct FloatingTile: ViewModifier {
    static let cornerRadius: CGFloat = 9

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: Self.cornerRadius).strokeBorder(.white.opacity(0.25))
            }
            .shadow(color: .black.opacity(0.4), radius: 6, y: 3)
    }
}
