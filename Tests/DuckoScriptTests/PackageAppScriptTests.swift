import Foundation
import Testing

/// What `Scripts/package_app.sh` writes into the bundle's `Info.plist`. It builds nothing: a stand-in `swift` names an
/// empty build folder, so the script stops right after the plist, where it looks for the app's binary.
struct PackageAppScriptTests {
    @Test(arguments: [("release", ["xmpp"]), ("debug", nil)] as [(String, [String]?)])
    func `only a release bundle declares the link scheme`(_ configuration: String, _ schemes: [String]?) throws {
        let info = try infoPlist(configuration: configuration)

        #expect(info["DuckoBuildConfiguration"] as? String == configuration)
        let urlTypes = info["CFBundleURLTypes"] as? [[String: Any]]
        #expect(urlTypes?.first?["CFBundleURLSchemes"] as? [String] == schemes)
        #expect(urlTypes?.count == (schemes == nil ? nil : 1))
    }

    private func infoPlist(configuration: String) throws -> [String: Any] {
        let repository = ScriptRunner.skillsDirectory.deletingLastPathComponent()
        return try ScriptRunner.withStubs(["swift": "#!/bin/bash\necho \"$EMPTY_BUILD\"\n"]) { folder in
            let manager = FileManager.default
            let checkout = folder.appendingPathComponent("checkout")
            try manager.createDirectory(at: checkout.appendingPathComponent("Scripts"), withIntermediateDirectories: true)
            for file in ["Scripts/package_app.sh", "version.env"] {
                try manager.copyItem(at: repository.appendingPathComponent(file), to: checkout.appendingPathComponent(file))
            }
            let app = folder.appendingPathComponent("Ducko.app")
            let environment = [
                "PATH": "\(folder.path):/usr/bin:/bin", "EMPTY_BUILD": folder.appendingPathComponent("build").path, "APP_BUNDLE": app.path
            ]

            let result = try ScriptRunner.bash([checkout.appendingPathComponent("Scripts/package_app.sh").path, configuration], environment: environment)

            #expect(result.stderr.contains("Missing DuckoApp build"))
            let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
            return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        }
    }
}
