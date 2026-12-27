import DuckoCore
import SwiftUI

/// What the user's camera sees, mirrored as people know themselves, or why it shows nothing.
struct OwnPictureTile: View {
    enum Size {
        /// As wide as a popover of the call leaves room for.
        case regular
        /// In the corner of the video window.
        case small

        /// Given in full, since a menu bar item's popover offers no height, and a shape alone would shrink to nothing there.
        var dimensions: CGSize {
            switch self {
            case .regular: CGSize(width: CallPopover.width - 2 * CallPopover.padding, height: 146)
            case .small: CGSize(width: 128, height: 72)
            }
        }
    }

    @Environment(CallVideoModel.self) private var video
    /// Nil until the camera was opened.
    let camera: CallOwnCamera?
    var size = Size.regular
    /// Why no camera can be turned on.
    var obstacle: String?

    private var cornerRadius: CGFloat {
        size == .small ? 9 : 8
    }

    /// What stands in place of the picture. Nil while the camera runs, and while it starts.
    private var absence: String? {
        if let obstacle { return obstacle }
        guard let camera else { return nil }
        switch camera.state {
        case .starting, .running:
            return nil
        case .failed:
            return size == .small ? "Not responding" : "This camera isn’t responding. Choose another one."
        case .missing:
            if camera.devices?.cameras.isEmpty != false { return "No camera is connected" }
            return "The camera was disconnected. Choose another one."
        }
    }

    private var isRunning: Bool {
        if obstacle == nil, case .running = camera?.state { true } else { false }
    }

    private var isWaiting: Bool {
        if isRunning, video.isWaitingLong, case .waiting = camera?.use { true } else { false }
    }

    private var spokenState: String {
        if let absence { return absence }
        if isWaiting { return "Waiting for the other app" }
        return isRunning ? "On" : "Starting"
    }

    var body: some View {
        Palette.pictureBackground
            .frame(width: size.dimensions.width, height: size.dimensions.height)
            .overlay {
                if isRunning, let camera {
                    video.drawPicture(camera.picture, true)
                } else if let absence {
                    Text(absence)
                        .font(size == .small ? .caption2 : .callout)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(size == .small ? 6 : 16)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .environment(\.colorScheme, .dark)
                }
            }
            .overlay(alignment: .bottom) {
                if isWaiting {
                    Text(size == .small ? "Waiting…" : "Waiting for the other app…")
                        .font(size == .small ? .caption2 : .caption)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 3)
                        .background(Palette.pictureCaptionShade)
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius))
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isImage)
            .accessibilityLabel("Your camera")
            .accessibilityValue(spokenState)
            .accessibilityIdentifier("call-own-picture")
    }
}
