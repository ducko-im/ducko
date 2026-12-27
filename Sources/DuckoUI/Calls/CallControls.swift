import DuckoCore
import SwiftUI

/// The one strip of buttons for a call that is placed or runs on this device, in its row in the chat, in its popover and in
/// the title bar of its video window.
struct CallControls: View {
    /// The strip's own width, for what lines up with it.
    static let width: CGFloat = 180

    @Environment(AppEnvironment.self) private var environment
    @Environment(CallVideoModel.self) private var video
    @Environment(\.colorScheme) private var colorScheme
    @State private var preview: CameraPreviewRequest?
    @State private var asksToReplaceCamera = false
    let call: Call
    /// Whether the strip lies on a sent message's bubble, rather than on a received one's or on a window.
    var isOnSentBubble = false
    /// Where the strip's popovers point from.
    var popoverEdge = Edge.bottom
    /// The camera's preview, when another view shows it in place of the popover the strip opens for it.
    var sharedPreview: Binding<CameraPreviewRequest?>?
    /// Asks whether the screen may replace the camera in place of the popover the strip opens for it.
    var askToReplaceCamera: (() -> Void)?
    /// The system asks what to share now, above everything else.
    var onShare: () -> Void = {}

    var body: some View {
        HStack(spacing: 6) {
            audioGroup
            cameraGroup
            shareGroup
            hangUpButton
        }
    }

    private var audioGroup: some View {
        CallControlGroup(fill: call.isMuted ? .silenced : .plain, isOnSentBubble: isOnSentBubble) {
            let label = call.isMuted ? "Unmute" : "Mute"
            Button {
                environment.callService.setMuted(!call.isMuted)
            } label: {
                Image(systemName: call.isMuted ? "mic.slash.fill" : "mic.fill")
            }
            .buttonStyle(CallControlButtonStyle(width: 28))
            .tooltip(label)
            .accessibilityLabel(label)
            .accessibilityIdentifier("call-mute")

            Menu {
                CallDevicePickers(devices: call.audioDevices)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .accessibilityLabel("Microphone and Speaker")
            }
            .menuStyle(.button)
            .buttonStyle(CallControlButtonStyle(width: 18))
            .menuIndicator(.hidden)
            .fixedSize()
            // Until the devices are known, the menu could only leave out the one that is chosen.
            .disabled(call.audioDevices == nil)
            .tooltip("Microphone and Speaker")
            .accessibilityIdentifier("call-audio-devices")
        }
    }

    private var cameraGroup: some View {
        let state = environment.callService.cameraButtonState(in: call)
        return CallControlGroup(fill: state.isOn ? .sending : .plain, isOnSentBubble: isOnSentBubble) {
            Button {
                if state.isOn {
                    environment.callService.closeCamera()
                } else {
                    requestPreview()
                }
            } label: {
                Image(systemName: state.isOn ? "video.fill" : "video.slash.fill")
            }
            .buttonStyle(CallControlButtonStyle(width: 28))
            .help(state.obstacle ?? state.label)
            .accessibilityHint(Text(verbatim: state.obstacle ?? ""))
            .accessibilityLabel(state.label)
            .accessibilityIdentifier("call-camera")

            cameraChooser(isOn: state.isOn)
                .buttonStyle(CallControlButtonStyle(width: 18))
                .tooltip("Camera")
                .accessibilityIdentifier("call-camera-devices")
        }
        .disabled(!state.isEnabled)
        .popover(item: $preview, arrowEdge: popoverEdge) { request in
            popoverContent(CameraPreview(request: request) { $preview.end(request) })
        }
    }

    /// While the camera is off, the user chooses one where they see its picture.
    @ContentBuilder
    private func cameraChooser(isOn: Bool) -> some View {
        let label = Image(systemName: "chevron.down")
            .font(.system(size: 9, weight: .semibold))
            .accessibilityLabel("Camera")
        if isOn {
            Menu {
                CameraPicker(devices: call.camera?.devices)
                    .pickerStyle(.inline)
            } label: {
                label
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .fixedSize()
        } else {
            Button(action: requestPreview) { label }
        }
    }

    private func requestPreview() {
        Task {
            // macOS asks before the preview opens, since its question would close a popover.
            let request = await CameraPreviewRequest(isAllowed: environment.callService.requestCameraAccess())
            let shown = sharedPreview ?? $preview
            // The second click of a double click finds the preview open.
            guard environment.callService.current?.id == call.id, shown.wrappedValue == nil else { return }
            shown.wrappedValue = request
        }
    }

    private var shareGroup: some View {
        let state = environment.callService.screenButtonState(in: call)
        return CallControlGroup(fill: state.isOn ? .sending : .plain, isOnSentBubble: isOnSentBubble) {
            Button {
                switch video.pressShareButton() {
                case .asking: onShare()
                case .needsAgreement:
                    if let askToReplaceCamera { askToReplaceCamera() } else { asksToReplaceCamera = true }
                case .stopped, .ignored: break
                }
            } label: {
                Image(systemName: "rectangle.inset.filled.and.person.filled")
                    .opacity(state.isChoosing ? 0 : 1)
                    .overlay {
                        if state.isChoosing {
                            ProgressView()
                                .controlSize(.mini)
                                .environment(\.colorScheme, isOnSentBubble ? .dark : colorScheme)
                                .accessibilityHidden(true)
                        }
                    }
            }
            .buttonStyle(CallControlButtonStyle(width: 32))
            .help(state.obstacle ?? state.label)
            .accessibilityHint(Text(verbatim: state.obstacle ?? ""))
            .accessibilityLabel(state.label)
            .accessibilityValue(Text(verbatim: state.isChoosing ? "In progress" : ""))
            .accessibilityIdentifier("call-share")
        }
        .disabled(!state.isEnabled)
        .popover(isPresented: $asksToReplaceCamera, arrowEdge: popoverEdge) {
            popoverContent(ReplaceCameraQuestion(partnerName: environment.callPartner(of: call).name) { asksToReplaceCamera = false })
        }
    }

    private func popoverContent(_ content: some View) -> some View {
        content
            .padding(CallPopover.padding)
            .frame(width: CallPopover.width)
            // The popover would keep the color of the bubble's text.
            .foregroundStyle(Color.primary)
            // Glass lets the moving picture below through, on which nothing stays readable.
            .presentationBackground(.windowBackground)
    }

    private var hangUpButton: some View {
        Button {
            environment.callService.hangUp(call.id)
        } label: {
            Image(systemName: "phone.down.fill")
                .foregroundStyle(.white)
        }
        .buttonStyle(CallControlButtonStyle(width: 38))
        .background(Palette.hangUpFill, in: .capsule)
        .tooltip("Hang Up")
        .accessibilityLabel("Hang Up")
        .accessibilityIdentifier("call-hang-up")
    }
}

/// What a preview of the camera shows when it opens.
struct CameraPreviewRequest: Identifiable {
    let id = UUID()
    /// Whether macOS lets Ducko use the camera.
    let isAllowed: Bool
}

extension Binding<CameraPreviewRequest?> {
    /// Ends the preview of `request`, which can learn that it left the screen when the next one is already open.
    func end(_ request: CameraPreviewRequest) {
        if wrappedValue?.id == request.id { wrappedValue = nil }
    }
}

/// A capsule around a control and the menu beside it. Its fill tells what the control is up to.
private struct CallControlGroup<Content: View>: View {
    enum Fill {
        case plain
        /// The microphone is muted.
        case silenced
        /// The peer gets what the control turns on.
        case sending
    }

    @Environment(\.colorScheme) private var colorScheme
    let fill: Fill
    let isOnSentBubble: Bool
    @ContentBuilder let content: Content

    private var isOnDark: Bool {
        isOnSentBubble || colorScheme == .dark
    }

    private var background: Color {
        switch fill {
        case .plain: Palette.callControlFill(isOnDark: isOnDark)
        case .silenced: Palette.callMutedFill(isOnDark: isOnDark)
        case .sending: isOnSentBubble ? .white : Palette.callSharingFill
        }
    }

    private var foreground: Color {
        switch fill {
        case .plain: Palette.callControlMark(isOnDark: isOnDark)
        case .silenced: Palette.callMutedMark(isOnDark: isOnDark)
        case .sending: isOnSentBubble ? Palette.callSharingFill : .white
        }
    }

    var body: some View {
        HStack(spacing: 0) { content }
            .foregroundStyle(foreground)
            .background(background, in: .capsule)
    }
}

/// A button of the strip: its symbol, with a shade under the pointer.
private struct CallControlButtonStyle: ButtonStyle {
    let width: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        CallControlButton(width: width, isPressed: configuration.isPressed) { configuration.label }
    }
}

private struct CallControlButton<Label: View>: View {
    static var height: CGFloat { 28 }

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false
    let width: CGFloat
    let isPressed: Bool
    @ContentBuilder let label: Label

    private var shade: Double {
        guard isEnabled else { return 0 }
        if isPressed { return 0.24 }
        return isHovered ? 0.12 : 0
    }

    var body: some View {
        label
            .opacity(isEnabled ? 1 : 0.35)
            .frame(width: width, height: Self.height)
            .background(.primary.opacity(shade), in: .capsule)
            .contentShape(.capsule)
            .onHover { isHovered = $0 }
    }
}
