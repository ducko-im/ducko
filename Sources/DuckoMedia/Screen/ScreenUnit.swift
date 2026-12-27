import CoreGraphics
import DuckoCore
@preconcurrency import WebRTC

/// Asks the user what to share, and captures it. Its methods return at once. What they start can take long or never end, so
/// `SharedScreen` decides what becomes of it.
protocol ScreenUnit: AnyObject, Sendable {
    /// Asks the user, and reports everything from here on to `onEvent`, on any thread.
    func open(onEvent: @escaping @Sendable (ScreenUnitEvent) -> Void)

    /// Captures what the user chose, in frames of `size`. Called again when that changes.
    func capture(in size: ScreenSize)

    /// Stops the capture, and takes the question back when it is still open.
    func close()
}

enum ScreenUnitEvent: Sendable {
    /// The user chose what to share. Comes once at most, and before any frame.
    case chosen(ScreenContent)
    case frame(RTCVideoFrame)
    /// What is captured has another size now, in pixels.
    case resized(CGSize)
    /// Where it is now, as `CallScreenPlace` has it.
    case moved(CGRect?)
    /// The user chose nothing, or the capture is over.
    case ended(CallScreenEnding)
}

/// What the user chose to share.
struct ScreenContent {
    let kind: CallScreenKind
    /// In pixels.
    let size: CGSize
    let frame: CGRect?
    let windowID: CGWindowID?
}

/// The size of the frames that show a screen: that of the content in pixels, scaled down to what the codecs take.
struct ScreenSize: Hashable {
    static let maxWidth = 3840
    /// A frame of H.264 at level 5.2 has at most so many blocks of 16 by 16 pixels. The hardware encodes nothing beyond that,
    /// and reports no error.
    private static let maxBlockCount = 36864

    let width: Int
    let height: Int

    init(fitting content: CGSize) {
        let size = (width: max(content.width, 2), height: max(content.height, 2))
        var scale = min(1, Double(Self.maxWidth) / size.width)
        // The color has half the resolution, which takes even numbers.
        func even(_ length: Double) -> Int {
            max(2, Int((length * scale).rounded()) / 2 * 2)
        }
        while (even(size.width) + 15) / 16 * ((even(size.height) + 15) / 16) > Self.maxBlockCount {
            scale *= 0.995
        }
        self.width = even(size.width)
        self.height = even(size.height)
    }

    /// Whether the difference is no more than rounding makes.
    func isClose(to other: ScreenSize) -> Bool {
        abs(width - other.width) <= 2 && abs(height - other.height) <= 2
    }
}
