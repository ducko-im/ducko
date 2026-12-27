import CoreGraphics
import DuckoCore
import Synchronization

/// A picture of a camera or a screen, which stands for its frames.
public final class ScriptedPicture: CallPicture {
    public let size: CGSize? = CGSize(width: 640, height: 360)
    private let hasClosed = Mutex(false)

    public init() {}

    /// Whether the camera or screen it belongs to is off.
    public var isClosed: Bool {
        hasClosed.withLock(\.self)
    }

    public func close() {
        hasClosed.withLock { $0 = true }
    }

    public func sizes() -> AsyncStream<CGSize> {
        AsyncStream { $0.finish() }
    }
}

/// A screen the test chooses for the user.
public final class ScriptedScreen: CallScreen, CallScreenPlace {
    public let events: AsyncStream<CallScreenEvent>
    public let frame: CGRect? = nil
    public let windowID: CGWindowID? = nil
    private let continuation: AsyncStream<CallScreenEvent>.Continuation
    private let scripted = ScriptedPicture()

    public init() {
        (self.events, self.continuation) = AsyncStream.makeStream()
    }

    public var picture: any CallPicture {
        scripted
    }

    public var isClosed: Bool {
        scripted.isClosed
    }

    public var place: any CallScreenPlace {
        self
    }

    public func frames() -> AsyncStream<CGRect?> {
        AsyncStream { $0.finish() }
    }

    public func emit(_ events: CallScreenEvent...) {
        events.forEach { continuation.yield($0) }
    }

    public func close() {
        scripted.close()
        continuation.finish()
    }
}

/// A camera without hardware, which a test makes run, fail or go away.
public final class ScriptedCamera: CallCamera {
    public static let devices = [CallCameraDevice(id: "first", name: "First"), CallCameraDevice(id: "second", name: "Second")]

    public let events: AsyncStream<CallCameraEvent>
    private let continuation: AsyncStream<CallCameraEvent>.Continuation
    private let scripted = ScriptedPicture()
    private let chosen = Mutex<String?>(nil)

    public init(id: String?) {
        (self.events, self.continuation) = AsyncStream.makeStream()
        choose(id)
    }

    public var picture: any CallPicture {
        scripted
    }

    public var isClosed: Bool {
        scripted.isClosed
    }

    public var id: String? {
        chosen.withLock(\.self)
    }

    public func emit(_ state: CallCameraState) {
        continuation.yield(.stateChanged(state))
    }

    public func choose(_ id: String?) {
        chosen.withLock { $0 = id }
        continuation.yield(.stateChanged(.starting))
        continuation.yield(.devicesChanged(CallCameraDevices(cameras: Self.devices, camera: Self.devices.first { $0.id == id } ?? Self.devices[0])))
    }

    public func close() {
        scripted.close()
        continuation.finish()
    }
}
