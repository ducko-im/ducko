import Accelerate
import AVFoundation
import DuckoCore
import os
import SwiftUI
@preconcurrency import WebRTC

/// Draws a picture of a call, whole and centered in its bounds. Each frame goes from the thread it arrives on to the window
/// server, past the main thread, and a camera's or a hardware decoder's without a copy.
public struct CallPictureView: NSViewRepresentable {
    private let picture: any CallPicture
    private let isMirrored: Bool

    /// With `isMirrored`, left and right change places, as people know their own picture from a mirror.
    public init(_ picture: any CallPicture, isMirrored: Bool = false) {
        self.picture = picture
        self.isMirrored = isMirrored
    }

    public func makeNSView(context _: Context) -> PictureLayerView {
        PictureLayerView()
    }

    public func updateNSView(_ view: PictureLayerView, context _: Context) {
        view.isMirrored = isMirrored
        view.show(picture as? VideoPicture)
    }

    public static func dismantleNSView(_ view: PictureLayerView, coordinator _: ()) {
        view.show(nil)
    }
}

public final class PictureLayerView: NSView {
    private let display = AVSampleBufferDisplayLayer()
    private var picture: VideoPicture?
    // periphery:ignore - Held to keep the frames coming
    private var watch: VideoPictureWatch?
    private var writer: PictureWriter?
    /// How far a phone's picture has to be turned to stand upright.
    private var rotation = RTCVideoRotation._0 {
        didSet {
            if rotation != oldValue { needsLayout = true }
        }
    }

    fileprivate var isMirrored = false {
        didSet {
            if isMirrored != oldValue { needsLayout = true }
        }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        display.videoGravity = .resizeAspect
        layer?.addSublayer(display)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override public func layout() {
        super.layout()
        let isOnItsSide = rotation == ._90 || rotation == ._270
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        display.setAffineTransform(.identity)
        display.bounds = CGRect(origin: .zero, size: isOnItsSide ? CGSize(width: bounds.height, height: bounds.width) : bounds.size)
        display.position = CGPoint(x: bounds.midX, y: bounds.midY)
        // The layer's y axis points up, so a clockwise turn is negative.
        let turn = CGAffineTransform(rotationAngle: -CGFloat(rotation.rawValue) * .pi / 180)
        display.setAffineTransform(isMirrored ? turn.concatenating(CGAffineTransform(scaleX: -1, y: 1)) : turn)
        CATransaction.commit()
    }

    func show(_ picture: VideoPicture?) {
        guard picture !== self.picture else { return }
        self.picture = picture
        watch = nil
        writer?.end()
        writer = nil
        rotation = ._0
        display.sampleBufferRenderer.flush(removingDisplayedImage: true)
        guard let picture else { return }
        let writer = PictureWriter(display.sampleBufferRenderer) { [weak self] writer, rotation in
            Task { @MainActor in
                // Can come after another picture took the place of this one.
                guard let self, self.writer === writer else { return }
                self.rotation = rotation
            }
        }
        self.writer = writer
        watch = picture.watch { writer.write($0) }
    }
}

/// Puts frames on a layer, from any thread.
private final class PictureWriter: Sendable {
    private struct State {
        let renderer: AVSampleBufferVideoRenderer
        var rotation = RTCVideoRotation._0
        var pool: (size: CGSize, pool: CVPixelBufferPool)?
        var hasEnded = false
    }

    private let state: OSAllocatedUnfairLock<State>
    private let onRotation: @Sendable (PictureWriter, RTCVideoRotation) -> Void

    init(_ renderer: AVSampleBufferVideoRenderer, onRotation: @escaping @Sendable (PictureWriter, RTCVideoRotation) -> Void) {
        self.state = OSAllocatedUnfairLock(uncheckedState: State(renderer: renderer))
        self.onRotation = onRotation
    }

    func write(_ frame: RTCVideoFrame) {
        let hasTurned = state.withLockUnchecked { state in
            guard !state.hasEnded else { return false }
            if state.renderer.status == .failed { state.renderer.flush() }
            guard state.renderer.isReadyForMoreMediaData, let buffer = Self.buffer(of: frame, from: &state.pool), let sample = Self.sample(of: buffer) else { return false }
            state.renderer.enqueue(sample)
            defer { state.rotation = frame.rotation }
            return state.rotation != frame.rotation
        }
        if hasTurned { onRotation(self, frame.rotation) }
    }

    /// Lets nothing more onto the layer, also of a frame that is on its way here.
    func end() {
        state.withLockUnchecked { $0.hasEnded = true }
    }

    private static func sample(of buffer: CVPixelBuffer) -> CMSampleBuffer? {
        guard let format = try? CMVideoFormatDescription(imageBuffer: buffer),
              let sample = try? CMSampleBuffer(
                  imageBuffer: buffer, formatDescription: format, sampleTiming: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
              ) else { return nil }
        sample.sampleAttachments[0][.displayImmediately] = true
        return sample
    }

    /// The frame as the layer takes it. Only one that a software decoder made has to be copied.
    private static func buffer(of frame: RTCVideoFrame, from pool: inout (size: CGSize, pool: CVPixelBufferPool)?) -> CVPixelBuffer? {
        if let buffer = frame.buffer as? RTCCVPixelBuffer, !buffer.requiresCropping() { return buffer.pixelBuffer }
        let planes = frame.buffer.toI420()
        let size = CGSize(width: Int(planes.width), height: Int(planes.height))
        if pool?.size != size {
            pool = CVPixelBufferPool.biplanar(width: Int(planes.width), height: Int(planes.height)).map { (size, $0) }
        }
        var buffer: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool.pool, &buffer) == kCVReturnSuccess else { return nil }
        buffer.map(planes.copy(into:))
        return buffer
    }
}

private extension CVPixelBufferPool {
    static func biplanar(width: Int, height: Int) -> CVPixelBufferPool? {
        var pool: CVPixelBufferPool?
        let attributes = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ] as CFDictionary
        CVPixelBufferPoolCreate(nil, nil, attributes, &pool)
        return pool
    }
}

extension RTCI420BufferProtocol {
    /// Copies the picture into `buffer`, which has the size of it and the two colors side by side.
    func copy(into buffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let brightness = CVPixelBufferGetBaseAddressOfPlane(buffer, 0), let colors = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return }
        for row in 0 ..< Int(height) {
            memcpy(brightness + row * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), dataY + row * Int(strideY), Int(width))
        }
        func plane(_ data: UnsafePointer<UInt8>, _ stride: Int32) -> vImage_Buffer {
            vImage_Buffer(
                data: UnsafeMutableRawPointer(mutating: data), height: vImagePixelCount(chromaHeight), width: vImagePixelCount(chromaWidth), rowBytes: Int(stride)
            )
        }
        var blue = plane(dataU, strideU)
        var red = plane(dataV, strideV)
        withUnsafePointer(to: &blue) { blue in
            withUnsafePointer(to: &red) { red in
                var planes: [UnsafePointer<vImage_Buffer>?] = [blue, red]
                var channels: [UnsafeMutableRawPointer?] = [colors, colors + 1]
                vImageConvert_PlanarToChunky8(
                    &planes, &channels, 2, 2, vImagePixelCount(chromaWidth), vImagePixelCount(chromaHeight),
                    CVPixelBufferGetBytesPerRowOfPlane(buffer, 1), vImage_Flags(kvImageNoFlags)
                )
            }
        }
    }
}
