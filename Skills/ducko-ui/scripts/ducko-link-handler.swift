import AppKit

// Builds the stand-in app for xmpp: links and makes it the user's default for them, or removes it. It runs only in the
// Lume VM, since the default belongs to the logged-in user.
// Usage: swift ducko-link-handler.swift stage-other|clean FOLDER
//   FOLDER: where the stand-in, DuckoLinkStandIn.app, is built

let standInName = "DuckoLinkStandIn"
let standInIdentifier = "im.ducko.linkstandin"
let scheme = "xmpp"

func fail(_ message: String) -> Never {
    try? FileHandle.standardError.write(contentsOf: Data("ERROR: \(message)\n".utf8))
    exit(1)
}

func runsInVM() -> Bool {
    var present: Int32 = 0
    var size = MemoryLayout<Int32>.size
    return sysctlbyname("kern.hv_vmm_present", &present, &size, nil, 0) == 0 && present == 1
}

let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

/// Runs a tool, which prints its own errors, and stops the script when it fails, unless `mayFail`.
func run(_ tool: String, _ arguments: [String], mayFail: Bool = false) throws {
    let process = try Process.run(URL(fileURLWithPath: tool), arguments: arguments)
    process.waitUntilExit()
    guard mayFail || process.terminationStatus == 0 else { fail("\(tool) failed with status \(process.terminationStatus)") }
}

/// Runs the main run loop until the condition holds, and returns whether it did in time.
func waitUntil(seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date.now.addingTimeInterval(seconds)
    while !condition() {
        guard Date.now < deadline else { return false }
        RunLoop.main.run(until: Date.now.addingTimeInterval(0.1))
    }
    return true
}

func opensLinks(_ app: URL) -> Bool {
    guard let link = URL(string: "\(scheme):"), let current = NSWorkspace.shared.urlForApplication(toOpen: link) else { return false }
    return current.resolvingSymlinksInPath().path == app.resolvingSymlinksInPath().path
}

func quitStandIn() {
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: standInIdentifier)
    running.forEach { $0.forceTerminate() }
    guard waitUntil(seconds: 5, { running.allSatisfy(\.isTerminated) }) else { fail("\(standInName) did not quit") }
}

/// An AppleScript applet that takes links and does nothing with them. `-s` keeps it open after one.
func build(_ app: URL) throws {
    try FileManager.default.createDirectory(at: app.deletingLastPathComponent(), withIntermediateDirectories: true)
    try run("/usr/bin/osacompile", ["-s", "-o", app.path, "-e", "on open location theLink", "-e", "end open location"])
    let infoURL = app.appendingPathComponent("Contents/Info.plist")
    guard let info = NSMutableDictionary(contentsOf: infoURL) else { fail("no Info.plist in \(app.path)") }
    info["CFBundleIdentifier"] = standInIdentifier
    info["CFBundleURLTypes"] = [["CFBundleTypeRole": "Viewer", "CFBundleURLSchemes": [scheme]] as [String: Any]]
    try info.write(to: infoURL)
    // The edit breaks the seal osacompile gave the bundle.
    try run("/usr/bin/codesign", ["--force", "-s", "-", app.path])
}

func removeStandIn(_ app: URL) throws {
    quitStandIn()
    guard FileManager.default.fileExists(atPath: app.path) else { return }
    // An app left by a run that stopped before registering it still has to go.
    try run(lsregister, ["-u", app.path], mayFail: true)
    try FileManager.default.removeItem(at: app)
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count == 2, ["stage-other", "clean"].contains(arguments[0]) else {
    fail("usage: ducko-link-handler.swift stage-other|clean FOLDER")
}
guard runsInVM() else {
    fail("this helper changes which app opens the current user's \(scheme): links, so it runs only in the Lume VM (zsh Skills/lume-vm/scripts/vm.sh ui ducko-link-handler.sh)")
}
let standIn = URL(fileURLWithPath: arguments[1]).appendingPathComponent("\(standInName).app")
do {
    try removeStandIn(standIn)
    if arguments[0] == "clean" {
        print("\(standInName) removed")
        exit(0)
    }
    try build(standIn)
    try run(lsregister, ["-f", standIn.path])
} catch {
    fail(error.localizedDescription)
}
NSWorkspace.shared.setDefaultApplication(at: standIn, toOpenURLsWithScheme: scheme) { error in
    if let error { fail("macOS refused \(standInName) as the default: \(error.localizedDescription)") }
}
guard waitUntil(seconds: 20, { opensLinks(standIn) }) else {
    fail("\(standInName) is not the default for \(scheme): links after 20 seconds; is macOS asking about the change?")
}
print("\(standInName) now opens \(scheme): links")
