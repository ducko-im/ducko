import AppKit

/// The burst of the sleeping duck's bubble, drawn over the face the duck wakes up with.
enum BubblePop {
    static let frameDuration = Duration.milliseconds(40)
    private static let frameCount = 8

    /// The bubble's place in the status icons, whose artwork is 1024 units large with its origin at the top left.
    private static let artworkSize: CGFloat = 1024
    private static let center = CGPoint(x: 777, y: 716)
    private static let radius: CGFloat = 172

    private static let dropCount = 9
    private static let dropRotation: CGFloat = 0.3
    private static let dropWidth: CGFloat = 22

    static func frames(over face: CGImage, size: NSSize) -> [NSImage] {
        (0 ..< frameCount).compactMap { index in
            frame(over: face, progress: CGFloat(index) / CGFloat(frameCount)).map { NSImage(cgImage: $0, size: size) }
        }
    }

    private static func frame(over face: CGImage, progress: CGFloat) -> CGImage? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.displayP3),
              let context = CGContext(
                  data: nil, width: face.width, height: face.height, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        context.draw(face, in: CGRect(x: 0, y: 0, width: face.width, height: face.height))
        context.translateBy(x: 0, y: CGFloat(face.height))
        context.scaleBy(x: CGFloat(face.width) / artworkSize, y: -CGFloat(face.height) / artworkSize)

        // The drops fly outward and shrink to nothing.
        let innerRadius = radius * (1 + 0.35 * progress)
        let outerRadius = innerRadius + radius * 0.32 * (1 - progress)
        for drop in 0 ..< dropCount {
            let angle = CGFloat(drop) / CGFloat(dropCount) * 2 * .pi + dropRotation
            context.move(to: CGPoint(x: center.x + innerRadius * cos(angle), y: center.y + innerRadius * sin(angle)))
            context.addLine(to: CGPoint(x: center.x + outerRadius * cos(angle), y: center.y + outerRadius * sin(angle)))
        }
        context.setStrokeColor(.white)
        context.setLineWidth(dropWidth)
        context.setLineCap(.round)
        context.strokePath()
        return context.makeImage()
    }
}
