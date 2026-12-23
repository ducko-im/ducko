import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// An action of the avatar, bookmarks and presence services on a connection whose client lacks the module it needs.
@MainActor
struct ServiceActionWithoutModuleTests {
    enum Action: CaseIterable {
        case removeAvatar, removeBookmark, sendDirectedPresence

        @MainActor
        func run(_ harness: FilterHarness) async throws {
            switch self {
            case .removeAvatar:
                let service = AvatarService(store: harness.store)
                service.setAccountService(harness.accountService)
                try await service.removeAvatar(accountID: harness.accountID)
            case .removeBookmark:
                let service = BookmarksService()
                service.setAccountService(harness.accountService)
                try await service.removeBookmark(jidString: ConversationKind.roomJID.description, accountID: harness.accountID)
            case .sendDirectedPresence:
                let service = PresenceService()
                service.setAccountService(harness.accountService)
                try await service.sendDirectedPresence(to: ConversationKind.contactJID.description, accountID: harness.accountID)
            }
        }

        func isNotConnected(_ error: any Error) -> Bool {
            switch error {
            case AvatarService.AvatarServiceError.notConnected, BookmarksError.notConnected, PresenceService.PresenceServiceError.notConnected: true
            default: false
            }
        }
    }

    /// An action that returned instead would be reported as done.
    @Test(arguments: Action.allCases)
    func `An action fails on a connection without its module`(_ action: Action) async throws {
        let harness = try await makeFilterHarness(modules: [], filters: [])

        let error = await #expect(throws: (any Error).self) { try await action.run(harness) }
        #expect(error.map(action.isNotConnected) == true)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }
}
