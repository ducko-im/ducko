import AppKit
import DuckoCore
import DuckoUI

/// Keeps the Dock icon on the face of the status the Contacts header shows, and its badge on the unread total, whether
/// or not a window is open. It lives for the app's lifetime, since its observations never end.
@MainActor
final class DockStatusIcon {
    private let environment: AppEnvironment
    private let preferences: StatusBarPreferences
    private let helpers: URL
    private var appearanceObservation: NSKeyValueObservation?
    private var shownFace: StatusFace?
    /// The icon the Dock shows, or will show once a running burst ends, as image data. `nil` stands for the app's own.
    private var shownIcon: Data?
    private var popTask: Task<Void, Never>?

    /// `helpers` is the folder of the status icon helper apps.
    init(environment: AppEnvironment, preferences: StatusBarPreferences, helpers: URL) {
        self.environment = environment
        self.preferences = preferences
        self.helpers = helpers

        Task { [weak self] in
            for await _ in Observations({ environment.identityStatusFace(preferences: preferences) }) {
                self?.showCurrentFace()
            }
        }
        Task {
            for await totalUnread in Observations({ environment.chatService.shownConversations.badgedUnreadTotal }) {
                NSApplication.shared.dockTile.badgeLabel = totalUnread > 0 ? "\(totalUnread)" : nil
            }
        }
        // The system renders a face in the icon style of the moment, and tells no one when the user changes the style.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.showCurrentFace() }
        }
        self.appearanceObservation = NSApplication.shared.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.showCurrentFace() }
        }
    }

    /// The largest size the Dock draws an icon at.
    private static let dockTileSize = NSSize(width: 128, height: 128)

    private func showCurrentFace() {
        let face = environment.identityStatusFace(preferences: preferences)
        let isWakingUp = shownFace?.awakened == face
        shownFace = face
        let image = Self.image(for: face, helpersIn: helpers)
        let icon = image?.tiffRepresentation
        // Resetting the icon below can show the app's own for a frame, so an icon that is shown already is left alone.
        guard icon != shownIcon else { return }
        shownIcon = icon
        popTask?.cancel()
        if isWakingUp, Self.popsBubble(
            iconStyle: UserDefaults.standard.string(forKey: "AppleIconAppearanceTheme"),
            reducesMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        ) {
            popTask = Task { await Self.popBubble(revealing: image) }
            return
        }
        // In the Clear and Tinted styles, the Dock restyles an image that replaces another one, which washes out a face
        // that is already in the style. One that replaces the app's own icon stays as it is.
        NSApplication.shared.applicationIconImage = nil
        NSApplication.shared.applicationIconImage = image
    }

    /// Whether the bubble bursts when the duck wakes up. In the Clear and Tinted styles it does not, since the Dock
    /// restyles each frame, which washes the face out. `iconStyle` is the undocumented global default of the icon style,
    /// absent for Default.
    static func popsBubble(iconStyle: String?, reducesMotion: Bool) -> Bool {
        guard !reducesMotion else { return false }
        guard let iconStyle else { return true }
        return iconStyle.hasPrefix("Regular")
    }

    /// Bursts the bubble over `icon`, where `nil` stands for the app's own, and then shows that icon. When canceled, it
    /// sets nothing more, since the Dock then belongs to a newer icon.
    private static func popBubble(revealing icon: NSImage?) async {
        let face = icon ?? dockImage(of: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
        if let pixels = face?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            for frame in BubblePop.frames(over: pixels, size: dockTileSize) {
                guard !Task.isCancelled else { return }
                NSApplication.shared.applicationIconImage = frame
                try? await Task.sleep(for: BubblePop.frameDuration)
            }
        }
        guard !Task.isCancelled else { return }
        NSApplication.shared.applicationIconImage = icon
    }

    /// The icon of the helper app named after `face` in `folder`, drawn in the user's icon style. `nil` stands for the
    /// app's own icon: for Available, where the helper is missing, as in a run without an app bundle, and where its icon
    /// cannot be drawn.
    static func image(for face: StatusFace, helpersIn folder: URL) -> NSImage? {
        guard face != .available else { return nil }
        let helper = folder.appending(path: "\(face.rawValue).app").path
        // The workspace answers a missing path with a generic icon.
        guard FileManager.default.fileExists(atPath: helper) else { return nil }
        return dockImage(of: NSWorkspace.shared.icon(forFile: helper))
    }

    /// A workspace icon as the Dock shows it sharp and in its own colors. The workspace's image is 32 points large, so the
    /// Dock would enlarge it. It is also an HDR image, which AppKit tone maps for the Dock, darkening every color, unless
    /// its headroom is unknown (0).
    static func dockImage(of icon: NSImage) -> NSImage? {
        var bounds = NSRect(origin: .zero, size: dockTileSize)
        guard let image = icon.cgImage(forProposedRect: &bounds, context: nil, hints: [.ctm: AffineTransform(scale: 2)]) else { return nil }
        return NSImage(cgImage: CGImageCreateCopyWithContentHeadroom(0, image) ?? image, size: dockTileSize)
    }
}
