import AppKit
import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct FileNameTextTests {
    @Test(arguments: [
        ("Budget.numbers", ".numbers"), ("archive.tar.gz", ".gz"), ("עברית.pdf", ".pdf"), ("photos/a.png", ".png"),
        ("invoice\u{202E}fdp.exe", ".exe"),
        // No extension.
        ("", ""), ("README", ""), (".gitignore", ""), ("notes.", ""), ("Dr. Smith", ""), ("photos.old/README", ""), ("a.pdf/", ""),
        ("a.\u{202E}fdp", ""),
        // Twelve characters still count as an extension.
        ("a.abcdefghijkl", ".abcdefghijkl"), ("a.abcdefghijklm", "")
    ])
    func `a name is split before its extension`(name: String, fileExtension: String) {
        let parts = FileNameText.split(name)

        #expect(parts.fileExtension == fileExtension)
        #expect(parts.stem + parts.fileExtension == name)
    }

    private nonisolated static let longStem = String(repeating: "Ground floor plan ", count: 6)

    /// The width is what a file card in the narrowest chat leaves its name.
    @Test(arguments: [
        "\(longStem)", ".\(longStem)", "\(longStem).", "\(longStem).pdf", "\(longStem).numbers", "\(longStem).WWWWWWWWWWWW",
        "a.\(String(repeating: "m", count: 80))", "\(longStem)\nfinal\nversion.pdf", ".pdf"
    ])
    func `any name fits 59 points on one line`(name: String) {
        let size = Self.size(of: FileNameText(name: name), width: 59)

        #expect(size.width <= 59)
        #expect(size.height == Self.size(of: Text(verbatim: "Plan.pdf").fixedSize(), width: 400).height)
    }

    @Test func `a name with a line break shows on one line in full`() {
        let broken = Self.size(of: FileNameText(name: "Ground floor\nplan.pdf"), width: 400)

        #expect(broken == Self.size(of: FileNameText(name: "Ground floor plan.pdf"), width: 400))
    }

    /// The middle cut on its own would show "…mbers" here.
    @Test(arguments: [".pdf", ".numbers"])
    func `a cut name still shows its whole extension`(fileExtension: String) throws {
        let whole = Text(verbatim: fileExtension)
        let width = Self.size(of: whole.fixedSize(), width: 400).width

        let cut = try Self.trailingPixels(of: FileNameText(name: Self.longStem + fileExtension), width: width - 1)

        #expect(try cut == Self.trailingPixels(of: whole, width: width - 1))
        #expect(try cut != Self.trailingPixels(of: Text(verbatim: Self.longStem + fileExtension).lineLimit(1).truncationMode(.middle), width: width - 1))
    }

    private static func size(of view: some View, width: CGFloat) -> CGSize {
        NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 2000))
    }

    /// The last `width` points of `view` as drawn at the end of 80 points.
    private static func trailingPixels(of view: some View, width: CGFloat) throws -> Picture {
        let image = try image(of: view.frame(width: 80, height: 20, alignment: .trailing).background(.white))
        let pixels = floor(width * 2)
        return try Picture(#require(image.cropping(to: CGRect(x: CGFloat(image.width) - pixels, y: 0, width: pixels, height: CGFloat(image.height)))))
    }
}
