import DuckoXMPP
import Foundation

/// The user's camera in the current call. `openCamera()` begins with a picture for the user alone, and only `showCamera()`
/// lets the peer see it. Whatever ends the call or the preview turns the camera off.
public extension CallService {
    /// Whether Ducko may use the camera. Asks the user the first time.
    func requestCameraAccess() async -> Bool {
        await engine?.requestCameraAccess() ?? false
    }

    /// Turns the camera on for the user alone, as a preview, which stays without a picture unless `requestCameraAccess()`
    /// allowed it. Does nothing when a camera is on already, or when `canOpenCamera(in:)` says that none can be.
    func openCamera() {
        guard let engine, let line, let call = call(line.callID), canOpenCamera(in: call), line.camera == nil else { return }
        let camera = engine.openCamera(cameraID)
        line.open(camera) { [weak self] in self?.receive($0, in: call.id) }
        update(call.id) {
            $0.camera = CallOwnCamera(picture: camera.picture)
            $0.cameraProblem = nil
        }
    }

    /// Lets the peer see the picture of the preview, which has to run. Nothing else does.
    func showCamera() {
        guard let line, let camera = line.camera, let call = call(line.callID), canOpenCamera(in: call),
              call.camera?.use == .preview, call.camera?.state == .running else { return }
        update(call.id) { $0.camera?.use = .waiting }
        line.negotiation?.show(camera.picture, as: .camera)
    }

    /// Turns the camera off at once, in the preview and while the peer sees it.
    func closeCamera() {
        guard let line else { return }
        line.closeCamera()
        update(line.callID) { $0.camera = nil }
    }

    /// Takes the camera with the id of a `CallCameraDevice`, or the system's choice with `nil`, for this call and later ones. A
    /// camera that is on switches at once, and goes on when the chosen one is not there.
    func chooseCamera(_ id: String?) {
        preferences.cameraID = id
        line?.camera?.choose(id)
    }

    /// Notes that the user has seen why the camera went off.
    func dismissCameraProblem() {
        guard let line else { return }
        update(line.callID) { $0.cameraProblem = nil }
    }
}

extension CallService {
    private func receive(_ event: CallCameraEvent, in id: UUID) {
        switch event {
        case let .devicesChanged(devices):
            update(id) { $0.camera?.devices = devices }
        case let .stateChanged(state):
            if case .missing = state, let use = call(id)?.camera?.use, use != .preview {
                endCamera(of: id, because: .cameraMissing)
            } else {
                update(id) { $0.camera?.state = state }
            }
        }
    }

    private func endCamera(of id: UUID, because problem: CallCameraProblem) {
        line(of: id)?.closeCamera()
        update(id) {
            $0.camera = nil
            $0.cameraProblem = problem
        }
    }

    /// Takes what the negotiation reports about the pictures of the call `id`.
    func videoChanged(_ change: CallVideoChange, in id: UUID) {
        switch change {
        case .agreed:
            update(id) { $0.hasVideo = true }
        case .shown(.camera):
            update(id) { $0.camera?.use = .shown }
            noteVideo(in: id)
        case .shown(.screen):
            update(id) { $0.screen?.use = .shown }
        case let .refused(.camera, refusal):
            endCamera(of: id, because: .refused(refusal))
        case let .refused(.screen, refusal):
            endScreen(of: id, because: .refused(refusal))
        case let .peerPicture(.camera, picture):
            update(id) { $0.peerPicture = picture }
            if picture != nil { noteVideo(in: id) }
        case let .peerPicture(.screen, picture):
            update(id) { $0.peerScreen = picture }
        }
    }

    /// From the first picture of a camera on, whoever sends it, an audio call is a video call.
    private func noteVideo(in id: UUID) {
        guard let call = call(id), !call.media.contains(.video) else { return }
        update(id) { $0.media.append(.video) }
        report(.becameVideo, of: id)
    }
}
