import DuckoTestSupport
import DuckoXMPP
import Foundation
import SwiftUI
import Testing
@testable import DuckoCore
@testable import DuckoUI

@MainActor
struct RoomMembershipBannerTests {
    nonisolated static let replacement = BareJID(localPart: "lake", domainPart: "conference.example.com")!

    @Test(arguments: [
        (RoomMembership.destroyed(RoomDestruction(reason: "Moved", replacement: nil)), "Destroyed: Moved"),
        (.destroyed(RoomDestruction(reason: nil, replacement: replacement)), "Destroyed. Replaced by lake@conference.example.com."),
        (.destroyed(RoomDestruction(reason: "Moved", replacement: replacement)), "Destroyed: Moved. Replaced by lake@conference.example.com."),
        (.destroyed(RoomDestruction(reason: "We moved!", replacement: replacement)), "Destroyed: We moved! Replaced by lake@conference.example.com."),
        (.removed(RoomRemoval(kind: .banned, actor: nil, reason: "Spam.")), "Banned: Spam. A room admin can let you back in."),
        (.removed(RoomRemoval(kind: .banned, actor: nil, reason: nil)), "Banned. A room admin can let you back in."),
        (.notJoined, "Not joined")
    ])
    func `the banner says what is left to do, and a room admin only where one can help`(membership: RoomMembership, expected: String) {
        #expect(RoomMembershipBanner.message(for: membership) == expected)
    }

    @Test(arguments: [nil, replacement])
    func `a destroyed room offers no Rejoin, and Join… only for a replacement, under the nickname used here`(replacement: BareJID?) async throws {
        let room = try #require(BareJID.parse("pond@conference.example.com"))
        let transport = MockTransport()
        let fixture = try await ChatWindowFixture.make(
            jidString: room.description, type: .groupchat, clientFactory: MockXMPPClientFactory(transport: transport, modules: [MUCModule()])
        )
        let environment = fixture.environment
        let accountID = fixture.accountID
        _ = try await fixture.store.updateConversation(fixture.conversationID) { $0.roomNickname = "ally" }
        try await MockServerSession(transport: transport).connect(environment, accountID: accountID)
        try await eventually { environment.bookmarksService.isBookmarkListSettled(accountID: accountID) }
        await environment.chatService.handleEvent(.roomDestroyed(room: room, reason: "Moved", alternateVenue: replacement), accountID: accountID)

        var requested: FixedRoomJoin?
        let window = showInWindow(RoomMembershipBanner(windowState: fixture.windowState) { requested = $0 })
        let content = AccessibilityTree(of: window)
        defer {
            content.close()
            window.close()
        }

        #expect(content.holds("room-membership-banner"))
        #expect(!content.holds("room-rejoin-button"))
        #expect(content.press("room-join-replacement-button") == (replacement != nil))
        #expect(requested?.roomJID == replacement?.description)
        if replacement != nil {
            #expect(requested?.accountID == accountID)
            #expect(requested?.nickname == "ally")
        }
        await environment.accountService.disconnect(accountID: accountID)
    }
}
