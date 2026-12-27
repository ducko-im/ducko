import DuckoCore
@preconcurrency import WebRTC

/// The cameras there are. Asking can take as long as any call into the camera hardware, so only `CameraKeeper` does.
protocol CameraDirectory: Sendable {
    func cameras() -> [CallCameraDevice]
    /// The id of the camera the system would take.
    func standardCameraID() -> String?
    /// Calls `onChange` when a camera appears or goes. Ends when the returned observation is released.
    func observeChanges(_ onChange: @escaping @Sendable () -> Void) -> any CameraObservation
}

protocol CameraObservation: AnyObject, Sendable {}

/// Records with one camera. Only `CameraKeeper` calls it, on its queue, and every call can take long or never return.
protocol CameraUnit: AnyObject {
    /// Delivers every frame to `onFrame`, on a thread of its own, until `stop()` returned.
    func start(_ camera: CallCameraDevice, onFrame: @escaping @Sendable (RTCVideoFrame) -> Void) throws(CameraUnitError)
    func stop()
}

enum CameraUnitError: Error {
    case notAllowed
    case notFound
    case refused(String)
}
