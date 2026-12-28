import AppKit
import DuckoCore
import SwiftUI

/// Runs a room action on a room of an account, and reports how it went in the window's notice banner.
typealias RoomActionRunner = (Conversation, UUID, @escaping @MainActor () async throws -> RoomActionOutcome) -> Void

@MainActor
final class ContactListMenuBuilder {
    private let openChat: OpenChatAction
    private let openWindow: OpenWindowAction?
    private let transcriptScope: TranscriptScope?
    private let presentRowAction: (ContactListRowAction) -> Void
    private let requestRemoval: (Contact) -> Void
    private let requestBlock: (Contact) -> Void
    private let unblock: (Contact) -> Void
    private let requestRoomRemoval: (Conversation) -> Void
    private let runRoomAction: RoomActionRunner
    private let regroup: (Contact, RosterGroupChange) -> Void
    private let openNewGroup: (NewGroupRef) -> Void
    private weak var target: AnyObject?
    private let action: Selector

    init(
        openChat: OpenChatAction, openWindow: OpenWindowAction?, transcriptScope: TranscriptScope?,
        presentRowAction: @escaping (ContactListRowAction) -> Void, requestRemoval: @escaping (Contact) -> Void,
        requestBlock: @escaping (Contact) -> Void, unblock: @escaping (Contact) -> Void,
        requestRoomRemoval: @escaping (Conversation) -> Void, runRoomAction: @escaping RoomActionRunner,
        regroup: @escaping (Contact, RosterGroupChange) -> Void, openNewGroup: @escaping (NewGroupRef) -> Void, target: AnyObject, action: Selector
    ) {
        self.openChat = openChat
        self.openWindow = openWindow
        self.transcriptScope = transcriptScope
        self.presentRowAction = presentRowAction
        self.requestRemoval = requestRemoval
        self.requestBlock = requestBlock
        self.unblock = unblock
        self.requestRoomRemoval = requestRoomRemoval
        self.runRoomAction = runRoomAction
        self.regroup = regroup
        self.openNewGroup = openNewGroup
        self.target = target
        self.action = action
    }

    /// `pinnedMove` is where the row can move within the Pinned section, nil for a row outside it.
    func menu(for row: ContactListRow, pinnedMove: PinnedMove?, environment: AppEnvironment) -> NSMenu? {
        switch row {
        case .header: nil
        case let .contact(section, contact, _): contactMenu(for: contact, section: section, pinnedMove: pinnedMove, environment: environment)
        case let .room(_, room): roomMenu(for: room, pinnedMove: pinnedMove, environment: environment)
        }
    }

    private func contactMenu(for contact: Contact, section: ContactListSection, pinnedMove: PinnedMove?, environment: AppEnvironment) -> NSMenu {
        let conversation = environment.chatService.openConversations.directChat(with: contact.jid, accountID: contact.accountID)
        let menu = NSMenu()
        menu.addItem(item("Start Chat") {
            self.openChat(contact.jid.description, accountID: contact.accountID)
        })
        // A device that has not told whether it takes calls answers too late for this menu, and in time for the next one.
        Task { await environment.callService.refreshCallSupport(forJIDString: contact.jid.description, accountID: contact.accountID) }
        if environment.callButtonState(jidString: contact.jid.description, accountID: contact.accountID) == .call {
            menu.addItem(item("Call", identifier: "contact-context-call") {
                self.openChat.calling(contact.jid.description, accountID: contact.accountID)
            })
        }
        menu.addItem(item("Get Info", identifier: "contact-context-get-info") {
            self.openWindow?(id: "contact-info", value: ContactInfoRef(accountID: contact.accountID, jid: contact.jid.description))
        })
        menu.addItem(item("History", identifier: "contact-context-history") {
            self.transcriptScope?.request(ConversationRef(contact: contact, openConversation: conversation))
            self.openWindow?(id: "transcripts")
        })
        menu.addItem(.separator())
        // Pinning or muting a contact never chatted with creates their chat.
        let directChatID: @MainActor () async throws -> UUID = {
            if let conversation { return conversation.id }
            return try await environment.chatService.openDirectConversation(jidString: contact.jid.description, accountID: contact.accountID).id
        }
        let pinItems = pinMuteItems(for: conversation, accountID: contact.accountID, conversationID: directChatID, identifierPrefix: "contact-context", environment: environment)
            + moveItems(pinnedMove, identifierPrefix: "contact-context", environment: environment)
        for menuItem in pinItems {
            menu.addItem(menuItem)
        }
        menu.addItem(.separator())
        menu.addItem(item("Rename…") {
            self.presentRowAction(.rename(contact))
        })
        let groupNames = environment.rosterService.groupNames(for: contact.accountID)
        menu.addItem(moveToGroupItem(for: contact, mode: GroupMoveMode(section: section, contact: contact), groupNames: groupNames))
        menu.addItem(addToGroupItem(for: contact, groupNames: groupNames))
        menu.addItem(.separator())
        if contact.isBlocked {
            menu.addItem(item("Unblock", identifier: "contact-context-unblock") {
                self.unblock(contact)
            })
        } else {
            menu.addItem(item("Block…", identifier: "contact-context-block") {
                self.requestBlock(contact)
            })
        }
        menu.addItem(item("Remove Contact…", identifier: "contact-context-remove") {
            self.requestRemoval(contact)
        })
        return menu
    }

    private func roomMenu(for conversation: Conversation, pinnedMove: PinnedMove?, environment: AppEnvironment) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(item("Open Chat") {
            self.openChat(conversation.jid.description, accountID: conversation.accountID)
        })
        guard let accountID = conversation.accountID else { return menu }
        menu.addItem(.separator())
        let pinItems = pinMuteItems(for: conversation, accountID: accountID, conversationID: { conversation.id }, identifierPrefix: "room-context", environment: environment)
            + moveItems(pinnedMove, identifierPrefix: "room-context", environment: environment)
        for menuItem in pinItems {
            menu.addItem(menuItem)
        }
        if !isDestroyed(conversation, accountID: accountID, environment: environment) {
            menu.addItem(.separator())
            menu.addItem(item("Invite User…") {
                self.openWindow?(id: "invite", value: RoomInviteRef(accountID: accountID, roomJID: conversation.jid.description))
            })
        }
        if canManageRoom(conversation, accountID: accountID, environment: environment) {
            menu.addItem(.separator())
            menu.addItem(item("Room Settings…", identifier: "room-settings-menu-item") {
                self.presentRowAction(.roomSettings(conversation))
            })
        }
        let membershipItems = membershipItems(for: conversation, accountID: accountID, environment: environment)
        if !membershipItems.isEmpty {
            menu.addItem(.separator())
            for menuItem in membershipItems {
                menu.addItem(menuItem)
            }
        }
        return menu
    }

    /// Whether the room is marked destroyed and the user has not joined its address again. This also holds while the
    /// account is offline and no membership is known.
    private func isDestroyed(_ conversation: Conversation, accountID: UUID, environment: AppEnvironment) -> Bool {
        conversation.roomDestruction != nil
            && environment.chatService.roomMembership(forRoomJIDString: conversation.jid.description, accountID: accountID) != .joined
    }

    /// Leave Room or Join, as the user is in the room or not, and Remove from List…. A destroyed room has no Join. None
    /// of them is offered while the account is offline, while the room's join waits for its answer, or until the
    /// account's bookmarks are loaded: unavailable items are hidden rather than dimmed.
    private func membershipItems(for conversation: Conversation, accountID: UUID, environment: AppEnvironment) -> [NSMenuItem] {
        guard let membership = environment.chatService.roomMembership(forRoomJIDString: conversation.jid.description, accountID: accountID),
              membership != .joining, environment.bookmarksService.isBookmarkListSettled(accountID: accountID) else { return [] }
        let room = conversation.jid
        var items: [NSMenuItem] = []
        switch membership {
        case .joined:
            items.append(item("Leave Room", identifier: "room-leave-menu-item") {
                self.runRoomAction(conversation, accountID) { try await environment.leaveRoom(room, accountID: accountID) }
            })
        case .notJoined, .removed, .refused:
            items.append(item("Join", identifier: "room-join-menu-item") {
                self.runRoomAction(conversation, accountID) {
                    try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID)
                }
            })
        case .joining, .destroyed:
            break
        }
        items.append(item("Remove from List…", identifier: "room-remove-menu-item") {
            self.requestRoomRemoval(conversation)
        })
        return items
    }

    /// The Pin/Unpin + Mute/Unmute pair shared by the contact and room menus. `conversation` is the chat as the list
    /// has it, nil while there is none, and `conversationID` gives the chat each item acts on.
    private func pinMuteItems(
        for conversation: Conversation?, accountID: UUID, conversationID: @escaping @MainActor () async throws -> UUID,
        identifierPrefix: String, environment: AppEnvironment
    ) -> [NSMenuItem] {
        let isPinned = conversation?.isPinned == true
        let isMuted = conversation?.isMuted == true
        return [
            item(isPinned ? "Unpin" : "Pin", identifier: "\(identifierPrefix)-pin") {
                Task { try? await environment.chatService.setPinned(!isPinned, conversationID: conversationID(), accountID: accountID) }
            },
            item(isMuted ? "Unmute" : "Mute", identifier: "\(identifierPrefix)-mute") {
                Task { try? await environment.chatService.setMuted(!isMuted, conversationID: conversationID(), accountID: accountID) }
            }
        ]
    }

    /// Move Up and Move Down for a row in the Pinned section, each only where the row has a neighbor to swap with:
    /// unavailable items are hidden rather than dimmed.
    private func moveItems(_ move: PinnedMove?, identifierPrefix: String, environment: AppEnvironment) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if let order = move?.movedUp {
            items.append(item("Move Up", identifier: "\(identifierPrefix)-move-up") {
                Task { try? await environment.chatService.reorderPinned(visibleOrder: order) }
            })
        }
        if let order = move?.movedDown {
            items.append(item("Move Down", identifier: "\(identifierPrefix)-move-down") {
                Task { try? await environment.chatService.reorderPinned(visibleOrder: order) }
            })
        }
        return items
    }

    /// Move to Group: the account's groups, with the contact's checked and disabled, then No Group for a contact in any
    /// group, and New Group….
    private func moveToGroupItem(for contact: Contact, mode: GroupMoveMode, groupNames: [String]) -> NSMenuItem {
        var items = groupNames.map { name in
            let groupItem = item(name) { self.regroup(contact, mode.change(to: name)) }
            if contact.groups.contains(name) {
                groupItem.state = .on
                groupItem.isEnabled = false
            }
            return groupItem
        }
        if !items.isEmpty { items.append(.separator()) }
        if !contact.groups.isEmpty {
            items.append(item("No Group", identifier: "contact-context-no-group") { self.regroup(contact, .clear) })
        }
        items.append(item("New Group…", identifier: "contact-context-new-group") {
            self.openNewGroup(NewGroupRef(contact: contact, mode: mode))
        })
        return submenuItem("Move to Group", identifier: "contact-context-move-to-group", items: items)
    }

    /// Add to Group, Move to Group's Option alternate: the account's groups the contact isn't in, then New Group….
    private func addToGroupItem(for contact: Contact, groupNames: [String]) -> NSMenuItem {
        var items = groupNames.filter { !contact.groups.contains($0) }.map { name in
            item(name) { self.regroup(contact, GroupMoveMode.add.change(to: name)) }
        }
        if !items.isEmpty { items.append(.separator()) }
        items.append(item("New Group…", identifier: "contact-context-add-new-group") {
            self.openNewGroup(NewGroupRef(contact: contact, mode: .add))
        })
        let addItem = submenuItem("Add to Group", identifier: "contact-context-add-to-group", items: items)
        addItem.isAlternate = true
        addItem.keyEquivalentModifierMask = [.option]
        return addItem
    }

    private func canManageRoom(_ conversation: Conversation, accountID: UUID, environment: AppEnvironment) -> Bool {
        guard let nickname = conversation.roomNickname else { return false }
        let participants = environment.chatService.participants(forRoomJIDString: conversation.jid.description, accountID: accountID)
        return participants.first { $0.nickname == nickname }?.affiliation == .owner
    }

    /// One menu item whose action runs `run` via the single `@objc`
    /// trampoline (closures aren't valid `NSMenuItem` actions; this is the
    /// minimal target/action footprint).
    private func item(_ title: String, identifier: String? = nil, run: @escaping @MainActor () -> Void) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: "")
        menuItem.target = target
        menuItem.representedObject = MenuCommand(run)
        if let identifier {
            menuItem.setAccessibilityIdentifier(identifier)
        }
        return menuItem
    }

    /// An item opening a submenu of `items`. The submenu doesn't enable its items itself, so a disabled one stays so.
    private func submenuItem(_ title: String, identifier: String, items: [NSMenuItem]) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        menuItem.setAccessibilityIdentifier(identifier)
        let submenu = NSMenu(title: title)
        submenu.autoenablesItems = false
        for subitem in items {
            submenu.addItem(subitem)
        }
        menuItem.submenu = submenu
        return menuItem
    }
}
