import DuckoXMPP
import Foundation

/// The user's screen in the current call. The system asks the user what to share, and the peer sees nothing but that.
/// Whatever ends the call ends sharing.
public extension CallService {
    /// Whether the user can share a screen in `call` now. The other app may still not take its picture.
    func canShareScreen(in call: Call) -> Bool {
        canAddMedia(to: call) && takesVideo(call) != false
    }

    /// Whether sharing would take the camera, which is on, out of `call`, since the other app shows one video at a time.
    func screenWouldReplaceCamera(in call: Call) -> Bool {
        call.camera?.isOn == true && showsOneVideo(call)
    }

    /// Has the system ask the user which display or window to share, and shares it once they chose. Called again before that,
    /// it asks anew. Does nothing while the user shares, since `stopSharing()` comes first, or when `canShareScreen(in:)`
    /// says that they cannot.
    ///
    /// Where sharing would replace a camera that is on, this throws `CallError.screenReplacesCamera` unless
    /// `replacingCamera` says that the user agreed.
    func shareScreen(replacingCamera: Bool = false) throws {
        guard let engine, let line, let call = call(line.callID), canShareScreen(in: call), call.screen?.isOn != true else { return }
        guard replacingCamera || !screenWouldReplaceCamera(in: call) else { throw CallError.screenReplacesCamera }
        let replacesCamera = showsOneVideo(call)
        // The preview could no longer be turned on.
        if replacesCamera, call.camera?.isOn != true { closeCamera() }
        let screen = engine.openScreen()
        line.open(screen) { [weak self] in self?.receive($0, in: call.id) }
        update(call.id) {
            $0.screen = CallOwnScreen(replacesCamera: replacesCamera, place: screen.place)
            $0.screenProblem = nil
        }
    }

    /// Stops sharing at once, also while the system still asks what to share. A camera that the screen replaced is shown again.
    func stopSharing() {
        guard let line else { return }
        closeScreen(on: line)
    }

    /// Notes that the user has seen why sharing ended.
    func dismissScreenProblem() {
        guard let line else { return }
        update(line.callID) { $0.screenProblem = nil }
    }
}

extension CallService {
    /// Whether the other app shows one video at a time in `call`, as any does that did not say otherwise.
    private func showsOneVideo(_ call: Call) -> Bool {
        (line(of: call.id)?.negotiation?.videoLimit ?? 1) == 1
    }

    /// Whether the device the call `id` is connected to is known to show a camera and a screen next to each other.
    func takesTwoVideos(_ id: UUID) -> Bool {
        guard let call = call(id), let device = call.peerDevice else { return false }
        return accounts?.takesTwoVideos(device, accountID: call.accountID) == true
    }

    private func receive(_ event: CallScreenEvent, in id: UUID) {
        guard let line = line(of: id), let screen = line.screen else { return }
        switch event {
        case let .chosen(kind):
            update(id) {
                $0.screen?.kind = kind
                $0.screen?.use = .starting
            }
        case .running:
            guard let replacesCamera = call(id)?.screen?.replacesCamera else { return }
            update(id) {
                $0.screen?.use = .waiting
                if replacesCamera, $0.camera != nil { $0.camera?.use = .replaced }
            }
            line.negotiation?.show(screen.picture, as: .screen, replacingCamera: replacesCamera)
        case let .ended(ending):
            endScreen(of: id, because: CallScreenProblem(ending))
        }
    }

    func endScreen(of id: UUID, because problem: CallScreenProblem?) {
        guard let line = line(of: id) else { return }
        closeScreen(on: line)
        update(id) { $0.screenProblem = problem }
    }

    private func closeScreen(on line: CallLine) {
        line.closeScreen()
        update(line.callID) {
            $0.screen = nil
            // The peer has not taken a video yet that the camera could be shown in.
            if case .replaced = $0.camera?.use { $0.camera?.use = .waiting }
        }
    }
}
