import CoreGraphics
import Dispatch
import ScreenCaptureKit

/// Looks up where a shared display or window is, many times a second. ScreenCaptureKit tells of a window that moves only with
/// a new frame, and nothing has to change in the window for that. The place of a window needs no permission.
final class ScreenPlaceWatch: Sendable {
    enum Target {
        case window(CGWindowID)
        case display(CGDirectDisplayID)
        /// The picker did not say which one it is.
        case unknown

        var windowID: CGWindowID? {
            if case let .window(id) = self { id } else { nil }
        }

        init(_ filter: SCContentFilter) {
            self = if filter.style == .window {
                filter.includedWindows.first.map { .window($0.windowID) } ?? .unknown
            } else {
                filter.includedDisplays.first.map { .display($0.displayID) } ?? .unknown
            }
        }
    }

    enum Place: Equatable {
        /// Nil while it is not on any screen.
        case at(CGRect?)
        case gone
    }

    private static let interval = DispatchTimeInterval.milliseconds(33)

    let target: Target
    private let timer: (any DispatchSourceTimer & Sendable)?

    init(_ target: Target, onChange: @escaping @Sendable (Place) -> Void) {
        self.target = target
        if case .unknown = target {
            self.timer = nil
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "im.ducko.media.screen-place"))
        timer.setEventHandler {
            if let place = Self.look(for: target) { onChange(place) }
        }
        timer.schedule(deadline: .now(), repeating: Self.interval)
        timer.activate()
        self.timer = timer
    }

    deinit {
        timer?.cancel()
    }

    /// The pixels to a point of the display that shows the middle of `frame`.
    static func scale(at frame: CGRect) -> CGFloat? {
        var display = CGDirectDisplayID()
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(CGPoint(x: frame.midX, y: frame.midY), 1, &display, &count) == .success, count > 0,
              let mode = CGDisplayCopyDisplayMode(display), mode.width > 0 else { return nil }
        return CGFloat(mode.pixelWidth) / CGFloat(mode.width)
    }

    static func look(for target: Target) -> Place? {
        switch target {
        case let .window(id):
            // The list for one window leaves it out while it is in the Dock, hidden or on another Space.
            var number = UnsafeRawPointer(bitPattern: UInt(id))
            let ids = withUnsafeMutablePointer(to: &number) { CFArrayCreate(nil, $0, 1, nil) }
            guard let windows = CGWindowListCreateDescriptionFromArray(ids) as? [[CFString: Any]] else { return nil }
            guard let window = windows.first else { return .gone }
            guard window[kCGWindowIsOnscreen] as? Bool == true, let bounds = window[kCGWindowBounds] as? NSDictionary else { return .at(nil) }
            return .at(CGRect(dictionaryRepresentation: bounds))
        case let .display(id):
            return CGDisplayIsOnline(id) == 0 ? .gone : .at(CGDisplayBounds(id))
        case .unknown:
            return nil
        }
    }
}
