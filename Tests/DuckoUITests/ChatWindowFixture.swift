import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoUI

/// One chat tab's state over in-memory stores, with its account and conversation in place.
@MainActor
struct ChatWindowFixture {
    nonisolated static let jidString = "bob@example.com"

    let windowState: ChatWindowState
    let environment: AppEnvironment
    let store: MockPersistenceStore
    let transcripts: MockTranscriptStore
    let accountID: UUID
    let conversationID: UUID
    /// Holds the counts of the reactions, which go with it.
    let preferences: PreferencesFixture

    /// With `omemoServer`, the account is connected through it, and encryption is on for the chat. Its contact, or the room's
    /// members, have the devices the server lists. `trustOnFirstUse` says whether undecided devices count as approved.
    ///
    /// `loads: false` leaves `load()` to the test, for the tests about what happens during it. A private chat with a room's
    /// occupant is opened by the occupant's address, `room@service/nick`.
    static func make(
        jidString: String = jidString,
        type: Conversation.ConversationType = .chat,
        linkPreviewFetcher: any LinkPreviewFetcher = NoOpLinkPreviewFetcher(),
        clientFactory: any XMPPClientFactory = DefaultXMPPClientFactory(),
        callEngine: (any CallMediaEngine)? = nil,
        requireTLS: Bool = true,
        omemoStore: (any OMEMOStore)? = nil,
        omemoServer: OMEMOServerFixture? = nil,
        trustOnFirstUse: Bool = true,
        downloadsDirectory: URL = .downloadsDirectory,
        sessionFiles: SessionFiles = SessionFiles(),
        uncachedFileDownload: @escaping FileTransferService.RemoteFileDownload = FileTransferService.fetchUncachedFile,
        loads: Bool = true
    ) async throws -> ChatWindowFixture {
        let store = MockPersistenceStore()
        let transcripts = MockTranscriptStore()
        let address = try #require(JID.parse(jidString))
        let occupantNickname: String? = if case let .full(occupant) = address { occupant.resourcePart } else { nil }
        let account = try makeAccount(requireTLS: requireTLS)
        await store.addAccount(account)
        let conversation = Conversation(
            id: UUID(),
            accountID: account.id,
            jid: address.bareJID,
            type: type,
            isMuted: false,
            unreadCount: 0,
            encryptionEnabled: omemoServer != nil,
            occupantNickname: occupantNickname,
            createdAt: Date()
        )
        await store.addConversation(conversation)
        let environment = AppEnvironment(
            store: store,
            transcripts: transcripts,
            credentialStore: NullCredentialStore(),
            omemoStore: omemoServer?.store ?? omemoStore,
            trustOnFirstUse: { trustOnFirstUse },
            linkPreviewFetcher: linkPreviewFetcher,
            downloadsDirectory: downloadsDirectory,
            sessionFiles: sessionFiles,
            uncachedFileDownload: uncachedFileDownload,
            clientFactory: omemoServer.map { MockXMPPClientFactory(transport: $0.transport, modules: $0.modules + [HTTPUploadModule()]) } ?? clientFactory,
            callEngine: callEngine
        )
        try await environment.accountService.loadAccounts()
        if let omemoServer {
            omemoServer.shareTrustGuard(of: environment.omemoService)
            try await MockServerSession(transport: omemoServer.transport).connect(environment, accountID: account.id)
        }
        let preferences = PreferencesFixture()
        let windowState = ChatWindowState(
            jidString: jidString, accountID: account.id, environment: environment, reactionSuggestions: ReactionSuggestions(defaults: preferences.defaults)
        )
        if loads {
            await windowState.load()
        }
        return ChatWindowFixture(
            windowState: windowState, environment: environment, store: store, transcripts: transcripts,
            accountID: account.id, conversationID: conversation.id, preferences: preferences
        )
    }

    private static func makeAccount(requireTLS: Bool) throws -> Account {
        try Account(
            id: UUID(),
            jid: #require(BareJID.parse("alice@example.com")),
            isEnabled: true,
            connectOnLaunch: false,
            requireTLS: requireTLS,
            createdAt: Date()
        )
    }
}
