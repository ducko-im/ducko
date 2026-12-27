import CoreGraphics

/// The display or window the user shares, from the moment the system asks them which one until it is closed. Nothing opens
/// one again: the user chooses anew.
///
/// Its methods return at once, whatever state the system's capture is in.
public protocol CallScreen: AnyObject, Sendable {
    /// What happens to the screen, for a single reader. Ends with it.
    var events: AsyncStream<CallScreenEvent> { get }

    /// Has no frame before the user has chosen what to share.
    var picture: any CallPicture { get }

    var place: any CallScreenPlace { get }

    /// Stops sharing for good, or takes the question back while the user has not answered it. No later frame leaves it, also
    /// while the system does not respond. Closing twice does nothing.
    func close()
}

/// Where the shared display or window is on the screens of this Mac.
public protocol CallScreenPlace: AnyObject, Sendable {
    /// In points from the top left corner of the main display, with y growing downwards. Nil before the user has chosen, and
    /// while the window is in the Dock or on another Space.
    var frame: CGRect? { get }

    /// The shared window. Nil for a display, and when the system did not say which window it is.
    var windowID: CGWindowID? { get }

    /// `frame` and whatever it changes to later. Ends with the screen.
    func frames() -> AsyncStream<CGRect?>
}

public enum CallScreenEvent: Sendable, Equatable {
    /// The user chose what to share, which they do once at most.
    case chosen(CallScreenKind)
    /// The first frame is there.
    case running
    /// Nothing is captured any more, and nothing more happens. The last event.
    case ended(CallScreenEnding)
}

public enum CallScreenKind: Sendable {
    case display
    case window
}

public enum CallScreenEnding: Sendable {
    /// The user chose nothing, or stopped in the system's own menu.
    case byUser
    /// The window was closed, or the display was disconnected.
    case contentGone
    /// The Mac was locked. The system would go on, behind a screen that no longer tells the user that they share.
    case locked
    /// The system stopped the capture.
    case bySystem
    /// The system let Ducko capture nothing.
    case notAllowed
    /// The picker or the capture did not start.
    case failed
}

/// The user's screen during a call.
public struct CallOwnScreen: Sendable {
    public enum Use: Sendable {
        /// The system asks the user what to share. Nothing is captured.
        case choosing
        /// The user chose, and no frame is there yet.
        case starting
        /// The other app has not taken the picture yet. Its user may have to agree.
        case waiting
        /// The peer can see the picture.
        case shown
    }

    public internal(set) var use = Use.choosing
    /// Nil until the user chose.
    public internal(set) var kind: CallScreenKind?
    /// Whether the other app shows one video at a time, so that the camera cannot be on next to the screen.
    public let replacesCamera: Bool
    public let place: any CallScreenPlace

    /// Whether the user chose something to share.
    public var isOn: Bool {
        switch use {
        case .choosing: false
        case .starting, .waiting, .shown: true
        }
    }
}

/// Why sharing ended or did not begin, when that was not the user's doing.
public enum CallScreenProblem: Sendable, Hashable {
    case refused(CallVideoRefusal)
    case contentGone
    case locked
    case endedBySystem
    case notAllowed
    case notCaptured

    init?(_ ending: CallScreenEnding) {
        switch ending {
        case .byUser: return nil
        case .contentGone: self = .contentGone
        case .locked: self = .locked
        case .bySystem: self = .endedBySystem
        case .notAllowed: self = .notAllowed
        case .failed: self = .notCaptured
        }
    }

    public var text: String {
        switch self {
        case .refused(.notTaken): "The other app did not take your screen"
        case .refused(.notBothWays): "The other app cannot show your screen while it sends video"
        case .refused(.endedByPeer): "The other app stopped showing your screen"
        case .refused(.signallingLost): "The connection was lost before the other app took your screen"
        case .refused(.unusable): "Sharing your screen does not work with the other app"
        case .contentGone: "Sharing ended because the window or display is gone"
        case .locked: "Sharing ended because the Mac was locked"
        case .endedBySystem: "macOS stopped sharing your screen"
        case .notAllowed: "Ducko may not record your screen. Allow it in System Settings > Privacy & Security > Screen & System Audio Recording."
        case .notCaptured: "macOS did not start sharing your screen"
        }
    }
}
