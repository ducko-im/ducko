import AppKit
import Foundation
import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct ImageGridLayoutTests {
    private let width: CGFloat = 200

    private var side: CGFloat {
        (width - ImageGridLayout.spacing) / 2
    }

    private func isClose(_ a: [CGRect], _ b: [CGRect]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { a, b in
            [a.minX - b.minX, a.minY - b.minY, a.width - b.width, a.height - b.height].allSatisfy { abs($0) < 0.001 }
        }
    }

    @Test func `two tiles stand side by side, square, 3 points apart`() {
        let frames = ImageGridLayout.frames(count: 2, width: width)

        #expect(ImageGridLayout.spacing == 3)
        #expect(isClose(frames, [
            CGRect(x: 0, y: 0, width: side, height: side),
            CGRect(x: side + 3, y: 0, width: side, height: side)
        ]))
    }

    @Test func `with three tiles the first spans its line, and the pair below starts 3 points under it`() {
        let frames = ImageGridLayout.frames(count: 3, width: width)
        let spanHeight = width * 0.575

        #expect(isClose(frames, [
            CGRect(x: 0, y: 0, width: width, height: spanHeight),
            CGRect(x: 0, y: spanHeight + 3, width: side, height: side),
            CGRect(x: side + 3, y: spanHeight + 3, width: side, height: side)
        ]))
    }

    @Test func `a grid takes the width it is offered, up to an image's largest`() {
        let grid = ImageGridLayout {
            ForEach(0 ..< 3, id: \.self) { _ in
                Color.blue
            }
        }
        let controller = NSHostingController(rootView: grid)

        #expect(controller.sizeThatFits(in: CGSize(width: 200, height: 2000)).width == 200)
        #expect(controller.sizeThatFits(in: CGSize(width: 1000, height: 2000)).width == AttachmentView.maxImageSize)
    }
}
