import CoreGraphics

/// A moving picture that a view can draw: a camera's, or what the peer sends. The view comes from the media module.
public protocol CallPicture: AnyObject, Sendable {
    /// The size of the last frame in pixels, upright. Nil before the first one.
    var size: CGSize? { get }

    /// `size` and whatever it changes to later, as when the peer turns their phone. Ends with the picture.
    func sizes() -> AsyncStream<CGSize>
}

/// A camera that is on from when it was opened until it is closed, whether anyone sees its picture or not. Nothing turns
/// one on again: the user opens another.
///
/// Its methods return at once, whatever state the camera hardware is in.
public protocol CallCamera: AnyObject, Sendable {
    /// What happens to the camera, for a single reader. Ends once it is closed.
    var events: AsyncStream<CallCameraEvent> { get }

    var picture: any CallPicture { get }

    /// Takes the camera with the id of a `CallCameraDevice`, or the system's choice with `nil`. When that one is not there, the
    /// camera in use goes on, since the user did not mean to show another. Either way the state is `.starting` until
    /// a frame shows what the choice came to.
    func choose(_ id: String?)

    /// Turns the camera off for good. No later frame leaves it, also while the hardware does not respond. Closing twice does
    /// nothing.
    func close()
}

public enum CallCameraEvent: Sendable, Equatable {
    /// The cameras to choose from or the one in use changed. Also sent when they are first known.
    case devicesChanged(CallCameraDevices)
    case stateChanged(CallCameraState)
}

public enum CallCameraState: Sendable {
    /// No frame of the chosen camera has arrived yet. After another choice, frames of the camera before can still come.
    case starting
    case running
    /// The camera did not start in time or stopped responding. It may come back, for example after another one is chosen.
    case failed
    /// The camera in use went away, or there is none. No other takes the place of one that went away before the user chooses
    /// it, since it would show what they did not mean to. Where there was none, the first one to appear is taken.
    case missing
}

public struct CallCameraDevice: Sendable, Hashable, Identifiable {
    /// Stays the same when the camera is connected again.
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct CallCameraDevices: Sendable, Hashable {
    public let cameras: [CallCameraDevice]
    /// The camera in use, or `nil` when there is none.
    public let camera: CallCameraDevice?

    public init(cameras: [CallCameraDevice], camera: CallCameraDevice?) {
        self.cameras = cameras
        self.camera = camera
    }
}

/// The user's camera during a call.
public struct CallOwnCamera: Sendable {
    public enum Use: Sendable {
        /// Only the user sees the picture.
        case preview
        /// The user turned the camera on, and the other app has not taken its picture yet. Its user may have to agree.
        case waiting
        /// The peer can see the picture.
        case shown
        /// The camera is on, and the peer sees the user's screen instead of it. Its picture comes back when sharing stops.
        case replaced
    }

    public internal(set) var use = Use.preview
    public internal(set) var state = CallCameraState.starting
    /// Nil until the cameras are known.
    public internal(set) var devices: CallCameraDevices?
    /// What a view of the own picture draws.
    public let picture: any CallPicture

    /// Whether the user turned the camera on for the peer, and no screen takes its place.
    public var isOn: Bool {
        switch use {
        case .preview, .replaced: false
        case .waiting, .shown: true
        }
    }
}

/// Why the peer cannot see what the user wants to show it.
public enum CallVideoRefusal: Sendable, Hashable {
    /// The other app, or its user, does not want a picture.
    case notTaken
    /// The other app cannot show a picture while it sends one.
    case notBothWays
    /// The other app stopped taking the picture.
    case endedByPeer
    /// The chat connection was lost before the other app answered.
    case signallingLost
    /// The media engine could not use the picture with what the other app takes.
    case unusable
}

/// Why the camera went off without the user turning it off.
public enum CallCameraProblem: Sendable, Hashable {
    case refused(CallVideoRefusal)
    /// The camera was disconnected.
    case cameraMissing

    public var text: String {
        switch self {
        case .refused(.notTaken): "The other app did not take your video"
        case .refused(.notBothWays): "The other app cannot show your video while it sends its own"
        case .refused(.endedByPeer): "The other app stopped your video"
        case .refused(.signallingLost): "The connection was lost before the other app took your video"
        case .refused(.unusable): "Your video does not work with the other app"
        case .cameraMissing: "Your camera was disconnected"
        }
    }
}
