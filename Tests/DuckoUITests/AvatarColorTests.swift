import DuckoTestSupport
import DuckoXMPP
import SwiftUI
import Testing
@testable import DuckoCore
@testable import DuckoUI

/// A person without a photo has the color of their address wherever they are shown, and in a room that of their nickname.
@MainActor
struct AvatarColorTests {
    @Test func `the color goes by the address and not by the name`() throws {
        let bob = try picture(of: AvatarView(imageData: nil, name: "Bob", address: "bob@example.com"))

        // The same initials.
        #expect(try bob == picture(of: AvatarView(imageData: nil, name: "Bo", address: "bob@example.com")))
        #expect(try bob != picture(of: AvatarView(imageData: nil, name: "Bob", address: "bob@example.org")))
    }

    @Test func `a contact keeps the color they had before they were added`() throws {
        let contact = try Contact(
            id: UUID(), accountID: UUID(), jid: #require(BareJID.parse("bob@example.com")), name: "Bob", subscription: .both, groups: [],
            isBlocked: false, createdAt: Date()
        )

        #expect(try picture(of: AvatarView(contact: contact)) == picture(of: AvatarView(imageData: nil, name: "Bob", address: "bob@example.com")))
    }

    @Test func `someone who is no contact has their initials on the color of their address beside their messages`() async throws {
        let chat = try await ChatWindowFixture.make(loads: false)
        try await chat.store.updateConversation(chat.conversationID) { $0.displayName = "Robert Miller" }
        await chat.windowState.load()

        #expect(
            try picture(of: SenderAvatarView(windowState: chat.windowState, nickname: "bob@example.com"))
                == picture(of: AvatarView(imageData: nil, name: "Robert Miller", address: "bob@example.com"))
        )
    }

    @Test func `a room's occupant has the color of their nickname, also in a private chat`() async throws {
        let windowState = try await ChatWindowFixture.make(jidString: "room@conference.example.com/carol").windowState

        #expect(try picture(of: SenderAvatarView(windowState: windowState, nickname: "carol")) == picture(of: AvatarView(nickname: "carol")))
    }

    @Test(arguments: [(25.1, 23.5), (350, 346.4), (359.9, 6.0), (0, 6.0)])
    func `a hue gets the nearest color, also across the end of the circle`(hue: Double, nearest: Double) {
        #expect(AvatarColors.nearest(to: hue).hue == nearest)
    }
}
