import AppKit
import DuckoCore
import DuckoTestSupport
import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct ImageGridRowTests {
    private let preferences = PreferencesFixture()
    private let environment = AppEnvironment(store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())

    /// The image has no address, so its tile draws a placeholder and fetches nothing.
    private static func tile(sendState: ChatMessage.SendState = .sending, showsRunTime: Bool = false) -> TranscriptRow.ImageGrid.Tile {
        let message = ChatMessage(
            id: UUID(), conversationID: UUID(), fromJID: "bob@example.com", body: "", timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: true, isDelivered: false, isEdited: false, type: "chat",
            attachments: [Attachment(id: UUID(), url: "", mimeType: "image/png", fileName: "photo.png")]
        )
        return .message(makeMessageRow(message, sendState: sendState, showsRunTime: showsRunTime))
    }

    private static func failedTile(canRetry: Bool, canRemove: Bool) -> TranscriptRow.ImageGrid.Tile {
        .sendingFile(id: UUID(), TranscriptRow.SendingFile(
            fileName: "photo.png", fileSize: 3, fileURL: nil, mimeType: "image/png", startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            status: .failed("The server refused the file"), canStop: false, canRetry: canRetry, canRemove: canRemove
        ))
    }

    private func grid(_ tiles: [TranscriptRow.ImageGrid.Tile]) -> some View {
        let windowState = ChatWindowState(jidString: "bob@example.com", accountID: UUID(), environment: environment, reactionSuggestions: ReactionSuggestions(defaults: preferences.defaults))
        return ImageGridRow(grid: TranscriptRow.ImageGrid(tiles: tiles), windowState: windowState)
            .fixedSize()
            .environment(environment)
            .environment(TranscriptAttachments())
    }

    @Test(arguments: [0, 1])
    func `a grid with one message that may not have been sent has a mark beside it`(unconfirmed: Int) {
        let width = { (tiles: [TranscriptRow.ImageGrid.Tile]) in
            NSHostingController(rootView: grid(tiles)).sizeThatFits(in: CGSize(width: 1000, height: 1000)).width
        }
        let tiles = (0 ..< 2).map { Self.tile(sendState: $0 == unconfirmed ? .unconfirmed : .sending) }

        #expect(width(tiles) > width([Self.tile(), Self.tile()]))
    }

    /// The time stands on the first tile when the upload after it failed, since a failed file is passed over.
    @Test(arguments: [false, true])
    func `the tile whose message shows its run's time draws it, also before a failed upload`(isBeforeFailedUpload: Bool) throws {
        let drawn = { (showsRunTime: Bool) in
            let tile = Self.tile(showsRunTime: showsRunTime)
            let tiles = isBeforeFailedUpload ? [tile, Self.failedTile(canRetry: false, canRemove: false)] : [Self.tile(), tile]
            return try picture(of: grid(tiles))
        }

        #expect(try drawn(false) == drawn(false))
        #expect(try drawn(true) != drawn(false))
    }

    @Test func `a failed tile draws Retry and Remove, each where it is offered`() throws {
        let offers = [(false, false), (true, false), (false, true), (true, true)]
        let pictures = try offers.map { canRetry, canRemove in
            try picture(of: grid([Self.failedTile(canRetry: canRetry, canRemove: canRemove), Self.tile()]))
        }

        for (index, picture) in pictures.enumerated() {
            #expect(!pictures[..<index].contains(picture))
        }
    }

    /// Two failures that differ only in their reason look alike exactly where none is shown. A tile has 6 points of
    /// padding on each side.
    @Test(arguments: [(92.0, true), (91.0, false)])
    func `a failed tile shows its reason from 80 points of room on, and only the mark below that`(width: CGFloat, showsReason: Bool) throws {
        let drawn = { (status: TransferStatus) in
            try picture(of: TransferSlotView(status: status, metadata: nil, isOutgoing: true, layout: .tile).frame(width: width, height: width))
        }
        let refused = try drawn(.failed("Refused"))

        #expect(try (refused != drawn(.failed("Too big"))) == showsReason)
        #expect(try refused != picture(of: Rectangle().fill(Palette.imageShade).frame(width: width, height: width)))
    }
}
