import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// A connected account with an encrypted chat with bob and one in a room, over `OMEMOServerFixture`. Trust On First Use is
/// off unless a test says otherwise.
@MainActor
struct UndecidedSendHarness {
    nonisolated static let account = BareJID.parse(testJIDString)!
    nonisolated static let bob = BareJID(localPart: "bob", domainPart: "example.com")!
    nonisolated static let carol = BareJID(localPart: "carol", domainPart: "example.com")!
    nonisolated static let dave = BareJID(localPart: "dave", domainPart: "example.com")!
    nonisolated static let room = BareJID(localPart: "room", domainPart: "conference.example.com")!

    /// What the user does in a chat.
    enum Action: CaseIterable {
        case message, reply, file, correction, retraction, reaction

        var isChange: Bool {
            switch self {
            case .message, .reply, .file: false
            case .correction, .retraction, .reaction: true
            }
        }
    }

    /// What `onDevicesLeftOut` was called with.
    @MainActor
    final class LeftOutReports {
        var all: [(conversation: Conversation, leftOut: LeftOutDevices)] = []
    }

    let server: OMEMOServerFixture
    let environment: AppEnvironment
    let transcripts: MockTranscriptStore
    let accountID: UUID
    let reports = LeftOutReports()

    var chatService: ChatService {
        environment.chatService
    }

    /// `devices` names the listed devices of bob, of the room's `members` and, beside this one, of the account. `levels`
    /// holds the user's decisions, each about the key the device publishes. `asks` is `asksAboutUndecidedDevices`.
    static func connect(
        devices: [BareJID: [UInt32]], levels: [BareJID: [UInt32: OMEMOTrustLevel]] = [:], members: [BareJID] = [bob], asks: Bool = true,
        trustOnFirstUse: Bool = false, encryptionEnabled: Bool = true
    ) async throws -> UndecidedSendHarness {
        let server = try await OMEMOServerFixture(
            account: testJIDString, devices: Dictionary(uniqueKeysWithValues: devices.map { ($0.key.description, $0.value) }),
            room: room.description, members: ([account] + members).map(\.description)
        )
        for (owner, decisions) in levels {
            for (deviceID, level) in decisions {
                try await server.store.saveTrust(OMEMOTrust(
                    accountJID: testJIDString, peerJID: owner.description, deviceID: deviceID,
                    fingerprint: server.fingerprint(of: deviceID, ownedBy: owner.description), trustLevel: level
                ))
            }
        }
        let store = MockPersistenceStore()
        let transcripts = MockTranscriptStore()
        let environment = AppEnvironment(
            store: store, transcripts: transcripts, credentialStore: NullCredentialStore(), omemoStore: server.store,
            trustOnFirstUse: { trustOnFirstUse },
            clientFactory: MockXMPPClientFactory(transport: server.transport, modules: server.modules + [HTTPUploadModule()])
        )
        environment.chatService.asksAboutUndecidedDevices = asks
        server.shareTrustGuard(of: environment.omemoService)
        let accountID = try await environment.accountService.createAccount(jidString: testJIDString, requireTLS: false)
        for (jid, type) in [(bob, Conversation.ConversationType.chat), (room, .groupchat)] {
            await store.addConversation(Conversation(
                id: UUID(), accountID: accountID, jid: jid, type: type, isMuted: false, unreadCount: 0,
                roomNickname: type == .groupchat ? "me" : nil, encryptionEnabled: encryptionEnabled, createdAt: Date()
            ))
        }
        _ = try await driveMockConnect(environment.accountService, accountID: accountID, transport: server.transport)
        try await environment.chatService.loadConversations(for: accountID)
        let harness = UndecidedSendHarness(server: server, environment: environment, transcripts: transcripts, accountID: accountID)
        let keep = environment.chatService.onDevicesLeftOut
        environment.chatService.onDevicesLeftOut = { [reports = harness.reports] conversation, leftOut in
            reports.all.append((conversation, leftOut))
            await keep?(conversation, leftOut)
        }
        return harness
    }

    func close() async {
        await environment.accountService.disconnect(accountID: accountID)
    }

    func chat(inRoom: Bool = false) throws -> Conversation {
        try #require(chatService.openConversations.first { $0.jid == (inRoom ? Self.room : Self.bob) })
    }

    // MARK: - Sending

    /// Carries out `action`. A reply and a change are about an encrypted message of the user's that is stored for it.
    func perform(_ action: Action, inRoom: Bool = false) async throws {
        let chat = try chat(inRoom: inRoom)
        switch action {
        case .message:
            try await chatService.sendMessage("secret", in: chat, accountID: accountID)
        case .reply:
            try await chatService.sendMessage("ok", in: chat, replyingTo: storedMessage(in: chat), accountID: accountID)
        case .file:
            let file = Attachment(id: UUID(), url: "https://upload.example.com/photo.png", fileName: "photo.png")
            try await chatService.sendUploadedFile(file, inConversation: chat.id, messageID: UUID(), accountID: accountID)
        case .correction:
            try await chatService.sendCorrection(of: storedMessage(in: chat), newBody: "Dinner?", in: chat, accountID: accountID)
        case .retraction:
            try await chatService.retractMessage(storedMessage(in: chat), in: chat, accountID: accountID)
        case .reaction:
            _ = try await chatService.toggleReaction("👍", on: storedMessage(in: chat), in: chat, acceptsUnencrypted: false, accountID: accountID)
        }
    }

    private func storedMessage(in chat: Conversation) async -> ChatMessage {
        let id = UUID()
        let message = ChatMessage(
            id: id, conversationID: chat.id, stanzaID: "m-\(id)", serverID: chat.type == .groupchat ? "s-\(id)" : nil,
            fromJID: chat.jid.description, body: "Lunch?", timestamp: Date(), isOutgoing: true, isDelivered: false, isEdited: false,
            type: chat.type.rawValue, isEncrypted: true
        )
        await transcripts.addMessage(message)
        return message
    }

    /// What came of `action`: the devices it was encrypted for, and those `onDevicesLeftOut` named when it was called, or
    /// why it was refused. Checks that a refused one sent, stored and reported nothing.
    func outcome(of action: Action, inRoom: Bool = false) async throws -> String {
        let sentBefore = await sentMessages().count
        let reportsBefore = reports.all.count
        let bodiesBefore = await sentBodies()
        let amendmentsBefore = await transcripts.amendments.count
        do {
            try await perform(action, inRoom: inRoom)
        } catch {
            #expect(await sentMessages().count == sentBefore, "\(action) was sent")
            #expect(await sentBodies() == bodiesBefore, "\(action) was stored")
            #expect(await transcripts.amendments.count == amendmentsBefore, "\(action) was stored")
            #expect(reports.all.count == reportsBefore, "\(action) was reported as sent")
            return try refusal(error, inRoom: inRoom)
        }
        let sent = await sentMessages()
        #expect(sent.count == sentBefore + 1, "\(action)")
        let recipients = try "to \(recipients(ofMessage: #require(sent.last)))"
        guard reports.all.count > reportsBefore else { return recipients }
        #expect(reports.all.count == reportsBefore + 1, "\(action) was reported more than once")
        let report = try #require(reports.all.last)
        #expect(try report.conversation.id == chat(inRoom: inRoom).id)
        let names = report.leftOut.people.flatMap { person in
            person.undecidedDeviceIDs.isEmpty ? [Self.name(person.jid)] : person.undecidedDeviceIDs.map { "\(Self.name(person.jid))/\($0)" }
        }
        return "\(recipients), without \(names.isEmpty ? "nobody" : names.joined(separator: " "))"
    }

    /// `error` as a refusal reads in the tests. The devices to decide about must come with the keys they publish.
    func refusal(_ error: any Error, inRoom: Bool = false) throws -> String {
        let jid = inRoom ? Self.room : Self.bob
        switch error {
        case let ChatService.ChatServiceError.undecidedDevices(conversationJID, undecided):
            #expect(conversationJID == jid)
            for device in undecided.devices {
                #expect(try device.fingerprint == server.fingerprint(of: device.deviceID, ownedBy: device.peerJID))
            }
            return "decide about \(undecided.devices.map { "\(Self.name($0.peerJID))/\($0.deviceID)" }.joined(separator: " "))"
        case let ChatService.ChatServiceError.omemoNoTrustedDevices(conversationJID):
            #expect(conversationJID == jid)
            return "none trusted"
        case let ChatService.ChatServiceError.omemoNoTrustedDevicesInRoom(roomJID, _):
            #expect(roomJID == jid)
            return "none trusted"
        case OMEMOModuleError.noUsableRecipientDevices:
            return "no usable keys"
        default:
            return "\(error)"
        }
    }

    private static func name(_ jid: String) -> String {
        guard jid != testJIDString else { return "me" }
        return BareJID.parse(jid)?.localPart ?? jid
    }

    // MARK: - Wire

    func sentStanzas() async -> [String] {
        await server.transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
    }

    func sentMessages() async -> [String] {
        await server.sentMessages()
    }

    /// How many messages of the user's were stored, but for those `storedMessage(in:)` stores.
    private func sentBodies() async -> Int {
        await transcripts.messages.count { $0.body != "Lunch?" }
    }

    /// How often a key was asked for, that of `deviceID` when given. The module's own check for stale bundles after setup
    /// names no owner and does not count.
    func bundleRequests(for deviceID: UInt32? = nil) async -> Int {
        await sentStanzas().count { stanza in
            stanza.contains(XMPPNamespaces.omemoBundles) && stanza.contains("<items") && stanza.contains(" to=\"")
                && (deviceID.map { stanza.contains("<item id=\"\($0)\"") } ?? true)
        }
    }

    func slotRequests() async -> Int {
        await sentStanzas().count { $0.contains(XMPPNamespaces.httpUpload) && $0.contains("<request") }
    }

    /// The devices `stanza` holds a key for, sorted.
    private func recipients(ofMessage stanza: String) throws -> String {
        try #require(OMEMOServerFixture.recipients(ofMessage: stanza)).flatMap { owner, deviceIDs in
            deviceIDs.map { "\(Self.name(owner))/\($0)" }
        }.sorted().joined(separator: " ")
    }
}
