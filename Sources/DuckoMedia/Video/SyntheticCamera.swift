import CoreVideo
import DuckoCore
import Foundation
@preconcurrency import WebRTC

/// Cameras that exist in this process only.
struct SyntheticCameras: CameraDirectory {
    private final class Observation: CameraObservation {}

    static let all = [
        CallCameraDevice(id: "synthetic-1", name: "Synthetic Camera"),
        CallCameraDevice(id: "synthetic-2", name: "Second Synthetic Camera"),
        CallCameraDevice(id: phoneID, name: "Synthetic Phone")
    ]
    /// Held upright, so its picture is higher than wide.
    static let phoneID = "synthetic-phone"

    func cameras() -> [CallCameraDevice] {
        Self.all
    }

    func standardCameraID() -> String? {
        Self.all[0].id
    }

    func observeChanges(_: @escaping @Sendable () -> Void) -> any CameraObservation {
        Observation()
    }
}

/// Draws a bright bar that moves to the right over the camera's own color: the first camera's is blue, the others' are
/// orange. A dark square marks the top left corner, so that a picture on its head or mirrored shows.
final class SyntheticCameraUnit: CameraUnit {
    /// Brightness and the two color values, as video has them.
    struct Color {
        let y: UInt8
        let cb: UInt8
        let cr: UInt8

        static let blue = Color(y: 90, cb: 190, cr: 90)
        static let orange = Color(y: 150, cb: 60, cr: 180)
    }

    static let size = (width: 640, height: 360)
    private static let cornerSize = 60
    private static let interval = DispatchTimeInterval.milliseconds(66)

    private let queue = DispatchQueue(label: "im.ducko.media.synthetic-camera")
    private var timer: (any DispatchSourceTimer)?

    func start(_ camera: CallCameraDevice, onFrame: @escaping @Sendable (RTCVideoFrame) -> Void) throws(CameraUnitError) {
        guard let index = SyntheticCameras.all.firstIndex(where: { $0.id == camera.id }) else { throw .notFound }
        let color = index == 0 ? Color.blue : .orange
        let rotation = camera.id == SyntheticCameras.phoneID ? RTCVideoRotation._90 : ._0
        let timer = DispatchSource.makeTimerSource(queue: queue)
        var number = 0
        timer.setEventHandler {
            number += 1
            guard let buffer = Self.draw(color, number: number) else { return }
            onFrame(RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: buffer), rotation: rotation, timeStampNs: RTCVideoFrame.now))
        }
        timer.schedule(deadline: .now(), repeating: Self.interval)
        timer.activate()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
        queue.sync {}
    }

    private static func draw(_ color: Color, number: Int) -> CVPixelBuffer? {
        guard let buffer = CVPixelBuffer.biplanar(width: size.width, height: size.height),
              CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let brightness = CVPixelBufferGetBaseAddressOfPlane(buffer, 0), let colors = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
        let barWidth = 40
        let bar = number * 8 % (size.width - barWidth)
        for row in 0 ..< size.height {
            let line = brightness + row * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            memset(line, Int32(color.y), size.width)
            memset(line + bar, 235, barWidth)
            if row < cornerSize { memset(line, 16, cornerSize) }
        }
        var pattern = [color.cb, color.cr, color.cb, color.cr]
        for row in 0 ..< size.height / 2 {
            memset_pattern4(colors + row * CVPixelBufferGetBytesPerRowOfPlane(buffer, 1), &pattern, size.width)
        }
        return buffer
    }
}
