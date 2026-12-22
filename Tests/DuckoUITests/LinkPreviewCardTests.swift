import AppKit
import DuckoCore
import DuckoTestSupport
import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct LinkPreviewCardTests {
    private static let size = CGSize(width: 264, height: 60)

    private static func card(url: String, imageData: Data? = nil) -> some View {
        LinkPreviewCard(
            preview: LinkPreview(url: url, title: "Ten quiet lakes", imageData: imageData, fetchedAt: Date(timeIntervalSince1970: 1_700_000_000)),
            isOutgoing: false, metadata: nil
        )
        .frame(width: size.width, height: size.height)
    }

    @Test func `the card shows the host of its link, and of the address nothing more`() throws {
        let drawn = { try picture(of: Self.card(url: $0)) }

        #expect(try drawn("https://example.com/lakes") != drawn("https://example.org/lakes"))
        #expect(try drawn("https://example.com/lakes") == drawn("https://example.com/ponds"))
    }

    /// The decoded picture is drawn in a main-actor turn that a parallel run can queue past any `eventually` deadline, so
    /// only the time limit bounds the wait.
    @Test(.timeLimit(.minutes(1)))
    func `the card draws the page's picture at its end once it is decoded`() async throws {
        let window = try showInWindow(Self.card(url: "https://example.com/lakes", imageData: Self.redPNG()), size: Self.size)
        defer { window.close() }
        let content = try #require(window.contentView)

        while try !Self.isRed(in: content, atX: Self.size.width - 30) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(try !Self.isRed(in: content, atX: Self.size.width - 90))
    }

    private static func redPNG() throws -> Data {
        let image = try image(of: Color(red: 1, green: 0, blue: 0).frame(width: 40, height: 40))
        return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    private static func isRed(in view: NSView, atX x: CGFloat) throws -> Bool {
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        let color = try #require(bitmap.colorAt(x: Int(x * scale), y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        return color.redComponent > 0.9 && color.greenComponent < 0.3 && color.blueComponent < 0.3
    }
}
