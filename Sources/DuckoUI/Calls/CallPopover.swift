import DuckoCore
import SwiftUI

/// The controls of the call that runs on this device, whichever chat it belongs to.
struct CallPopover: View {
    nonisolated static let width: CGFloat = 284
    nonisolated static let padding: CGFloat = 12

    @Environment(AppEnvironment.self) private var environment
    @Environment(CallVideoModel.self) private var video
    /// The camera's preview takes the place of the controls, since a popover does not open another one.
    @State private var preview: CameraPreviewRequest?
    @State private var asksToReplaceCamera = false
    let close: () -> Void

    var body: some View {
        if let call = environment.callService.current, let status = CallStatus(call) {
            let partner = environment.callPartner(of: call)
            VStack(spacing: 10) {
                HStack(spacing: 9) {
                    AvatarView(imageData: partner.avatarData, name: partner.name, address: partner.address)
                        .accessibilityHidden(true)
                    Text(partner.name)
                        .font(.headline)
                        .singleLine()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if call.isPeerShowing {
                        ShowVideoButton(onShow: close)
                    }
                }

                if let request = preview {
                    CameraPreview(request: request) { $preview.end(request) }
                } else if asksToReplaceCamera {
                    ReplaceCameraQuestion(partnerName: partner.name, close: { asksToReplaceCamera = false }, onShare: close)
                        .background {
                            // A menu bar item's popover keeps its state while it is closed.
                            OnScreenObserver { isOnScreen in
                                if !isOnScreen { asksToReplaceCamera = false }
                            }
                        }
                } else {
                    controls(of: call)
                }

                if status == .noAudio {
                    Text("Audio isn’t working. Try another microphone or speaker.")
                        .font(.caption)
                        .foregroundStyle(Palette.callWarningText(isOutgoing: false))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("call-audio-trouble")
                }
            }
            .padding(Self.padding)
            .frame(width: Self.width)
            .containerAccessibilityIdentifier("call-popover")
        }
    }

    @ContentBuilder
    private func controls(of call: Call) -> some View {
        // The video window shows it while it is open.
        if let camera = call.camera, camera.isOn, !video.isWindowOpen {
            OwnPictureTile(camera: camera)
        }

        CallControls(call: call, sharedPreview: $preview, askToReplaceCamera: { asksToReplaceCamera = true }, onShare: close)

        if case .waiting = call.screen?.use, video.isWaitingLong {
            Text("Waiting for the other app…")
                .font(.caption)
                .accessibilityIdentifier("call-share-waiting")
        }

        // A camera that does not respond says so in place of its picture.
        if let notice = CallNotice(call), notice.canBeDismissed {
            CallNoticeView(notice: notice, color: Palette.callWarningText(isOutgoing: false))
                .background {
                    // The user opened the popover to learn what is the matter, and has seen it.
                    OnScreenObserver { isOnScreen in
                        if !isOnScreen { environment.callService.dismiss(notice) }
                    }
                }
        }
    }
}

/// The popover of the call's item in the menu bar, which closes with the call.
public struct CallMenuBarPopover: View {
    let model: CallMenuBarModel

    public init(model: CallMenuBarModel) {
        self.model = model
    }

    public var body: some View {
        CallPopover(close: model.closePopover)
            // The popover's glass lets the moving picture below through, on which nothing stays readable.
            .background(.windowBackground)
            .background { WindowReader { model.popover = $0 } }
    }
}

/// Tells which window it is in.
private struct WindowReader: NSViewRepresentable {
    let onChange: (NSWindow) -> Void

    func makeNSView(context _: Context) -> WindowReaderView {
        WindowReaderView()
    }

    func updateNSView(_ view: WindowReaderView, context _: Context) {
        view.onChange = onChange
    }
}

private final class WindowReaderView: NSView {
    var onChange: (NSWindow) -> Void = { _ in }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window { onChange(window) }
    }
}
