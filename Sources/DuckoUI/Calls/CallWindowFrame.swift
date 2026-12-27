import CoreGraphics
import DuckoCore

/// Where the video window goes and how large it is, in the coordinates of AppKit, whose y axis points up. The window has the
/// shape of the picture, so that no black bars show, for as long as the screen and the title bar's controls leave room.
public enum CallWindowFrame {
    /// Leaves room for the call's controls and some of the name in the title bar.
    static let minPicture = CGSize(width: 400, height: 200)
    /// How large the picture is at first. A picture of another shape gets the same area.
    static let standardArea: CGFloat = 540 * 304
    private static let margin: CGFloat = 16
    /// The height of a compact title bar with controls, which a window that does not exist yet cannot tell.
    private static let barHeight: CGFloat = 40

    /// How large a screen of `pixels` is that takes one pixel for each of its own, on a display with `scale` pixels to a point.
    static func area(ofScreen pixels: CGSize, atScale scale: CGFloat) -> CGFloat {
        pixels.width * pixels.height / (scale * scale)
    }

    /// The size to show a picture of `shape` at, about `area` large and no larger than `limit`.
    static func pictureSize(of shape: CGSize, area: CGFloat, within limit: CGSize) -> CGSize {
        guard shape.width > 0, shape.height > 0 else { return minPicture }
        let ratio = shape.width / shape.height
        let smallest = max(minPicture.width, minPicture.height * ratio)
        let largest = min(limit.width, limit.height * ratio)
        let width = max(min(max((area * ratio).squareRoot(), smallest), largest), minPicture.width)
        return CGSize(width: width.rounded(), height: max(min(width / ratio, limit.height), minPicture.height).rounded())
    }

    /// The frame of an open window once it shows a picture of `shape`. The middle of its top edge is at `top`, unless that
    /// would take it off `screen`. `barHeight` is what the title bar takes.
    static func frame(at top: CGPoint, showing shape: CGSize, area: CGFloat, barHeight: CGFloat, on screen: CGRect) -> CGRect {
        let picture = pictureSize(of: shape, area: area, within: CGSize(width: screen.width, height: screen.height - barHeight))
        let size = CGSize(width: picture.width, height: picture.height + barHeight)
        let origin = CGPoint(x: (top.x - size.width / 2).rounded(), y: top.y - size.height)
        return CGRect(origin: origin, size: size).moved(into: screen)
    }

    /// Where a new window of `size` goes: beside the window the user is in, so that neither covers the other, or else into the
    /// top right corner.
    static func place(_ size: CGSize, beside window: CGRect?, on screen: CGRect) -> CGRect {
        let corner = CGRect(x: screen.maxX - margin - size.width, y: screen.maxY - margin - size.height, width: size.width, height: size.height)
        guard let window else { return corner.moved(into: screen) }
        let y = window.maxY - size.height
        let right = CGRect(origin: CGPoint(x: window.maxX + margin, y: y), size: size)
        let left = CGRect(origin: CGPoint(x: window.minX - margin - size.width, y: y), size: size)
        return [right, left].lazy.map { $0.moved(into: screen) }.first { !$0.intersects(window) } ?? corner.moved(into: screen)
    }

    /// Where a new window goes for what `call` shows, on a display with `scale` pixels to a point.
    public static func initial(for call: Call?, atScale scale: CGFloat, beside window: CGRect?, on screen: CGRect) -> CGRect {
        if let pixels = call?.peerScreen?.size {
            initial(showing: pixels, area: area(ofScreen: pixels, atScale: scale), beside: window, on: screen)
        } else {
            initial(showing: call?.peerPicture?.size ?? CGSize(width: 16, height: 9), area: standardArea, beside: window, on: screen)
        }
    }

    static func initial(showing shape: CGSize, area: CGFloat, beside window: CGRect?, on screen: CGRect) -> CGRect {
        let limit = CGSize(width: screen.width, height: screen.height - barHeight)
        let picture = pictureSize(of: shape, area: area, within: limit)
        return place(CGSize(width: picture.width, height: picture.height + barHeight), beside: window, on: screen)
    }
}

private extension CGRect {
    /// Moved as little as it takes to lie within `screen`, with the top left corner first in case it is too large.
    func moved(into screen: CGRect) -> CGRect {
        var origin = origin
        origin.x = max(min(origin.x, screen.maxX - width), screen.minX)
        origin.y = min(max(origin.y, screen.minY), screen.maxY - height)
        return CGRect(origin: origin, size: size)
    }
}
