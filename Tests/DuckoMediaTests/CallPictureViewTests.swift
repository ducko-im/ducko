import CoreVideo
import DuckoTestSupport
import Foundation
import QuartzCore
import Synchronization
import Testing
@preconcurrency import WebRTC
@testable import DuckoMedia

/// A frame's picture as a software decoder leaves it, which the view has to copy. It can hold whoever asks for its size, as
/// `VideoPicture` does before it hands the frame on.
private final class CopiedBuffer: NSObject, RTCVideoFrameBuffer, Sendable {
    private let source: RTCCVPixelBuffer
    private let isHeld: Bool
    private let gate = DispatchSemaphore(value: 0)
    private let state = Mutex((isWaiting: false, copies: 0))

    init(isHeld: Bool = false) throws {
        self.source = try RTCCVPixelBuffer(pixelBuffer: #require(CVPixelBuffer.black(width: 64, height: 36)))
        self.isHeld = isHeld
    }

    var isWaiting: Bool { state.withLock(\.isWaiting) }
    /// How often a view took the picture.
    var copies: Int { state.withLock(\.copies) }

    func letGo() {
        gate.signal()
    }

    var width: Int32 {
        if isHeld {
            state.withLock { $0.isWaiting = true }
            gate.wait()
            gate.signal()
        }
        return source.width
    }

    var height: Int32 { source.height }

    func toI420() -> any RTCI420BufferProtocol {
        state.withLock { $0.copies += 1 }
        return source.toI420()
    }
}

@MainActor
struct CallPictureViewTests {
    private static func picture(turnedBy rotation: RTCVideoRotation) throws -> VideoPicture {
        let picture = VideoPicture()
        let buffer = try #require(CVPixelBuffer.black(width: 64, height: 36))
        picture.show(RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: buffer), rotation: rotation, timeStampNs: RTCVideoFrame.now))
        return picture
    }

    /// Whether the view draws the frames as they are.
    private static func isUpright(_ view: PictureLayerView) throws -> Bool {
        view.layoutSubtreeIfNeeded()
        return try #require(view.layer?.sublayers?.first).affineTransform().isIdentity
    }

    @Test(arguments: [true, false])
    func `a picture after an upright phone's is not turned, also when that one reports its turn late`(isLate: Bool) async throws {
        let view = PictureLayerView()
        view.setFrameSize(CGSize(width: 160, height: 90))
        try view.show(Self.picture(turnedBy: ._90))
        if !isLate {
            try await soon("The phone's picture is not turned") { try Self.isUpright(view) == false }
        }

        try view.show(Self.picture(turnedBy: ._0))

        #expect(try Self.isUpright(view))
        // Runs after the report, which was on its way before.
        await Task { @MainActor in }.value
        #expect(try Self.isUpright(view))
        view.show(nil)
    }

    /// It would stay on the layer until the next picture's first frame.
    @Test func `a frame that is on its way when its picture goes is not drawn any more`() async throws {
        let view = PictureLayerView()
        let picture = VideoPicture()
        view.show(picture)
        let (drawn, late) = try (CopiedBuffer(), CopiedBuffer(isHeld: true))
        picture.show(RTCVideoFrame(buffer: drawn, rotation: ._0, timeStampNs: RTCVideoFrame.now))
        try #require(drawn.copies == 1)
        let delivery = Task {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    picture.show(RTCVideoFrame(buffer: late, rotation: ._0, timeStampNs: RTCVideoFrame.now))
                    continuation.resume()
                }
            }
        }
        try await soon("The frame is not on its way") { late.isWaiting }

        view.show(nil)
        late.letGo()
        await delivery.value

        #expect(late.copies == 0)
    }
}
