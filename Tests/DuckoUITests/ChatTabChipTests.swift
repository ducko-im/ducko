import DuckoCore
import DuckoTestSupport
import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct ChatTabChipTests {
    private let environment = AppEnvironment(
        store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore()
    )

    private func chip(width: CGFloat, accountLabel: String) -> some View {
        ChatTabChip(
            key: ConversationKey(accountID: nil, jid: "engineering@conference.example.com"), state: nil, isSelected: false, width: width,
            accountLabel: accountLabel, sharesAddress: true, isLifted: false, canShowClose: false, onSelect: {}, onClose: {},
            moveLeft: nil, moveRight: nil
        )
        .environment(environment)
    }

    /// The label is all that tells two tabs of one room apart. A label cut off would hide that its last letter differs.
    @Test(arguments: [90, 120, 200])
    func `a narrow tab shortens its name before a short account label`(width: CGFloat) throws {
        #expect(try picture(of: chip(width: width, accountLabel: "alice")) != picture(of: chip(width: width, accountLabel: "alicx")))
    }
}
