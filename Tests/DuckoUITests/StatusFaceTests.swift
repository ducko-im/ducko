import DuckoCore
import Foundation
import Testing
@testable import DuckoUI

struct StatusFaceTests {
    @Test(arguments: PresenceService.PresenceStatus.allCases)
    func `each status resolves to its face`(_ status: PresenceService.PresenceStatus) {
        let face = StatusFace.resolve(status: status, isAutoAway: false)

        switch status {
        case .available: #expect(face == .available)
        case .away, .xa: #expect(face == .away)
        case .dnd: #expect(face == .doNotDisturb)
        case .offline: #expect(face == .offline)
        }
    }

    @Test func `automatic Away shows the idle face`() {
        #expect(StatusFace.resolve(status: .away, isAutoAway: true) == .idle)
    }

    @Test func `an account that is offline shows the offline face while automatic Away applies`() {
        #expect(StatusFace.resolve(status: .offline, isAutoAway: true) == .offline)
    }

    /// A missing file only shows as another icon: the Dock keeps the app's own, and the menu bar shows speech bubbles.
    @Test(arguments: StatusFace.allCases)
    func `a face has the artwork files the app looks up by its name`(_ face: StatusFace) {
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Resources")
        var files = ["", "Outline"].flatMap { variant in
            ["", "@2x"].map { "MenuBar/Ducko\(face.rawValue)\(variant)Template\($0).png" }
        }
        if face != .available {
            files.append("StatusIcons/\(face.rawValue).car")
        }

        for file in files {
            #expect(FileManager.default.fileExists(atPath: resources.appending(path: file).path), "\(file) is missing")
        }
    }
}
