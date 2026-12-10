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
    private let presentSheet: (ContactListRowSheet) -> Void
    private let requestRemoval: (Contact) -> Void
    private let requestRoomRemoval: (Conversation) -> Void
    private let runRoomAction: RoomActionRunner
    private weak var target: AnyObject?
    private let action: Selector

    init(
        openChat: OpenChatAction, openWindow: OpenWindowAction?, transcriptScope: TranscriptScope?,
        presentSheet: @escaping (ContactListRowSheet) -> Void, requestRemoval: @escaping (Contact) -> Void,
        requestRoomRemoval: @escaping (Conversation) -> Void, runRoomAction: @escaping RoomActionRunner, target: AnyObject, action: Selector
    ) {
        self.openChat = openChat
        self.openWindow = openWindow
        self.transcriptScope = transcriptScope
        self.presentSheet = presentSheet
        self.requestRemoval = requestRemoval
        self.requestRoomRemoval = requestRoomRemoval
        self.runRoomAction = runRoomAction
        self.target = target
        self.action = action
    }

    /// `pinnedMove` is where the row can move within the Pinned section, nil for a row outside it.
    func menu(for row: ContactListRow, pinnedMove: PinnedMove?, environment: AppEnvironment) -> NSMenu? {
        switch row {
        case .header: nil
        case let .contact(_, contact, _): contactMenu(for: contact, pinnedMove: pinnedMove, environment: environment)
        case let .room(_, room): roomMenu(for: room, pinnedMove: pinnedMove, environment: environment)
        }
    }

    private func contactMenu(for contact: Contact, pinnedMove: PinnedMove?, environment: AppEnvironment) -> NSMenu {
        let conversation = environment.chatService.openConversations.directChat(with: contact.jid, accountID: contact.accountID)
        let menu = NSMenu()
        menu.addItem(item("Start Chat") {
            self.openChat(contact.jid.description, accountID: contact.accountID)
        })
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
            self.presentSheet(.rename(contact))
        })
        menu.addItem(item("Send Directed Presence", identifier: "send-directed-presence-menu-item") {
            Task { try? await environment.presenceService.sendDirectedPresence(to: contact.jid.description, accountID: contact.accountID) }
        })
        menu.addItem(.separator())
        menu.addItem(item(contact.isBlocked ? "Unblock" : "Block") {
            Task {
                if contact.isBlocked {
                    try? await environment.rosterService.unblockContact(jidString: contact.jid.description, accountID: contact.accountID)
                } else {
                    try? await environment.rosterService.blockContact(jidString: contact.jid.description, accountID: contact.accountID)
                }
            }
        })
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
        menu.addItem(.separator())
        menu.addItem(item("Invite User…") {
            self.presentSheet(.invite(conversation))
        })
        if canManageRoom(conversation, accountID: accountID, environment: environment) {
            menu.addItem(.separator())
            menu.addItem(item("Room Settings…", identifier: "room-settings-menu-item") {
                self.presentSheet(.roomSettings(conversation))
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

    /// Leave Room or Join, as the user is in the room or not, and Remove from List…. None of them is offered while
    /// the account is offline, while the room's join waits for its answer, or until the account's bookmarks are
    /// loaded: unavailable items are hidden rather than dimmed.
    private func membershipItems(for conversation: Conversation, accountID: UUID, environment: AppEnvironment) -> [NSMenuItem] {
        guard let membership = environment.chatService.roomMembership(forRoomJIDString: conversation.jid.description, accountID: accountID),
              membership != .joining, environment.bookmarksService.isBookmarkListSettled(accountID: accountID) else { return [] }
        let room = conversation.jid
        let membershipItem = if membership == .joined {
            item("Leave Room", identifier: "room-leave-menu-item") {
                self.runRoomAction(conversation, accountID) { try await environment.leaveRoom(room, accountID: accountID) }
            }
        } else {
            item("Join", identifier: "room-join-menu-item") {
                self.runRoomAction(conversation, accountID) {
                    try await environment.joinRoom(room, nickname: nil, password: nil, accountID: accountID)
                }
            }
        }
        let removeItem = item("Remove from List…", identifier: "room-remove-menu-item") {
            self.requestRoomRemoval(conversation)
        }
        return [membershipItem, removeItem]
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
}
