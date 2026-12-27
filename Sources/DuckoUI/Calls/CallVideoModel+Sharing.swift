import DuckoCore

/// The user's own screen. The buttons go through here, so that a click meant to stop sharing never begins it.
extension CallVideoModel {
    enum SharePress {
        case stopped
        /// The system asks the user what to share now.
        case asking
        /// The user first has to agree that the screen takes the place of their camera.
        case needsAgreement
        case ignored
    }

    /// How long after sharing ended a click on the button still means the end: the second one of a double click, or one that was
    /// on its way when sharing ended by itself.
    static let stopGrace: Duration = .seconds(1)

    /// Stops sharing at once, or has the system ask what to share.
    func pressShareButton() -> SharePress {
        guard calls.current?.screen?.isOn != true else {
            calls.stopSharing()
            followCall()
            return .stopped
        }
        if let sharingEnded, sharingEnded.duration(to: .now) < Self.stopGrace { return .ignored }
        do {
            try calls.shareScreen()
            // Without a screen, the button tells what stands in the way.
            return calls.current?.screen == nil ? .ignored : .asking
        } catch {
            return .needsAgreement
        }
    }

    func shareInPlaceOfCamera() {
        try? calls.shareScreen(replacingCamera: true)
    }
}
