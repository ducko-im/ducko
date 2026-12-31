import AppKit
import Foundation
import SwiftUI
import Testing

/// What a view draws, pixel by pixel. Two pictures are equal when no color differs by more than a step or two out of 255,
/// since the first drawings of a text in a process can differ from later ones by one.
struct Picture: Equatable {
    private let width: Int
    private let height: Int
    private let components: [UInt8]

    init(_ image: CGImage) throws {
        let bytesPerRow = image.width * 4
        var components = [UInt8](repeating: 0, count: bytesPerRow * image.height)
        let hasDrawn = components.withUnsafeMutableBytes { buffer in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: space,
                bitmapInfo: CGBitmapInfo(alpha: .premultipliedLast)
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        try #require(hasDrawn)
        self.width = image.width
        self.height = image.height
        self.components = components
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.width == rhs.width && lhs.height == rhs.height
            && (lhs.components == rhs.components || lhs.components.indices.allSatisfy { index in
                let (left, right) = (Int(lhs.components[index]), Int(rhs.components[index]))
                return abs(left - right) <= 2
            })
    }
}

/// What `view` draws at two pixels per point. A view's task runs only up to its first suspension before the
/// drawing.
@MainActor
func image(of view: some View) throws -> CGImage {
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    return try #require(renderer.cgImage)
}

/// The PNG file of what `view` draws, two pixels per point.
@MainActor
func pngData(of view: some View) throws -> Data {
    try #require(NSBitmapImageRep(cgImage: image(of: view)).representation(using: .png, properties: [:]))
}

@MainActor
func picture(of view: some View) throws -> Picture {
    try Picture(image(of: view))
}

/// The views of `type` in `view`, itself included. It does not look inside one it found.
@MainActor
func descendants<Found: NSView>(of view: NSView, as type: Found.Type) -> [Found] {
    (view as? Found).map { [$0] } ?? view.subviews.flatMap { descendants(of: $0, as: type) }
}

/// Shows `view` in a window that is never on screen, so it appears, runs its tasks and follows what it observes.
@MainActor
func showInWindow(_ view: some View, size: CGSize = CGSize(width: 400, height: 400)) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: view)
    window.layoutIfNeeded()
    window.displayIfNeeded()
    return window
}
