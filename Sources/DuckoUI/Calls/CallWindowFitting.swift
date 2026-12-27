import CoreGraphics

/// What the video window shows large.
struct CallWindowShape: Equatable {
    /// In pixels.
    let size: CGSize
    let isScreen: Bool

    var ratio: CGFloat {
        size.width / size.height
    }
}

/// Decides which frame the video window gets for what it shows, one shape after another. A size the user chose decides how large
/// the next shape gets. A screen gets as many pixels as it has, as far as there is room, and the window goes back to its size
/// after it, unless the user has resized it meanwhile.
struct CallWindowFitting {
    /// Where the window is.
    struct Place {
        let window: CGRect
        /// What the window's title bar takes.
        let barHeight: CGFloat
        /// The part of the display that windows can use.
        let screen: CGRect
        /// The display's pixels to a point.
        let scale: CGFloat

        fileprivate var picture: CGSize {
            CGSize(width: window.width, height: window.height - barHeight)
        }

        fileprivate var top: CGPoint {
            CGPoint(x: window.midX, y: window.maxY)
        }
    }

    /// A frame the window was given, and what it was made from. As long as the user leaves the window alone, the next shape starts
    /// from the same, so that a phone turned there and back leaves the window as it was.
    private struct Given {
        let frame: CGRect
        /// The middle of the top edge.
        let top: CGPoint
        let area: CGFloat
    }

    /// The window as it was before it grew for a screen.
    private struct Before {
        let frame: CGRect
        let picture: CGSize
        let shape: CallWindowShape?
        let given: Given?
    }

    /// A sender that saves bandwidth scales its picture, which can change its shape by a pixel or two.
    private static let tolerance = 0.05

    /// What the window has its frame from.
    private(set) var fitted: CallWindowShape?
    private var given: Given?
    private var before: Before?

    /// The frame for `shape`. Nil when the window stays as it is.
    mutating func frame(for shape: CallWindowShape, at place: Place) -> CGRect? {
        if shape.isScreen { return frame(forScreen: shape, at: place) }
        var place = place
        if let frame = frameAfterScreen(at: place) {
            let before = before
            self.before = nil
            fitted = before?.shape
            given = before?.given.flatMap { $0.frame == frame ? $0 : nil }
            place = Place(window: frame, barHeight: place.barHeight, screen: place.screen, scale: place.scale)
            if isFitted(to: shape) { return frame }
        } else if fitted?.isScreen == true {
            // The user's own size holds where it suits the camera too.
            fitted = CallWindowShape(size: place.picture, isScreen: false)
            given = nil
        }
        if isFitted(to: shape) { return nil }
        fitted = shape
        let start = given.flatMap { $0.frame == place.window ? $0 : nil }
            ?? Given(frame: place.window, top: place.top, area: place.picture.width * place.picture.height)
        return give(shape, area: start.area, from: start.top, at: place)
    }

    private func isFitted(to shape: CallWindowShape) -> Bool {
        fitted.map { abs(shape.ratio / $0.ratio - 1) < Self.tolerance } ?? false
    }

    private mutating func frame(forScreen shape: CallWindowShape, at place: Place) -> CGRect? {
        let previous = (fitted, given)
        if fitted?.isScreen == true {
            // The user's own size holds, whatever the peer shares next.
            guard shape != fitted, given?.frame.size == place.window.size else { return nil }
        }
        fitted = shape
        let frame = give(shape, area: CallWindowFrame.area(ofScreen: shape.size, atScale: place.scale), from: place.top, at: place)
        if previous.0?.isScreen != true {
            // A window that was opened for the screen has its size already, and none to go back to.
            let isGrown = previous.0 == nil && abs(place.window.width / frame.width - 1) < Self.tolerance
            before = isGrown ? nil : Before(frame: place.window, picture: place.picture, shape: previous.0, given: previous.1)
        }
        return frame
    }

    private mutating func give(_ shape: CallWindowShape, area: CGFloat, from top: CGPoint, at place: Place) -> CGRect {
        let frame = CallWindowFrame.frame(at: top, showing: shape.size, area: area, barHeight: place.barHeight, on: place.screen)
        given = Given(frame: frame, top: top, area: area)
        return frame
    }

    /// Where the window goes once the screen is gone. Nil when it shows none, or has a size the user chose for it.
    func frameAfterScreen(at place: Place) -> CGRect? {
        guard fitted?.isScreen == true, let given, given.frame.size == place.window.size else { return nil }
        if let before, given.frame == place.window { return before.frame }
        let picture = before?.picture ?? CGSize(width: 16, height: 9)
        return CallWindowFrame.frame(
            at: place.top, showing: picture, area: before.map { $0.picture.width * $0.picture.height } ?? CallWindowFrame.standardArea,
            barHeight: place.barHeight, on: place.screen
        )
    }
}
