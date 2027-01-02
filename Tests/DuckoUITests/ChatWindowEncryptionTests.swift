import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoUI

@MainActor
struct ChatWindowEncryptionTests {
    private static let room = "room@conference.example.com"

    /// Bob is the contact, or the room's member beside the user.
    @Test(arguments: [false, true])
    func `without Trust On First Use, a message goes out only once a device of its reader is trusted`(inRoom: Bool) async throws {
        let bob = "bob@example.com"
        let server = try await OMEMOServerFixture(
            devices: [bob: [200]], room: inRoom ? Self.room : nil, members: ["alice@example.com", bob]
        )
        let fixture = try await ChatWindowFixture.make(
            jidString: inRoom ? Self.room : bob, type: inRoom ? .groupchat : .chat, omemoServer: server, trustOnFirstUse: false
        )
        if inRoom {
            try await server.joinRoom(in: fixture.environment)
        }

        await fixture.windowState.sendMessage("hello", replyingTo: nil)
        #expect(fixture.windowState.deviceApproval?.rows.map(\.device.deviceID) == [200])
        #expect(await server.sentRecipients().isEmpty)

        try await fixture.environment.omemoService.trustDevice(
            accountID: fixture.accountID, peerJID: bob, deviceID: 200, fingerprint: server.fingerprint(of: 200, ownedBy: bob)
        )
        await fixture.windowState.sendMessage("hello", replyingTo: nil)
        #expect(fixture.windowState.lastSendError == nil)
        #expect(await server.sentRecipients().map { $0?[bob] } == [[200]])
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
    }
}
