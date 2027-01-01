import AppKit
import Logging

private let log = Logger(label: "im.ducko.ui.linkhandler")

/// Which app macOS opens `xmpp:` links with, and the user's choice among the apps that can.
@MainActor @Observable
final class LinkHandlerSetting {
    struct App: Identifiable, Equatable {
        let url: URL
        let name: String
        let bundleIdentifier: String?

        /// An app installed twice counts once.
        var id: String {
            bundleIdentifier ?? url.path(percentEncoded: false)
        }
    }

    private static let scheme = "xmpp"

    /// This app, or nil when its own `Info.plist` doesn't declare the scheme, as in a debug build.
    private let ownApp: App?
    private let readApps: @MainActor () -> [App]
    private let readCurrentApp: @MainActor () -> App?
    private let makeDefault: @MainActor (App) async -> Void

    /// The apps that can open the links, this one included, by name.
    private(set) var apps: [App] = []
    private(set) var currentID: App.ID?

    /// Whether there is anything to choose: this app can open the links, and so can another one.
    var offersChoice: Bool {
        ownApp != nil && apps.count > 1
    }

    init(
        ownApp: App? = LinkHandlerSetting.runningApp(),
        readApps: @escaping @MainActor () -> [App] = LinkHandlerSetting.systemApps,
        readCurrentApp: @escaping @MainActor () -> App? = LinkHandlerSetting.systemCurrentApp,
        makeDefault: @escaping @MainActor (App) async -> Void = LinkHandlerSetting.makeSystemDefault
    ) {
        self.ownApp = ownApp
        self.readApps = readApps
        self.readCurrentApp = readCurrentApp
        self.makeDefault = makeDefault
        refresh()
    }

    func refresh() {
        let current = readCurrentApp()
        // This copy and the current one come first, so they stand for their app when it is installed twice.
        let found = [ownApp, current].compactMap(\.self) + readApps()
        apps = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }).values
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        currentID = current?.id
    }

    /// macOS may ask the user first and can refuse, so the current app is read again afterwards.
    func choose(_ id: App.ID?) async {
        guard id != currentID, let app = apps.first(where: { $0.id == id }) else { return }
        currentID = id
        await makeDefault(app)
        refresh()
    }

    // MARK: - System

    static func runningApp(infoDictionary: [String: Any]? = Bundle.main.infoDictionary, url: URL = Bundle.main.bundleURL) -> App? {
        let urlTypes = infoDictionary?["CFBundleURLTypes"] as? [[String: Any]] ?? []
        guard urlTypes.contains(where: { ($0["CFBundleURLSchemes"] as? [String])?.contains(scheme) == true }) else { return nil }
        return App(url: url, name: name(of: url), bundleIdentifier: infoDictionary?["CFBundleIdentifier"] as? String)
    }

    private static func systemApps() -> [App] {
        guard let link = URL(string: "\(scheme):") else { return [] }
        return NSWorkspace.shared.urlsForApplications(toOpen: link).map(app(at:))
    }

    private static func systemCurrentApp() -> App? {
        URL(string: "\(scheme):").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }.map(app(at:))
    }

    private static func app(at url: URL) -> App {
        App(url: url, name: name(of: url), bundleIdentifier: Bundle(url: url)?.bundleIdentifier)
    }

    private static func name(of url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path(percentEncoded: false))
        // The Finder's name keeps the extension when the user has it show all of them.
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    private static func makeSystemDefault(_ app: App) async {
        do {
            try await NSWorkspace.shared.setDefaultApplication(at: app.url, toOpenURLsWithScheme: scheme)
        } catch {
            log.warning("Could not change the app for xmpp: links: \(error)")
        }
    }
}
