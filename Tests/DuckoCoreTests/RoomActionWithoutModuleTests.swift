import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// A room action on a connection whose client lacks the room module.
@MainActor
struct RoomActionWithoutModuleTests {
    enum Action: CaseIterable {
        case leave, setSubject, invite, kick, ban, grantVoice, revokeVoice, submitConfig, setAffiliation, destroy

        @MainActor
        func run(on chatService: ChatService, accountID: UUID) async throws {
            let room = ConversationKind.roomJID.description
            let contact = ConversationKind.contactJID.description
            switch self {
            case .leave: try await chatService.leaveRoom(jidString: room, accountID: accountID)
            case .setSubject: try await chatService.setRoomSubject(jidString: room, subject: "Topic", accountID: accountID)
            case .invite: try await chatService.inviteUser(jidString: contact, toRoomJIDString: room, reason: nil, accountID: accountID)
            case .kick: try await chatService.kickOccupant(nickname: "nick", fromRoomJIDString: room, reason: nil, accountID: accountID)
            case .ban: try await chatService.banUser(jidString: contact, fromRoomJIDString: room, reason: nil, accountID: accountID)
            case .grantVoice: try await chatService.grantVoice(nickname: "nick", inRoomJIDString: room, accountID: accountID)
            case .revokeVoice: try await chatService.revokeVoice(nickname: "nick", inRoomJIDString: room, accountID: accountID)
            case .submitConfig: try await chatService.submitRoomConfig(jidString: room, fields: [], accountID: accountID)
            case .setAffiliation: try await chatService.setAffiliation(jidString: contact, inRoomJIDString: room, to: .member, accountID: accountID)
            case .destroy: try await chatService.destroyRoom(jid: ConversationKind.roomJID, accountID: accountID)
            }
        }
    }

    /// An action that returned instead would look as if the room had taken it.
    @Test(arguments: Action.allCases)
    func `A room action fails on a connection without the room module`(_ action: Action) async throws {
        let harness = try await makeFilterHarness(modules: [], filters: [])

        let error = await #expect(throws: ChatService.ChatServiceError.self) {
            try await action.run(on: harness.chatService, accountID: harness.accountID)
        }
        let isNotConnected = if case .notConnected? = error { true } else { false }
        #expect(isNotConnected)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }
}
