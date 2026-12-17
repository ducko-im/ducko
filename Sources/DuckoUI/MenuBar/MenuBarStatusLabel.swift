import AppKit
import DuckoCore
import SwiftUI

/// The menu bar item's duck, with the face of the status the Contacts header shows.
public struct MenuBarStatusLabel: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(StatusBarPreferences.self) private var preferences
    @State private var isBarDark = false

    public init() {}

    public var body: some View {
        icon
            .background { MenuBarAppearanceReader(isDark: $isBarDark) }
            // The item's accessibility value never reaches assistive technologies, so the status is part of the label.
            .accessibilityLabel("Ducko, \(environment.identityPresence(preferences: preferences).status.displayName)")
    }

    private var icon: Image {
        let face = environment.identityStatusFace(preferences: preferences)
        guard let image = Bundle.main.image(forResource: "Ducko\(face.rawValue)\(isBarDark ? "Outline" : "")Template") else {
            // A run without an app bundle has no artwork.
            return Image(systemName: "bubble.left.and.bubble.right.fill")
        }
        return Image(nsImage: image)
    }
}

/// Reports whether the menu bar draws light symbols on a dark bar. The bar follows the wallpaper, so the SwiftUI color
/// scheme, which follows the app, can differ from it.
private struct MenuBarAppearanceReader: NSViewRepresentable {
    @Binding var isDark: Bool

    func makeNSView(context _: Context) -> MenuBarAppearanceView {
        MenuBarAppearanceView { isDark = $0 }
    }

    func updateNSView(_: MenuBarAppearanceView, context _: Context) {}
}

private final class MenuBarAppearanceView: NSView {
    private let report: (Bool) -> Void

    init(report: @escaping (Bool) -> Void) {
        self.report = report
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Called once the view is in the bar, then whenever the bar's appearance changes.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // AppKit can call this while SwiftUI is updating the label, when its state must not change.
        Task {
            report(effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        }
    }
}
