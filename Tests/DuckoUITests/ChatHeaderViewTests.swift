import AppKit
import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct ChatHeaderViewTests {
    private func drawsGreen(encryptionEnabled: Bool) throws -> Bool {
        let environment = AppEnvironment(store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
        let conversation = try Conversation(
            id: UUID(), accountID: UUID(), jid: #require(BareJID.parse("bob@example.com")), type: .chat,
            isMuted: false, unreadCount: 0, encryptionEnabled: encryptionEnabled, createdAt: Date()
        )
        let window = showInWindow(
            ChatHeaderView(conversation: conversation).environment(environment).environment(TranscriptScope()),
            size: CGSize(width: 400, height: 60)
        )
        defer { window.close() }
        let view = try #require(window.contentView)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return (0 ..< bitmap.pixelsWide).contains { x in
            (0 ..< bitmap.pixelsHigh).contains { y in
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.5 else { return false }
                return color.greenComponent > color.redComponent + 0.3 && color.greenComponent > color.blueComponent + 0.2
            }
        }
    }

    @Test func `the lock is green only while encryption is on`() throws {
        #expect(try drawsGreen(encryptionEnabled: true))
        #expect(try !drawsGreen(encryptionEnabled: false))
    }
}
