import DuckoCore

/// What the camera button of a call does right now, and why it does nothing.
struct CameraButtonState: Equatable {
    let isOn: Bool
    let isEnabled: Bool
    /// Why the camera cannot be turned on in a call that runs.
    let obstacle: String?

    init(_ call: Call, canOpen: Bool, takesVideo: Bool?) {
        self.isOn = call.camera?.isOn == true
        self.isEnabled = isOn || canOpen
        if isEnabled {
            self.obstacle = nil
        } else if case .live = call.phase {
            self.obstacle = if call.screen?.replacesCamera == true {
                // Its light stays on meanwhile.
                call.camera == nil
                    ? "The other app shows one video at a time. Stop sharing to turn on the camera."
                    : "The other app shows one video at a time. Your camera comes back when you stop sharing."
            } else if takesVideo == false {
                "The other app can’t take video"
            } else if call.isDetached {
                "Ducko had to sign in again during this call, so no camera can be added"
            } else {
                "The camera can be turned on once Ducko is back online"
            }
        } else {
            self.obstacle = nil
        }
    }

    var label: String {
        isOn ? "Turn Camera Off" : "Turn Camera On"
    }
}

extension CallService {
    func cameraButtonState(in call: Call) -> CameraButtonState {
        CameraButtonState(call, canOpen: canOpenCamera(in: call), takesVideo: takesVideo(call))
    }
}
