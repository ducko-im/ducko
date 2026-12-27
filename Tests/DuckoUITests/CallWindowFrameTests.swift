import CoreGraphics
import Testing
@testable import DuckoUI

struct CallWindowFrameTests {
    private static let screen = CGRect(x: 0, y: 60, width: 1440, height: 800)
    private static let landscape = CGSize(width: 1280, height: 720)
    private static let portrait = CGSize(width: 720, height: 1280)
    private static let barHeight: CGFloat = 40

    private func frame(showing shape: CGSize, at top: CGPoint = CGPoint(x: 700, y: 840), area: CGFloat = 640 * 360, on screen: CGRect = screen) -> CGRect {
        CallWindowFrame.frame(at: top, showing: shape, area: area, barHeight: Self.barHeight, on: screen)
    }

    private func pictureRatio(of frame: CGRect) -> CGFloat {
        frame.width / (frame.height - Self.barHeight)
    }

    @Test(arguments: [landscape, portrait, CGSize(width: 640, height: 480)])
    func `the window has the shape of the picture and keeps its top and its middle`(shape: CGSize) {
        let frame = frame(showing: shape)

        #expect(abs(pictureRatio(of: frame) - shape.width / shape.height) < 0.01)
        #expect(frame.maxY == 840)
        #expect(abs(frame.midX - 700) <= 1)
    }

    /// The title bar's controls need their width whatever the picture's shape.
    @Test(arguments: [CGRect(x: 0, y: 0, width: 1024, height: 560), CGRect(x: -900, y: 0, width: 500, height: 900)], [landscape, portrait])
    func `on a small screen the window stays whole and wide enough for its controls`(screen: CGRect, shape: CGSize) {
        let frame = frame(showing: shape, area: 1200 * 700, on: screen)

        #expect(screen.contains(frame))
        #expect(frame.width >= CallWindowFrame.minPicture.width)
    }

    @Test(arguments: [
        // Room on the right, only on the left, and on neither side.
        (CGRect(x: 100, y: 300, width: 500, height: 450), false), (CGRect(x: 900, y: 300, width: 500, height: 450), false),
        (CGRect(x: 100, y: 80, width: 1240, height: 760), true)
    ])
    func `a new window opens beside the one the user is in where there is room`(window: CGRect, overlaps: Bool) {
        let frame = CallWindowFrame.initial(showing: Self.landscape, area: CallWindowFrame.standardArea, beside: window, on: Self.screen)

        #expect(frame.intersects(window) == overlaps)
        #expect(Self.screen.contains(frame))
    }
}
