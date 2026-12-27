import AVFoundation
import DuckoCore
@preconcurrency import WebRTC

/// The Mac's cameras, a phone nearby among them.
struct SystemCameras: CameraDirectory {
    func cameras() -> [CallCameraDevice] {
        // Without an entry in its Info.plist, an app gets a phone's camera as a built-in one.
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external], mediaType: .video, position: .unspecified)
            .devices.map { CallCameraDevice(id: $0.uniqueID, name: $0.localizedName) }
    }

    func standardCameraID() -> String? {
        AVCaptureDevice.systemPreferredCamera?.uniqueID
    }

    func observeChanges(_ onChange: @escaping @Sendable () -> Void) -> any CameraObservation {
        SystemCameraObservation(onChange)
    }
}

private final class SystemCameraObservation: CameraObservation {
    private let tasks: [Task<Void, Never>]

    init(_ onChange: @escaping @Sendable () -> Void) {
        self.tasks = [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification].map { name in
            Task {
                for await _ in NotificationCenter.default.notifications(named: name).map({ _ in () }) {
                    onChange()
                }
            }
        }
    }

    deinit {
        tasks.forEach { $0.cancel() }
    }
}

/// Records with AVFoundation, in 1280 by 720 pixels where the camera can.
final class CaptureUnit: CameraUnit {
    private let queue = DispatchQueue(label: "im.ducko.media.camera-frames", qos: .userInteractive)
    private var session: AVCaptureSession?
    // periphery:ignore - Held because the output only has a weak reference to it
    private var receiver: FrameReceiver?

    func start(_ camera: CallCameraDevice, onFrame: @escaping @Sendable (RTCVideoFrame) -> Void) throws(CameraUnitError) {
        // Without this check, a session would ask the user by itself.
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { throw .notAllowed }
        guard let device = AVCaptureDevice(uniqueID: camera.id) else { throw .notFound }
        let session = AVCaptureSession()
        let output = AVCaptureVideoDataOutput()
        let receiver = FrameReceiver(onFrame: onFrame)
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(receiver, queue: queue)
        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            throw .refused(error.localizedDescription)
        }
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw .refused("no input or output")
        }
        session.addInput(input)
        session.addOutput(output)
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        session.commitConfiguration()
        self.session = session
        self.receiver = receiver
        session.startRunning()
        guard session.isRunning else { throw .refused("not running") }
    }

    func stop() {
        session?.stopRunning()
        session = nil
        receiver = nil
    }
}

private final class FrameReceiver: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let onFrame: @Sendable (RTCVideoFrame) -> Void

    init(onFrame: @escaping @Sendable (RTCVideoFrame) -> Void) {
        self.onFrame = onFrame
    }

    func captureOutput(_: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from _: AVCaptureConnection) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        onFrame(RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: buffer), rotation: ._0, timeStampNs: RTCVideoFrame.now))
    }
}
