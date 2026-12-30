import DuckoCore
import Foundation

extension AppEnvironment {
    /// The status the Contacts header shows: the identity account's displayed presence, so a per-account override shows
    /// through and a disconnected account reads Offline.
    func identityPresence(preferences: StatusBarPreferences) -> (status: PresenceService.PresenceStatus, message: String?) {
        presenceService.displayedPresence(for: identityAccount(preferences: preferences)?.id)
    }

    /// The face the Dock and the menu bar show for the status the Contacts header shows.
    public func identityStatusFace(preferences: StatusBarPreferences) -> StatusFace {
        let isAutoAway = identityAccount(preferences: preferences).map { presenceService.isAutoAwayApplied(to: $0.id) } ?? false
        return StatusFace.resolve(
            status: identityPresence(preferences: preferences).status, isUserIdle: presenceService.isUserIdle, isAutoAway: isAutoAway
        )
    }

    /// Applies a presence to every enabled account, connecting or disconnecting accounts as the status requires.
    func applyGlobalStatus(_ status: PresenceService.PresenceStatus, message: String?) {
        Task {
            await presenceService.applyGlobalPresence(status, message: message) { id in
                try await self.accountService.connect(accountID: id)
            } disconnect: { id in
                await self.accountService.disconnect(accountID: id)
            }
        }
    }

    /// Applies a status set in the Custom Status window to every enabled account, and keeps its message among the saved
    /// statuses when `saving`. The message is trimmed, and one left empty sets no message.
    func applyCustomStatus(_ status: PresenceService.PresenceStatus, message: String, saving: Bool, preferences: StatusBarPreferences) {
        if saving {
            preferences.saveMessage(message, for: status)
        }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        applyGlobalStatus(status, message: trimmed.isEmpty ? nil : trimmed)
    }

    /// Applies a presence to one account without touching the global status, connecting or disconnecting it as the
    /// status requires.
    func applyAccountStatus(_ status: PresenceService.PresenceStatus, accountID: UUID) {
        Task {
            await presenceService.applyAccountPresence(status, message: nil, accountID: accountID) { id in
                try await self.accountService.connect(accountID: id)
            } disconnect: { id in
                await self.accountService.disconnect(accountID: id)
            }
        }
    }
}
