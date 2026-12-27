import CoreGraphics
import Testing
@testable import DuckoApp

struct ScreenBorderFrameTests {
    /// The main display, one with another scale on its right that hangs lower, and one on its left that stands higher.
    private static let main = ScreenBorderFrame.Screen(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), top: 870)
    private static let right = ScreenBorderFrame.Screen(frame: CGRect(x: 1440, y: -300, width: 1920, height: 1080), top: 750)
    private static let left = ScreenBorderFrame.Screen(frame: CGRect(x: -1080, y: 200, width: 1080, height: 1920), top: 2090)
    private static let screens = [main, right, left]

    private func border(around shared: CGRect, isWindow: Bool = true) throws -> ScreenBorderFrame {
        try #require(ScreenBorderFrame(around: shared, isWindow: isWindow, on: Self.screens))
    }

    /// The window server counts from the top left corner of the main display, downwards.
    @Test(arguments: [
        (CGRect(x: 0, y: 0, width: 1440, height: 900), main.frame), (CGRect(x: 1440, y: 120, width: 1920, height: 1080), right.frame),
        (CGRect(x: -1080, y: -1220, width: 1080, height: 1920), left.frame)
    ])
    func `a shared display has its border along its own edges, wherever it stands`(shared: CGRect, expected: CGRect) throws {
        let border = try border(around: shared, isWindow: false)

        #expect(border.rect == expected)
        #expect(border.cornerRadius == 0)
    }

    @Test(arguments: [
        (CGRect(x: 100, y: 200, width: 600, height: 400), CGRect(x: 96, y: 296, width: 608, height: 408)),
        (CGRect(x: 1600, y: 500, width: 600, height: 400), CGRect(x: 1596, y: -4, width: 608, height: 408)),
        (CGRect(x: -900, y: -1000, width: 600, height: 400), CGRect(x: -904, y: 1496, width: 608, height: 408))
    ])
    func `a shared window has its border around it, on every display`(shared: CGRect, expected: CGRect) throws {
        let border = try border(around: shared)

        #expect(border.rect == expected)
        #expect(border.cornerRadius > 0)
    }

    /// Around a window that fills the screen the border would be out of sight, and under the menu bar covered.
    @Test func `a window at the edges of the screen has the border on it there`() throws {
        let zoomed = try border(around: CGRect(x: 0, y: 30, width: 1440, height: 870))
        #expect(zoomed.rect == CGRect(x: 0, y: 0, width: 1440, height: 870))

        let fullScreen = try border(around: CGRect(x: 0, y: 0, width: 1440, height: 900))
        #expect(fullScreen.rect == Self.main.frame)
        #expect(fullScreen.cornerRadius == 0)
    }

    @Test func `a window that reaches beyond its display is marked as far as it is seen`() throws {
        let border = try border(around: CGRect(x: 1200, y: 300, width: 400, height: 200))

        #expect(border.rect == CGRect(x: 1196, y: 396, width: 244, height: 208))
    }

    @Test func `a window on no display has no border`() {
        #expect(ScreenBorderFrame(around: CGRect(x: 5000, y: 0, width: 100, height: 100), isWindow: true, on: Self.screens) == nil)
    }
}

struct ScreenBorderOrderTests {
    private static let border = ScreenBorderOrder.Window(id: 1, owner: 10, level: 0)
    private static let shared = ScreenBorderOrder.Window(id: 2, owner: 20, level: 0)
    /// Of the shared window's app, as the mark macOS puts on that window.
    private static let mark = ScreenBorderOrder.Window(id: 3, owner: 20, level: 0)
    private static let other = ScreenBorderOrder.Window(id: 4, owner: 30, level: 0)

    @Test(arguments: [
        ([other, border, mark, shared], true), ([border, shared], true),
        // The shared window came to the front, the border covers another app's window, and the shared window changed its level.
        ([other, shared, border], false), ([border, other, shared], false), ([mark, shared], false),
        ([border, ScreenBorderOrder.Window(id: 2, owner: 20, level: 3)], false)
    ])
    func `the border belongs right above the shared window`(stack: [ScreenBorderOrder.Window], isRight: Bool) throws {
        let order = try #require(ScreenBorderOrder(of: 1, on: 2, in: stack))

        #expect(order.isRight == isRight)
        #expect(order.level == stack.first { $0.id == 2 }?.level)
    }

    @Test func `a window that left the screen has no order`() {
        #expect(ScreenBorderOrder(of: 1, on: 2, in: [Self.other, Self.border]) == nil)
    }
}
