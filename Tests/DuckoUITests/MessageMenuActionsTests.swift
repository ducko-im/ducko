import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoUI

/// What the right-click menu lists for a message, and how the bar at it splits that between its buttons and "…".
struct MessageMenuActionsTests {
    struct Kind: Sendable, CustomTestStringConvertible {
        let testDescription: String
        var isOutgoing = false
        var stanzaID: String? = "m1"
        var serverID: String?
        var type = "chat"
        var isModerator = false
        var file: String?
        /// A file shared as this link, and whether the user's own copy of it is still there.
        var link: String?
        var isSentFileThere = false
        var change: @Sendable (inout ChatMessage) -> Void = { _ in }
        let menu: [MessageAction]

        var message: ChatMessage {
            var message = ChatMessage(
                id: UUID(), conversationID: UUID(), stanzaID: stanzaID, serverID: serverID, fromJID: "bob@example.com",
                body: link ?? file.map { "file://\($0)" } ?? "Hi", timestamp: Date(), isOutgoing: isOutgoing, isDelivered: false, isEdited: false, type: type,
                attachments: link.map { [Attachment(id: UUID(), url: $0)] }
                    ?? file.map { [Attachment.locallySaved(id: UUID(), fileURL: URL(fileURLWithPath: $0))] } ?? []
            )
            change(&message)
            return message
        }

        var actions: [MessageAction] {
            let message = message
            let sentFile = SentFile(path: "/tmp/a.png", size: 1, modificationDate: .distantPast)
            let sentFiles = isSentFileThere ? Dictionary(uniqueKeysWithValues: message.attachments.map { ($0.id, sentFile) }) : [:]
            return MessageAction.applying(
                to: message, sentFiles: sentFiles, canReact: message.isReplyable && message.errorText == nil, isGroupchat: type == "groupchat",
                isModerator: isModerator
            )
        }
    }

    private static let fileLink = "https://upload.example.com/a.png"
    private static let encryptedLink = "aesgcm://upload.example.com/a.png#" + String(repeating: "ab", count: 44)

    private static let kinds = [
        Kind(testDescription: "received", menu: [.copy, .reply, .react]),
        Kind(testDescription: "sent", isOutgoing: true, menu: [.copy, .reply, .react, .edit, .retract]),
        Kind(testDescription: "received without an id", stanzaID: nil, menu: [.copy]),
        Kind(testDescription: "received file", file: "/tmp/a.png", menu: [.copy, .reply, .react, .revealInFinder]),
        Kind(testDescription: "sent file", isOutgoing: true, file: "/tmp/a.png", menu: [.copy, .reply, .react, .revealInFinder, .retract]),
        Kind(testDescription: "received link to a file", link: fileLink, menu: [.copy, .reply, .react, .saveToDownloads]),
        Kind(
            testDescription: "uploaded file that is still there", isOutgoing: true, link: fileLink, isSentFileThere: true,
            menu: [.copy, .reply, .react, .revealInFinder, .retract]
        ),
        Kind(testDescription: "uploaded file that is gone", isOutgoing: true, link: fileLink, menu: [.copy, .reply, .react, .saveToDownloads, .retract]),
        Kind(testDescription: "encrypted file", link: encryptedLink, change: { $0.isEncrypted = true }, menu: [.copy, .reply, .react, .saveToDownloads]),
        Kind(testDescription: "encrypted file's link in the clear", link: encryptedLink, menu: [.copy, .reply, .react]),
        Kind(testDescription: "sent and failed", isOutgoing: true, change: { $0.errorText = "Refused" }, menu: [.copy, .reply, .edit, .retract]),
        Kind(testDescription: "undecryptable", change: { $0.isUndecryptable = true }, menu: []),
        Kind(testDescription: "retracted", serverID: "s1", type: "groupchat", isModerator: true, change: { $0.isRetracted = true }, menu: []),
        Kind(testDescription: "received call", stanzaID: nil, serverID: "s1", change: { $0.call = CallRecord(callID: "c1", outcome: .missed) }, menu: []),
        Kind(testDescription: "placed call", isOutgoing: true, stanzaID: nil, serverID: "s1", change: { $0.call = CallRecord(callID: "c1", outcome: .missed) }, menu: []),
        Kind(testDescription: "sent to a room, not echoed yet", isOutgoing: true, type: "groupchat", menu: [.copy, .edit]),
        Kind(testDescription: "sent to a room", isOutgoing: true, serverID: "s1", type: "groupchat", menu: [.copy, .reply, .react, .edit, .retract]),
        Kind(testDescription: "from an occupant", serverID: "s1", type: "groupchat", menu: [.copy, .reply, .react]),
        Kind(
            testDescription: "from an occupant, seen by a moderator", serverID: "s1", type: "groupchat", isModerator: true,
            menu: [.copy, .reply, .react, .moderate]
        )
    ]

    @Test(arguments: kinds)
    func `right-click lists every action that applies, and "…" those the bar has no button for`(kind: Kind) {
        #expect(kind.actions == kind.menu)

        let bar = MessageBarContent(actions: kind.actions, place: .besideBubble(hasMark: false))
        #expect(bar?.buttons == (kind.menu.isEmpty ? nil : [.react, .reply].filter(kind.menu.contains)))
        #expect(bar?.more == (kind.menu.isEmpty ? nil : kind.menu.filter { $0 != .react && $0 != .reply }))
    }
}

@MainActor
struct MessageBarContentTests {
    private static let actions: [MessageAction] = [.copy, .reply, .react, .retract]

    @Test(arguments: [MessageBarContent.Place.besideBubble(hasMark: false), .onTile(width: 118)])
    func `React stands first and Reply after it where both have room`(place: MessageBarContent.Place) throws {
        let bar = try #require(MessageBarContent(actions: Self.actions, place: place))

        #expect(bar.buttons == [.react, .reply])
        #expect(bar.more == [.copy, .retract])
    }

    @Test(arguments: [MessageBarContent.Place.besideBubble(hasMark: true), .onTile(width: 117)])
    func `beside a mark and on a narrow tile, "…" is all there is and lists everything`(place: MessageBarContent.Place) throws {
        let bar = try #require(MessageBarContent(actions: Self.actions, place: place))

        #expect(bar.buttons.isEmpty)
        #expect(bar.more == Self.actions)
    }

    /// React stands nearest to the bubble, so last where the buttons run from right to left.
    @Test(arguments: [(false, false, 0.0), (false, true, 48.0), (true, false, 0.0), (true, true, 0.0)])
    func `the picker points at React, or at "…" where that holds it`(hasMark: Bool, isOutgoing: Bool, x: Double) async throws {
        let content = try #require(MessageBarContent(actions: Self.actions, place: .besideBubble(hasMark: hasMark)))
        let message = ChatMessage(
            id: UUID(), conversationID: UUID(), stanzaID: "m1", fromJID: ChatWindowFixture.jidString, body: "Hi", timestamp: Date(),
            isOutgoing: isOutgoing, isDelivered: false, isEdited: false, type: "chat"
        )
        let bar = try await MessageHoverBar(
            message: message, windowState: ChatWindowFixture.make().windowState, content: content, isOnTile: false, isPickerOpen: false,
            pickReaction: {}
        )

        #expect(bar.frameOfPickerButton == CGRect(x: x, y: 0, width: 24, height: 24))
    }

    /// The right-click menu offers React then too, and its picker hangs on the bar.
    @Test func `while a message is edited, only one a reaction is picked for has a bar`() async throws {
        let fixture = try await ChatWindowFixture.make()
        let sent = ChatMessage(
            id: UUID(), conversationID: fixture.conversationID, stanzaID: "m1", fromJID: ChatWindowFixture.jidString, body: "Hi", timestamp: Date(),
            isOutgoing: true, isDelivered: true, isEdited: false, type: "chat"
        )
        await fixture.transcripts.addMessage(sent)
        await fixture.windowState.refreshMessages()
        let message = try #require(fixture.windowState.messages.first)
        let hasBar = { (isPickingReaction: Bool) in
            fixture.windowState.barContent(for: message, at: .besideBubble(hasMark: false), isPickingReaction: isPickingReaction) != nil
        }
        #expect(hasBar(false))

        fixture.windowState.startEdit(of: message)

        #expect(!hasBar(false))
        #expect(hasBar(true))
    }
}
