import AppKit
import DuckoCore
import DuckoTestSupport
import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct AttachmentViewTests {
    private let environment = AppEnvironment(store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())

    private func card(mimeType: String, fileSize: Int64?) -> some View {
        AttachmentView(
            attachment: DuckoCore.Attachment(
                id: UUID(), url: "https://upload.example.com/plan", mimeType: mimeType, fileName: "Ground floor plan, final version.pdf", fileSize: fileSize
            ),
            isOutgoing: false, loadsIncomingImageOnSight: false, isInEncryptedMessage: false, sentFile: nil
        )
        .environment(environment)
        .environment(TranscriptAttachments())
    }

    /// Two files that differ only in their symbol look alike exactly where none is shown.
    @Test(arguments: [(180.0, true), (179.0, false)])
    func `a file card shows its symbol from 180 points on`(width: CGFloat, showsSymbol: Bool) throws {
        let drawn = { (mimeType: String) in
            try picture(of: card(mimeType: mimeType, fileSize: 1000).frame(width: width))
        }

        #expect(try (drawn("application/pdf") != drawn("audio/mpeg")) == showsSymbol)
    }

    /// The file has no size to show, so its symbol is taller than its one line of text.
    @Test func `a file card is as tall without its symbol as with it`() {
        let height = { (width: CGFloat) in
            NSHostingController(rootView: card(mimeType: "application/pdf", fileSize: nil)).sizeThatFits(in: CGSize(width: width, height: 2000)).height
        }

        #expect(height(179) == height(180))
    }
}
