import DuckoCore
import SwiftUI

/// Shows the user what their camera sees before anyone else does. The camera is on for as long as this is on screen, and
/// goes on only with Turn On Camera.
struct CameraPreview: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(CallVideoModel.self) private var video
    @Environment(\.openURL) private var openURL
    let request: CameraPreviewRequest
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if request.isAllowed {
                preview
            } else {
                refusal
            }
        }
        .background {
            OnScreenObserver { isOnScreen in
                if !isOnScreen {
                    video.previewDisappeared(request.id)
                    close()
                } else if request.isAllowed {
                    video.previewAppeared(request.id)
                }
            }
            // Another request can take the place of this one in the same view, and each has to leave the screen as it came.
            .id(request.id)
        }
        .containerAccessibilityIdentifier("camera-preview")
    }

    @ContentBuilder
    private var preview: some View {
        let call = environment.callService.current
        let camera = call?.camera
        OwnPictureTile(camera: camera, obstacle: call.flatMap { environment.callService.cameraButtonState(in: $0).obstacle })

        CameraPicker(devices: camera?.devices)
            .pickerStyle(.menu)
            .buttonSizing(.flexible)
            .disabled(camera?.devices == nil)
            .accessibilityIdentifier("camera-preview-devices")

        buttons {
            Button("Turn On Camera") {
                environment.callService.showCamera()
                close()
            }
            .keyboardShortcut(.defaultAction)
            // Nobody is to be shown a picture they have not seen themselves.
            .disabled(!isRunning(camera))
            .accessibilityIdentifier("camera-preview-confirm")
        }
    }

    @ContentBuilder
    private var refusal: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(CameraNotAllowed.title)
                .font(.headline)
            Text(CameraNotAllowed.message)
        }
        .fixedSize(horizontal: false, vertical: true)

        buttons {
            Button(MicrophoneNotAllowed.settingsLabel) {
                if let url = CameraNotAllowed.settingsURL { openURL(url) }
                close()
            }
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("camera-preview-settings")
        }
    }

    private func buttons(@ContentBuilder confirm: () -> some View) -> some View {
        HStack {
            Spacer()
            Button("Not Now", action: close)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("camera-preview-cancel")
            confirm()
        }
    }

    private func isRunning(_ camera: CallOwnCamera?) -> Bool {
        if case .running = camera?.state { true } else { false }
    }
}

enum CameraNotAllowed {
    static let title = "Ducko can’t use the camera"
    static let message = "Allow it in System Settings, under Privacy & Security."
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Camera")
}
