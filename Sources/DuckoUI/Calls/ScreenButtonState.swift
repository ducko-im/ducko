import DuckoCore

/// What the share button of a call does right now, and why it does nothing.
struct ScreenButtonState: Equatable {
    let isOn: Bool
    /// Whether macOS asks the user what to share.
    let isChoosing: Bool
    let isEnabled: Bool
    /// Why nothing can be shared in a call that runs.
    let obstacle: String?

    init(_ call: Call, canShare: Bool, takesVideo: Bool?) {
        self.isOn = call.screen?.isOn == true
        self.isChoosing = call.screen?.isOn == false
        self.isEnabled = isOn || canShare
        if isEnabled {
            self.obstacle = nil
        } else if case .live = call.phase {
            self.obstacle = if takesVideo == false {
                "The other app can’t show a screen"
            } else if call.isDetached {
                "Ducko had to sign in again during this call, so no screen can be shared"
            } else {
                "The screen can be shared once Ducko is back online"
            }
        } else {
            self.obstacle = nil
        }
    }

    var label: String {
        isOn ? "Stop Sharing" : "Share Screen"
    }
}

extension CallService {
    func screenButtonState(in call: Call) -> ScreenButtonState {
        ScreenButtonState(call, canShare: canShareScreen(in: call), takesVideo: takesVideo(call))
    }
}
