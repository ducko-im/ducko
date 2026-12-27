import DuckoCore

/// What is the matter with the user's camera or screen in a call, which its button alone does not tell.
enum CallNotice: Equatable {
    /// The camera went off by itself.
    case cameraOff(CallCameraProblem)
    /// The user turned the camera on, and it sends no picture.
    case cameraNotResponding
    /// Sharing ended, or did not begin, and not by the user.
    case notSharing(CallScreenProblem)

    init?(_ call: Call) {
        if let problem = call.cameraProblem {
            self = .cameraOff(problem)
        } else if let camera = call.camera, camera.isOn, case .failed = camera.state {
            self = .cameraNotResponding
        } else if let problem = call.screenProblem {
            self = .notSharing(problem)
        } else {
            return nil
        }
    }

    var text: String {
        switch self {
        case let .cameraOff(problem): problem.text
        case .cameraNotResponding: "Your camera isn’t responding. Try another one."
        case let .notSharing(problem): problem.text
        }
    }

    var accessibilityIdentifier: String {
        switch self {
        case .cameraOff, .cameraNotResponding: "call-camera-notice"
        case .notSharing: "call-screen-notice"
        }
    }

    /// Whether the user can put it away. A camera that does not respond goes on being the matter.
    var canBeDismissed: Bool {
        switch self {
        case .cameraOff, .notSharing: true
        case .cameraNotResponding: false
        }
    }
}

extension CallService {
    func dismiss(_ notice: CallNotice) {
        switch notice {
        case .cameraOff: dismissCameraProblem()
        case .notSharing: dismissScreenProblem()
        case .cameraNotResponding: break
        }
    }
}
