import DuckoCore
import Foundation
import os
@preconcurrency import WebRTC

/// Hands the frames of a camera, a screen or the peer to whoever watches. Frames come and go on the threads of their source, and
/// nothing here waits for the main thread.
final class VideoPicture: CallPicture {
    typealias Viewer = @Sendable (RTCVideoFrame) -> Void

    private struct State {
        var viewers: [UUID: Viewer] = [:]
        var latest: RTCVideoFrame?
        var hasEnded = false
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let frameSize = LatestValue<CGSize>()

    var size: CGSize? {
        frameSize.value
    }

    func sizes() -> AsyncStream<CGSize> {
        frameSize.values()
    }

    /// The last frame, until the picture ends.
    var latest: RTCVideoFrame? {
        state.withLockUnchecked { $0.latest }
    }

    func show(_ frame: RTCVideoFrame) {
        let viewers = state.withLockUnchecked { state -> [Viewer]? in
            guard !state.hasEnded else { return nil }
            state.latest = frame
            return Array(state.viewers.values)
        }
        guard let viewers else { return }
        frameSize.set(frame.uprightSize)
        for viewer in viewers {
            viewer(frame)
        }
    }

    /// Calls `viewer` with the last frame and every later one, until the returned watch is released.
    func watch(_ viewer: @escaping Viewer) -> VideoPictureWatch {
        let id = UUID()
        let latest = state.withLockUnchecked { state in
            state.viewers[id] = viewer
            return state.latest
        }
        if let latest { viewer(latest) }
        return VideoPictureWatch(id: id, picture: self)
    }

    fileprivate func unwatch(_ id: UUID) {
        state.withLock { $0.viewers[id] = nil }
    }

    /// Forgets the last frame, and takes no more.
    func end() {
        state.withLock { state in
            state.hasEnded = true
            state.latest = nil
            state.viewers = [:]
        }
        frameSize.end()
    }
}

final class VideoPictureWatch: Sendable {
    private let id: UUID
    private let picture: VideoPicture

    fileprivate init(id: UUID, picture: VideoPicture) {
        self.id = id
        self.picture = picture
    }

    deinit {
        picture.unwatch(id)
    }
}

extension RTCVideoFrame {
    var uprightSize: CGSize {
        switch rotation {
        case ._90, ._270: CGSize(width: Int(height), height: Int(width))
        case ._0, ._180: CGSize(width: Int(width), height: Int(height))
        @unknown default: CGSize(width: Int(width), height: Int(height))
        }
    }

    /// The time WebRTC measures frames with.
    static var now: Int64 {
        Int64(DispatchTime.now().uptimeNanoseconds)
    }
}

/// What the peer sends in one video.
final class PeerPicture: NSObject, RTCVideoRenderer {
    let picture = VideoPicture()
    /// The engine gives a renderer no frames once nobody holds its track.
    private let track: RTCVideoTrack
    private let isAwaited = OSAllocatedUnfairLock(initialState: false)
    private let onArrival: @Sendable () -> Void

    init(track: RTCVideoTrack, onArrival: @escaping @Sendable () -> Void) {
        self.track = track
        self.onArrival = onArrival
        super.init()
        track.add(self)
    }

    /// Reports the next frame.
    func awaitFrame() {
        isAwaited.withLock { $0 = true }
    }

    func end() {
        track.remove(self)
        picture.end()
    }

    func setSize(_: CGSize) {}

    func renderFrame(_ frame: RTCVideoFrame?) {
        guard let frame else { return }
        picture.show(frame)
        let wasAwaited = isAwaited.withLock { isAwaited in
            defer { isAwaited = false }
            return isAwaited
        }
        if wasAwaited { onArrival() }
    }
}
