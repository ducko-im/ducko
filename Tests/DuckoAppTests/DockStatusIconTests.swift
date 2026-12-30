import AppKit
import DuckoTestSupport
import DuckoXMPP
import Testing
@testable import DuckoApp
@testable import DuckoCore
@testable import DuckoUI

/// Serialized, since each Dock icon object drives the one Dock tile of the test process.
@MainActor
@Suite(.serialized)
struct DockStatusIconTests {
    private let preferences = PreferencesFixture()
    private let store = MockPersistenceStore()
    private let environment: AppEnvironment

    init() {
        self.environment = AppEnvironment(store: store, transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
    }

    private func makeDockIcon(helpers: URL) -> DockStatusIcon {
        DockStatusIcon(environment: environment, preferences: StatusBarPreferences(defaults: preferences.defaults), helpers: helpers)
    }

    @Test func `the badge follows the unread messages without a window`() async throws {
        let dockIcon = makeDockIcon(helpers: URL(fileURLWithPath: "/nonexistent"))
        let accountID = try await environment.accountService.createAccount(jidString: "alice@example.com")
        let conversation = try Conversation(
            id: UUID(), accountID: accountID, jid: #require(BareJID.parse("bob@example.com")), type: .chat, isMuted: false, unreadCount: 3,
            createdAt: Date()
        )
        await store.addConversation(conversation)

        try await environment.chatService.loadConversations(for: accountID)
        try await eventually { NSApplication.shared.dockTile.badgeLabel == "3" }

        try await environment.accountService.applySetting(.isEnabled(false), to: accountID)
        try await eventually { NSApplication.shared.dockTile.badgeLabel == nil }
        try await environment.accountService.applySetting(.isEnabled(true), to: accountID)
        try await eventually { NSApplication.shared.dockTile.badgeLabel == "3" }

        try await store.updateConversation(conversation.id) { $0.unreadCount = 0 }
        try await environment.chatService.loadConversations(for: accountID)
        try await eventually { NSApplication.shared.dockTile.badgeLabel == nil }
        withExtendedLifetime(dockIcon) {}
    }

    @Test func `the icon follows the status without a window`() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appending(path: "Offline.app"), withIntermediateDirectories: true)
        let appIcon = try #require(NSApplication.shared.applicationIconImage?.tiffRepresentation)
        let accountID = try await environment.accountService.createAccount(jidString: "alice@example.com")

        let dockIcon = makeDockIcon(helpers: folder)
        try await eventually { NSApplication.shared.applicationIconImage?.tiffRepresentation != appIcon }

        environment.accountService.connectionStates[accountID] = try .connected(#require(FullJID.parse("alice@example.com/ducko")))
        try await eventually { NSApplication.shared.applicationIconImage?.tiffRepresentation == appIcon }
        withExtendedLifetime(dockIcon) {}
    }

    @Test func `the duck wakes up in the icon of its status`() async throws {
        try await withTemporaryDirectory { folder in
            try FileManager.default.createDirectory(at: folder.appending(path: "Idle.app"), withIntermediateDirectories: true)
            let appIcon = try #require(NSApplication.shared.applicationIconImage?.tiffRepresentation)
            let accountID = try await environment.accountService.createAccount(jidString: "alice@example.com")
            environment.accountService.connectionStates[accountID] = try .connected(#require(FullJID.parse("alice@example.com/ducko")))
            let dockIcon = makeDockIcon(helpers: folder)

            await environment.presenceService.applyIdleTransition(idleTime: 400, timeout: 300)
            try await eventually { NSApplication.shared.applicationIconImage?.tiffRepresentation != appIcon }

            await environment.presenceService.applyIdleTransition(idleTime: 0, timeout: 300)
            try await eventually { NSApplication.shared.applicationIconImage?.tiffRepresentation == appIcon }
            withExtendedLifetime(dockIcon) {}
        }
    }

    @Test(arguments: [
        (String?.none, true), ("RegularDark", true), ("ClearLight", false), ("ClearDark", false), ("TintedLight", false), ("TintedDark", false)
    ])
    func `the bubble pops only in the icon styles that leave its frames alone`(iconStyle: String?, pops: Bool) {
        #expect(DockStatusIcon.popsBubble(iconStyle: iconStyle, reducesMotion: false) == pops)
        #expect(!DockStatusIcon.popsBubble(iconStyle: iconStyle, reducesMotion: true))
    }

    @Test func `only a status with a helper app of its own replaces the app icon`() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["Away", "Available"] {
            try FileManager.default.createDirectory(at: folder.appending(path: "\(name).app"), withIntermediateDirectories: true)
        }

        #expect(DockStatusIcon.image(for: .away, helpersIn: folder) != nil)
        #expect(DockStatusIcon.image(for: .available, helpersIn: folder) == nil)
        #expect(DockStatusIcon.image(for: .idle, helpersIn: folder) == nil)
    }

    /// The workspace's own image is 32 points large, which looks blurred in the Dock.
    @Test func `a workspace icon is drawn at the largest Dock size and Retina scale`() throws {
        let image = try #require(DockStatusIcon.dockImage(of: NSWorkspace.shared.icon(for: .application)))

        let pixels = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(image.size == NSSize(width: 128, height: 128))
        #expect(pixels.width == 256)
    }

    /// AppKit darkens an image with known headroom for the Dock.
    @Test func `an HDR icon loses its headroom`() throws {
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.extendedSRGB))
        let context = try #require(CGContext(
            data: nil, width: 256, height: 256, bitsPerComponent: 16, bytesPerRow: 0, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        ))
        let hdr = try #require(context.makeImage().flatMap { CGImageCreateCopyWithContentHeadroom(1.2, $0) })
        try #require(hdr.contentHeadroom > 1)

        let image = try #require(DockStatusIcon.dockImage(of: NSImage(cgImage: hdr, size: NSSize(width: 32, height: 32))))

        let pixels = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(pixels.contentHeadroom == 0)
    }
}
