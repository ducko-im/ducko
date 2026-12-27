import CoreGraphics
import Testing
@testable import DuckoUI

struct CallWindowFittingTests {
    private static let barHeight: CGFloat = 50
    private static let camera = CallWindowShape(size: CGSize(width: 1280, height: 720), isScreen: false)
    private static let phone = CallWindowShape(size: CGSize(width: 720, height: 1280), isScreen: false)
    /// 1000 by 625 points on a display with two pixels to a point.
    private static let screen = CallWindowShape(size: CGSize(width: 2000, height: 1250), isScreen: true)
    private static let start = CGRect(x: 400, y: 300, width: 640, height: 360 + barHeight)

    private var fitting = CallWindowFitting()
    private var window = start

    /// Shows `shape` in the window, and returns whether that moved it.
    @discardableResult
    private mutating func show(_ shape: CallWindowShape, scale: CGFloat = 2) -> Bool {
        let place = CallWindowFitting.Place(window: window, barHeight: Self.barHeight, screen: CGRect(x: 0, y: 0, width: 1728, height: 1080), scale: scale)
        guard let frame = fitting.frame(for: shape, at: place), frame != window else { return false }
        window = frame
        return true
    }

    private var picture: CGSize {
        CGSize(width: window.width, height: window.height - Self.barHeight)
    }

    @Test mutating func `a screen gets a pixel for each of its own, and the window goes back to where it was after it`() {
        show(Self.camera)
        let before = window

        show(Self.screen)
        #expect(picture == CGSize(width: 1000, height: 625))
        #expect(window.maxY == before.maxY)

        show(Self.camera)
        #expect(window == before)
    }

    @Test mutating func `a screen too large for the display is shown whole, in its shape`() {
        show(Self.camera)

        show(Self.screen, scale: 1)

        #expect(CGRect(x: 0, y: 0, width: 1728, height: 1080).contains(window))
        #expect(window.height == 1080)
        #expect(abs(picture.width / picture.height - 1.6) < 0.01)
    }

    @Test mutating func `a window the user resized while it shows a screen keeps that size`() {
        show(Self.camera)
        show(Self.screen)
        window.size.width -= 200

        #expect(!show(CallWindowShape(size: CGSize(width: 1000, height: 1000), isScreen: true)))

        let area = picture.width * picture.height
        show(Self.camera)
        #expect(abs(picture.width * picture.height / area - 1) < 0.01)
    }

    @Test mutating func `a window the user moved meanwhile gets its size back where it is`() {
        show(Self.camera)
        let before = window
        show(Self.screen)
        window.origin.x += 100

        let middle = window.midX
        show(Self.camera)

        #expect(window.size == before.size)
        #expect(abs(window.midX - middle) <= 1)
    }

    @Test mutating func `another screen gives the window its size, and a camera turned meanwhile its shape`() {
        show(Self.camera)
        show(Self.screen)

        show(CallWindowShape(size: CGSize(width: 1600, height: 1200), isScreen: true))
        #expect(picture == CGSize(width: 800, height: 600))

        show(Self.phone)
        #expect(picture.width < picture.height)
        show(Self.camera)
        #expect(window == Self.start)
    }

    /// A window that opens for a screen is created in its size.
    @Test mutating func `a window opened for a screen gets the size of a new one once a camera follows`() {
        window.size = CGSize(width: 1000, height: 625 + Self.barHeight)
        show(Self.screen)

        show(Self.camera)

        #expect(abs(picture.width * picture.height / CallWindowFrame.standardArea - 1) < 0.01)
    }
}
