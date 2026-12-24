import DuckoCore
import Foundation

/// Resolves the account-disambiguation label shown on a Contacts row or chat tab when the same address is rostered,
/// listed as a room, or open in tabs, under more than one account. The single place this rule lives so the row, the tab
/// chip, and the width/auto-size measurements all agree.
enum AccountIndicator {
    /// The minimal label distinguishing `accountID` from the other accounts that also roster `bareJID`,
    /// or `nil` when the peer is on only one account (no indicator needed). The label is the user-set display
    /// name, else the localpart. When another of those accounts has the same label, or has it as its address, the full
    /// bare JID is used instead (e.g. `bob@` on two different servers, or two accounts named Work).
    @MainActor
    static func label(
        for accountID: UUID,
        bareJID: String,
        accountService: AccountService,
        rosterService: RosterService
    ) -> String? {
        label(for: accountID, among: rosterService.accountIDs(forBareJID: bareJID), accountService: accountService)
    }

    /// The disambiguation label for a room's row in Contacts, or `nil` unless another account lists the room too.
    @MainActor
    static func roomLabel(for room: Conversation, chatService: ChatService, accountService: AccountService) -> String? {
        guard accountService.accounts.count > 1, let accountID = room.accountID else { return nil }
        let listing = chatService.shownConversations.filter { $0.isListedRoom && $0.jid == room.jid }
        return label(for: accountID, among: Set(listing.compactMap(\.accountID)), accountService: accountService)
    }

    /// The minimal label distinguishing `accountID` from the others in `duplicatedAccountIDs`, or `nil` when it is alone.
    @MainActor
    private static func label(for accountID: UUID, among duplicatedAccountIDs: Set<UUID>, accountService: AccountService) -> String? {
        guard duplicatedAccountIDs.count > 1,
              let account = accountService.accounts.first(where: { $0.id == accountID }) else { return nil }

        let name = shortName(of: account)
        let nameCollides = accountService.accounts.contains {
            duplicatedAccountIDs.contains($0.id) && $0.id != accountID && [shortName(of: $0), $0.jid.description].contains(name)
        }
        return nameCollides ? account.jid.description : name
    }

    private static func shortName(of account: Account) -> String {
        account.nameIfSet ?? account.jid.localPart ?? account.jid.description
    }

    /// The disambiguation label for a chat tab whose address is open in several `tabs`, each under an account of its
    /// own, or, for a direct 1:1, is rostered under more than one account. `nil` for any other tab.
    @MainActor
    static func tabLabel(
        for key: ConversationKey,
        among tabs: [ConversationKey],
        conversation: Conversation?,
        accountService: AccountService,
        rosterService: RosterService
    ) -> String? {
        guard let accountID = key.accountID else { return nil }
        let open = Set(tabs.filter { $0.jid == key.jid }.compactMap(\.accountID))
        let rostered = conversation?.isDirectChat ?? true ? rosterService.accountIDs(forBareJID: key.jid) : []
        guard open.count > 1 || rostered.count > 1 else { return nil }
        return label(for: accountID, among: open.union(rostered), accountService: accountService)
    }

    /// A chat tab's name and its disambiguation label, if it has one, as one text.
    static func tabTitle(name: String, accountLabel: String?) -> String {
        accountLabel.map { "\(name) — \($0)" } ?? name
    }

    /// Account-qualifies an accessibility identifier (`base|{account-jid}`) when `qualify` is true and
    /// the account resolves; otherwise returns `base` unchanged. Keeps two same-JID rows/tabs
    /// individually addressable while single-account users keep the plain `base` id.
    @MainActor
    static func qualified(
        _ base: String,
        accountID: UUID?,
        qualify: Bool,
        accountService: AccountService
    ) -> String {
        guard qualify, let accountID,
              let account = accountService.accounts.first(where: { $0.id == accountID }) else { return base }
        return "\(base)|\(account.jid.description)"
    }
}
