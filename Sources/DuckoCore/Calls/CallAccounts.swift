import DuckoXMPP
import Foundation

/// What calls need of the accounts, their contacts and their chats.
@MainActor
protocol CallAccounts: AnyObject {
    func isConnected(_ accountID: UUID) -> Bool
    func address(of accountID: UUID) -> BareJID?
    func isDoNotDisturb(_ accountID: UUID) -> Bool
    /// Whether the account knows a room at `jid`.
    func isRoom(_ jid: BareJID, accountID: UUID) -> Bool
    /// Whether a call to `jid` can reach anyone: a contact with a device that takes calls, or anyone outside the contact
    /// list, whose devices do not answer questions.
    func canBeCalled(_ jid: BareJID, accountID: UUID) -> Bool
    /// Asks the online devices of `jid` that have not told yet whether they take calls.
    func askForCallSupport(of jid: BareJID, accountID: UUID) async
    /// Whether `device` takes video in calls, or `nil` while that is not known, as for anyone outside the contact list.
    func takesVideo(_ device: FullJID, accountID: UUID) -> Bool?
    /// Whether `device` is known to show a camera and a screen next to each other.
    func takesTwoVideos(_ device: FullJID, accountID: UUID) -> Bool
    /// Whether the chat with `jid` is muted. True while that cannot be read, since a call that rings nobody wanted is worse
    /// than one that shows as missed.
    func isMuted(_ jid: BareJID, accountID: UUID) async -> Bool
    /// Whether `jid` is in the contact list as the server last sent it. False when that is not settled within `limit`.
    func isContact(_ jid: BareJID, accountID: UUID, within limit: Duration) async -> Bool
    /// The id the account's archive gave `message`, if the account's server vouches for it.
    func archiveID(of message: XMPPMessage, accountID: UUID) -> String?
    /// The STUN and TURN services of the account's server, asked for now.
    func services(accountID: UUID) async throws -> [ExternalServicesModule.Service]
    /// Sends `stanza` over the present connection.
    func send(_ stanza: any XMPPStanza, accountID: UUID) async throws
}

/// Reads the accounts, contacts and chats from the services that own them.
final class ServiceCallAccounts: CallAccounts {
    private weak var accountService: AccountService?
    private weak var chatService: ChatService?
    private weak var presenceService: PresenceService?
    private weak var rosterService: RosterService?
    private let contactFeatures: ContactFeatureResolver
    private let store: any PersistenceStore
    /// The rooms stored when each account's session started. The chats may not be loaded by then.
    private var storedRooms: [UUID: Set<BareJID>] = [:]

    init(
        accountService: AccountService, chatService: ChatService, presenceService: PresenceService, rosterService: RosterService,
        contactFeatures: ContactFeatureResolver, store: any PersistenceStore
    ) {
        self.accountService = accountService
        self.chatService = chatService
        self.presenceService = presenceService
        self.rosterService = rosterService
        self.contactFeatures = contactFeatures
        self.store = store
    }

    /// Notes the account's rooms before its session can deliver anything.
    func noteRooms(accountID: UUID) async {
        guard let conversations = try? await store.fetchConversations(for: accountID) else { return }
        storedRooms[accountID] = Set(conversations.filter { !$0.isDirectChat }.map(\.jid))
    }

    func isConnected(_ accountID: UUID) -> Bool {
        accountService?.isConnected(accountID) == true
    }

    func address(of accountID: UUID) -> BareJID? {
        accountService?.accounts.first { $0.id == accountID }?.jid
    }

    func isDoNotDisturb(_ accountID: UUID) -> Bool {
        presenceService?.displayedPresence(for: accountID).status == .dnd
    }

    func isRoom(_ jid: BareJID, accountID: UUID) -> Bool {
        storedRooms[accountID]?.contains(jid) == true
            || accountService?.roomModule(for: accountID)?.isInRoom(jid) == true
            || chatService?.openConversations.contains { $0.accountID == accountID && $0.jid == jid && !$0.isDirectChat } == true
    }

    func canBeCalled(_ jid: BareJID, accountID: UUID) -> Bool {
        guard isConnected(accountID), jid != address(of: accountID), !isRoom(jid, accountID: accountID) else { return false }
        return rosterService?.knownContact(jidString: jid.description, accountID: accountID) == nil
            || contactFeatures.takesCalls(jid, accountID: accountID)
    }

    func askForCallSupport(of jid: BareJID, accountID: UUID) async {
        await contactFeatures.refresh(for: jid, accountID: accountID)
    }

    func takesVideo(_ device: FullJID, accountID: UUID) -> Bool? {
        contactFeatures.takesVideo(device, accountID: accountID)
    }

    func takesTwoVideos(_ device: FullJID, accountID: UUID) -> Bool {
        contactFeatures.takesTwoVideos(device, accountID: accountID)
    }

    func isMuted(_ jid: BareJID, accountID: UUID) async -> Bool {
        guard let conversations = try? await store.fetchConversations(for: accountID) else { return true }
        return conversations.directChat(with: jid, accountID: accountID)?.isMuted == true
    }

    func isContact(_ jid: BareJID, accountID: UUID, within limit: Duration) async -> Bool {
        let contacts = try? await rosterService?.settledContacts(accountID: accountID, within: limit)
        return contacts?.contains { $0.jid == jid } == true
    }

    func archiveID(of message: XMPPMessage, accountID: UUID) -> String? {
        chatService.flatMap { $0.trustedServerID(in: InboundMessageMetadata(message), trustedBy: $0.accountStanzaIDAuthority(accountID: accountID)) }
    }

    func services(accountID: UUID) async throws -> [ExternalServicesModule.Service] {
        guard let module = await accountService?.connectedClient(for: accountID)?.module(ofType: ExternalServicesModule.self) else {
            throw XMPPClientError.notConnected
        }
        return try await module.services()
    }

    func send(_ stanza: any XMPPStanza, accountID: UUID) async throws {
        guard let client = accountService?.connectedClient(for: accountID) else { throw XMPPClientError.notConnected }
        try await client.send(stanza)
    }
}
