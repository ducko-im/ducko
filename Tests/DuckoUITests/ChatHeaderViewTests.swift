import AppKit
import DuckoTestSupport
import DuckoXMPP
import Foundation
import SwiftUI
import Testing
@testable import DuckoCore
@testable import DuckoUI

@MainActor
struct ChatHeaderViewTests {
    private func drawsGreen(encryptionEnabled: Bool) throws -> Bool {
        let environment = AppEnvironment(store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
        let conversation = try Conversation(
            id: UUID(), accountID: UUID(), jid: #require(BareJID.parse("bob@example.com")), type: .chat,
            isMuted: false, unreadCount: 0, encryptionEnabled: encryptionEnabled, createdAt: Date()
        )
        let window = showInWindow(
            ChatHeaderView(conversation: conversation).environment(environment).environment(TranscriptScope()),
            size: CGSize(width: 400, height: 60)
        )
        defer { window.close() }
        let view = try #require(window.contentView)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        // The other half holds the avatar, whose color goes by the address.
        return (bitmap.pixelsWide / 2 ..< bitmap.pixelsWide).contains { x in
            (0 ..< bitmap.pixelsHigh).contains { y in
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.5 else { return false }
                return color.greenComponent > color.redComponent + 0.3 && color.greenComponent > color.blueComponent + 0.2
            }
        }
    }

    @Test func `the lock is green only while encryption is on`() throws {
        #expect(try drawsGreen(encryptionEnabled: true))
        #expect(try !drawsGreen(encryptionEnabled: false))
    }

    /// The part of the header that holds the avatar.
    private func avatar(in jidString: String, displayName: String? = nil, occupantNickname: String? = nil) throws -> Picture {
        let environment = AppEnvironment(store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
        var conversation = try Conversation(
            id: UUID(), accountID: UUID(), jid: #require(BareJID.parse(jidString)), type: .chat, isMuted: false, unreadCount: 0,
            occupantNickname: occupantNickname, createdAt: Date()
        )
        conversation.displayName = displayName
        return try picture(of: ChatHeaderView(conversation: conversation).environment(environment).environment(TranscriptScope())
            .frame(width: 400, height: 60).frame(width: 48, alignment: .leading).clipped())
    }

    @Test func `the header shows a person's initials on the color of their address`() throws {
        try #require(AvatarColors.of("bob@example.com") != AvatarColors.of("bob@example.org"))
        let bob = try avatar(in: "bob@example.com", displayName: "Bob")

        #expect(try bob != avatar(in: "bob@example.org", displayName: "Bob"))
        #expect(try bob != avatar(in: "bob@example.com", displayName: "Robert Miller"))
        #expect(try bob == avatar(in: "bob@example.com", displayName: "Bo"))
    }

    @Test func `a private chat's header shows the occupant's initials on the color of their nickname`() throws {
        let room = "room@conference.example.com"
        // Both have the initials "CA".
        try #require(AvatarColors.of("carol") != AvatarColors.of("carla"))

        #expect(try avatar(in: room, occupantNickname: "carol") != avatar(in: room, occupantNickname: "carla"))

        let sameColor = try #require((0 ..< 1000).lazy.map { "dave\($0)" }.first { AvatarColors.of($0) == AvatarColors.of("carol") })
        #expect(try avatar(in: room, occupantNickname: "carol") != avatar(in: room, occupantNickname: sameColor))
    }

    // MARK: - The Call Button

    /// A chat with someone outside the contact list, whose account is connected.
    private func connectedChat(jidString: String = ChatWindowFixture.jidString, type: Conversation.ConversationType = .chat) async throws -> ChatWindowFixture {
        let fixture = try await ChatWindowFixture.make(jidString: jidString, type: type, callEngine: SilentCallEngine())
        fixture.environment.accountService.connectionStates[fixture.accountID] = try .connected(#require(FullJID.parse("alice@example.com/mac")))
        return fixture
    }

    @Test func `the call button shows in a chat with one person whose account is connected`() async throws {
        let chat = try await connectedChat()
        #expect(chat.windowState.callButtonState == .call)
        chat.environment.accountService.connectionStates[chat.accountID] = .disconnected
        #expect(chat.windowState.callButtonState == .hidden)

        let room = try await connectedChat(jidString: "room@conference.example.com", type: .groupchat)
        #expect(room.windowState.callButtonState == .hidden)
        let occupant = try await connectedChat(jidString: "room@conference.example.com/carol")
        #expect(occupant.windowState.callButtonState == .hidden)
    }

    @Test(arguments: [
        ("carol@example.com", Call.Phase.live, CallButtonState.blocked),
        ("carol@example.com", .ringingHere, .blocked),
        (ChatWindowFixture.jidString, .proposing, .controls),
        (ChatWindowFixture.jidString, .live, .controls),
        // A call on another device leaves this one free.
        (ChatWindowFixture.jidString, .placedElsewhere, .call)
    ])
    func `the call button follows the current call`(peer: String, phase: Call.Phase, expected: CallButtonState) async throws {
        let chat = try await connectedChat()
        try chat.environment.callService.calls.append(makeCall(phase, with: peer, accountID: chat.accountID))

        #expect(chat.windowState.callButtonState == expected)
    }

    @Test func `a call that rings is accepted from the header once the chat connection is there`() async throws {
        let chat = try await connectedChat()
        let call = try makeCall(.ringingHere, accountID: chat.accountID)
        chat.environment.callService.calls.append(call)
        let state = chat.windowState.callButtonState
        #expect(state == .accept(callID: call.id, canAccept: true))
        #expect(state.isEnabled)
        #expect(state.tooltip == "Accept Call")

        chat.environment.accountService.connectionStates[chat.accountID] = .disconnected
        let waiting = chat.windowState.callButtonState
        #expect(waiting == .accept(callID: call.id, canAccept: false))
        #expect(!waiting.isEnabled)
        #expect(waiting.tooltip == IncomingCallContent.reconnecting)
        #expect(waiting.label == "Accept Call")
    }

    @Test func `the controls stay while the chat connection is away`() async throws {
        let chat = try await connectedChat()
        try chat.environment.callService.calls.append(makeCall(.live, accountID: chat.accountID))
        chat.environment.accountService.connectionStates[chat.accountID] = .disconnected

        #expect(chat.windowState.callButtonState == .controls)
    }

    @Test func `the call button waits while a call is being placed, and others are blocked`() async throws {
        let chat = try await connectedChat()
        let calls = chat.environment.callService
        calls.placing = try (#require(BareJID.parse(ChatWindowFixture.jidString)), chat.accountID)
        #expect(chat.windowState.callButtonState == .placing)

        calls.placing = try (#require(BareJID.parse("carol@example.com")), chat.accountID)
        #expect(chat.windowState.callButtonState == .blocked)
    }

    // MARK: - What Stands in the Way

    @Test(arguments: [true, false])
    func `a call that needs the user's say asks for it, and any other failure shows over the composer`(isServerSilent: Bool) async throws {
        let chat = try await connectedChat()
        let accounts = StrangerCallAccounts()
        if isServerSilent { accounts.services = nil }
        chat.environment.callService.accounts = accounts

        await chat.windowState.placeCall()

        #expect(chat.windowState.callQuestion == (isServerSilent ? nil : .directConnection(answering: nil)))
        #expect(chat.windowState.lastSendError == (isServerSilent ? CallError.relaysUnknown.localizedDescription : nil))
    }

    @Test(arguments: [Call.Phase.ringingHere, .quiet])
    func `agreeing to answer a call that is gone by then calls nobody`(phase: Call.Phase) async throws {
        let chat = try await connectedChat()
        let calls = chat.environment.callService
        calls.accounts = StrangerCallAccounts()
        let call = try makeCall(phase, accountID: chat.accountID)
        calls.calls.append(call)
        await chat.windowState.placeCall()
        #expect(chat.windowState.callQuestion == .directConnection(answering: call.id))

        calls.end(call.id, outcome: .missed, cause: .silent)
        await chat.windowState.placeCall(answering: call.id, allowsDirectConnection: true)

        #expect(calls.calls.isEmpty)
        #expect(chat.windowState.lastSendError == CallError.notRinging.localizedDescription)
    }

    @Test func `a refused microphone offers the way to System Settings`() async throws {
        let chat = try await ChatWindowFixture.make(callEngine: SilentCallEngine(allowsMicrophone: false))
        chat.environment.callService.accounts = StrangerCallAccounts()

        await chat.windowState.placeCall(allowsDirectConnection: true)

        #expect(chat.windowState.callQuestion == .microphone)
        #expect(chat.windowState.lastSendError == nil)
    }
}
