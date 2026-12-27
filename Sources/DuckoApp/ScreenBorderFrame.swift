import CoreGraphics

/// Where the border around a shared display or window goes, in the coordinates of AppKit, whose y axis points up.
struct ScreenBorderFrame: Equatable {
    struct Screen {
        let frame: CGRect
        /// The upper edge of the part that windows can use, below the menu bar.
        let top: CGFloat
    }

    static let lineWidth: CGFloat = 3
    /// Between a window and its border.
    private static let gap: CGFloat = 1
    /// About that of a window's corners and the space around them.
    private static let windowCornerRadius: CGFloat = 18

    let rect: CGRect
    let cornerRadius: CGFloat

    /// The border around `shared`, which is in points from the top left corner of the main display. `screens` begins with that
    /// one. A display's border runs inside its edges. A window's runs around it, as far as the screen that shows it reaches,
    /// since nobody would see it beyond that. Nil when the window is on no screen.
    init?(around shared: CGRect, isWindow: Bool, on screens: [Screen]) {
        guard let main = screens.first else { return nil }
        let shared = CGRect(x: shared.minX, y: main.frame.maxY - shared.maxY, width: shared.width, height: shared.height)
        guard isWindow else {
            self.rect = shared
            self.cornerRadius = 0
            return
        }
        func shownArea(on screen: Screen) -> CGFloat {
            let shown = screen.frame.intersection(shared)
            return shown.isNull ? 0 : shown.width * shown.height
        }
        guard let screen = screens.max(by: { shownArea(on: $0) < shownArea(on: $1) }), shownArea(on: screen) > 0 else { return nil }
        // A window in full screen takes the place of the menu bar, which else covers the border.
        let top = shared.maxY > screen.top ? screen.frame.maxY : screen.top
        let usable = CGRect(x: screen.frame.minX, y: screen.frame.minY, width: screen.frame.width, height: top - screen.frame.minY)
        let outset = Self.gap + Self.lineWidth
        self.rect = shared.insetBy(dx: -outset, dy: -outset).intersection(usable)
        self.cornerRadius = shared.contains(screen.frame) ? 0 : Self.windowCornerRadius
    }
}
