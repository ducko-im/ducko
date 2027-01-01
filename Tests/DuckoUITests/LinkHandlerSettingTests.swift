import Foundation
import Testing
@testable import DuckoUI

@MainActor
struct LinkHandlerSettingTests {
    /// Stands in for macOS: the apps that open links, the current one, and whether it takes a request to change it.
    @MainActor
    final class System {
        var apps: [LinkHandlerSetting.App]
        var current: LinkHandlerSetting.App?
        var takesChanges = true
        private(set) var requests: [URL] = []

        init(apps: [LinkHandlerSetting.App], current: LinkHandlerSetting.App?) {
            self.apps = apps
            self.current = current
        }

        func setting(ownApp: LinkHandlerSetting.App? = LinkHandlerSettingTests.ducko) -> LinkHandlerSetting {
            LinkHandlerSetting(ownApp: ownApp, readApps: { self.apps }, readCurrentApp: { self.current }, makeDefault: { app in
                self.requests.append(app.url)
                if self.takesChanges { self.current = app }
            })
        }
    }

    private nonisolated static let ducko = app("Ducko", "im.ducko")
    private nonisolated static let adium = app("Adium", "com.adiumX.adiumX")

    private nonisolated static func app(_ name: String, _ bundleIdentifier: String?, in folder: String = "/Applications") -> LinkHandlerSetting.App {
        LinkHandlerSetting.App(url: URL(filePath: "\(folder)/\(name).app"), name: name, bundleIdentifier: bundleIdentifier)
    }

    // MARK: - What is offered

    @Test func `with another app that opens links, both are offered by name, with the current one chosen`() {
        let setting = System(apps: [Self.ducko, Self.adium], current: Self.adium).setting()

        #expect(setting.offersChoice)
        #expect(setting.apps == [Self.adium, Self.ducko])
        #expect(setting.currentID == Self.adium.id)
    }

    @Test func `Ducko is offered before macOS lists it`() {
        #expect(System(apps: [Self.adium], current: Self.adium).setting().apps == [Self.adium, Self.ducko])
    }

    @Test func `there is no choice while Ducko is the only app, installed twice or not`() {
        let copy = Self.app("Ducko", "im.ducko", in: "/Volumes/Ducko")
        let setting = System(apps: [copy, Self.ducko], current: copy).setting()

        #expect(!setting.offersChoice)
        #expect(setting.apps == [Self.ducko])
    }

    @Test func `a build that can't open links offers no choice`() {
        #expect(!System(apps: [Self.ducko, Self.adium], current: Self.adium).setting(ownApp: nil).offersChoice)
    }

    @Test(arguments: [
        (["CFBundleURLTypes": [["CFBundleURLSchemes": ["xmpp"]]]], true),
        (["CFBundleURLTypes": [["CFBundleURLSchemes": ["https"]]]], false),
        ([:], false)
    ] as [([String: [[String: [String]]]], Bool)])
    func `a build can open links only when it declares the scheme`(_ info: [String: [[String: [String]]]], _ canOpen: Bool) {
        #expect((LinkHandlerSetting.runningApp(infoDictionary: info) != nil) == canOpen)
    }

    // MARK: - Choosing

    @Test func `choosing Ducko makes this copy the default, and the other app can be chosen again`() async {
        let system = System(apps: [Self.adium, Self.app("Ducko", "im.ducko", in: "/Volumes/Ducko")], current: Self.adium)
        let setting = system.setting()

        await setting.choose(Self.ducko.id)
        #expect(setting.currentID == Self.ducko.id)
        await setting.choose(Self.adium.id)
        #expect(setting.currentID == Self.adium.id)

        #expect(system.requests == [Self.ducko.url, Self.adium.url])
    }

    @Test func `a change macOS doesn't make shows the app that is still the default`() async {
        let system = System(apps: [Self.ducko, Self.adium], current: Self.adium)
        system.takesChanges = false
        let setting = system.setting()

        await setting.choose(Self.ducko.id)

        #expect(setting.currentID == Self.adium.id)
    }

    @Test func `a change made elsewhere shows after a refresh`() {
        let system = System(apps: [Self.ducko], current: Self.ducko)
        let setting = system.setting()
        system.apps.append(Self.adium)
        system.current = Self.adium

        setting.refresh()

        #expect(setting.offersChoice)
        #expect(setting.currentID == Self.adium.id)
    }
}
