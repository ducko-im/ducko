import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private typealias Harness = UndecidedSendHarness
private typealias Person = LeftOutDevices.Person

private let account = UndecidedSendHarness.account
private let bob = UndecidedSendHarness.bob
private let carol = UndecidedSendHarness.carol
private let dave = UndecidedSendHarness.dave

/// Whether an encrypted send goes out, waits for the user's decision about a device, or is refused. In all of these, device
/// 1 is trusted, 2 and 9 are new, 3 is refused, and 4 is new and publishes no usable key.
@MainActor
struct ChatServiceUndecidedDevicesTests {
    private static let levels: [UInt32: OMEMOTrustLevel] = [1: .trusted, 3: .untrusted]

    /// Bob's and the account's other devices, and what comes of a message with `asksAboutUndecidedDevices` on and off, and
    /// of a change.
    struct Row: CustomTestStringConvertible {
        let bobs: [UInt32]
        let own: [UInt32]
        let asking: String
        let notAsking: String
        let change: String

        var testDescription: String {
            "bob \(bobs), own \(own)"
        }
    }

    nonisolated static let rows = [
        Row(bobs: [1], own: [], asking: "to bob/1, without nobody", notAsking: "to bob/1, without nobody", change: "to bob/1"),
        Row(bobs: [1], own: [9], asking: "decide about me/9", notAsking: "to bob/1, without me/9", change: "to bob/1"),
        Row(bobs: [1, 2], own: [], asking: "decide about bob/2", notAsking: "to bob/1, without bob/2", change: "to bob/1"),
        Row(bobs: [1, 2], own: [9], asking: "decide about bob/2 me/9", notAsking: "to bob/1, without bob/2 me/9", change: "to bob/1"),
        Row(bobs: [1, 3], own: [], asking: "to bob/1, without nobody", notAsking: "to bob/1, without nobody", change: "to bob/1"),
        Row(bobs: [2], own: [], asking: "decide about bob/2", notAsking: "decide about bob/2", change: "decide about bob/2"),
        Row(bobs: [2], own: [9], asking: "decide about bob/2 me/9", notAsking: "decide about bob/2", change: "decide about bob/2"),
        Row(bobs: [3, 2], own: [], asking: "decide about bob/2", notAsking: "decide about bob/2", change: "decide about bob/2"),
        Row(bobs: [3], own: [], asking: "none trusted", notAsking: "none trusted", change: "none trusted"),
        Row(bobs: [3], own: [9], asking: "none trusted", notAsking: "none trusted", change: "none trusted"),
        Row(bobs: [1, 4], own: [], asking: "to bob/1, without bob/4", notAsking: "to bob/1, without bob/4", change: "to bob/1"),
        Row(bobs: [4], own: [], asking: "no usable keys", notAsking: "no usable keys", change: "no usable keys"),
        Row(bobs: [4], own: [9], asking: "no usable keys", notAsking: "no usable keys", change: "no usable keys"),
        Row(bobs: [3, 4], own: [], asking: "no usable keys", notAsking: "no usable keys", change: "no usable keys")
    ]

    // MARK: - One Contact

    @Test(arguments: rows, [true, false])
    func `a message asks about every new device where it can, and anything else only when no device of the contact is trusted`(
        row: Row, asks: Bool
    ) async throws {
        let harness = try await Harness.connect(devices: [bob: row.bobs, account: row.own], levels: [bob: Self.levels(of: row.bobs)], asks: asks)
        harness.server.setBundle(.withoutPreKeys, of: 4, ownedBy: bob.description)

        for action in Harness.Action.allCases {
            let expected = action.isChange ? row.change : (asks ? row.asking : row.notAsking)
            #expect(try await harness.outcome(of: action) == expected, "\(action)")
        }

        // A file is refused before its upload with what would refuse its message.
        let expected = asks ? row.asking : row.notAsking
        let chat = try harness.chat()
        do {
            try await harness.chatService.requireDecidedDevices(inConversation: chat.id, accountID: harness.accountID)
            #expect(expected.hasPrefix("to "))
        } catch {
            #expect(try harness.refusal(error) == expected)
        }
        await harness.close()
    }

    @Test func `once the user decided about every device, the message goes to those they trust`() async throws {
        let harness = try await Harness.connect(devices: [bob: [2, 5], account: [9]])
        #expect(try await harness.outcome(of: .message) == "decide about bob/2 bob/5 me/9")

        for (deviceID, owner) in [(UInt32(2), bob), (9, account)] {
            try await harness.environment.omemoService.trustDevice(
                accountID: harness.accountID, peerJID: owner.description, deviceID: deviceID,
                fingerprint: harness.server.fingerprint(of: deviceID, ownedBy: owner.description)
            )
        }
        #expect(try await harness.outcome(of: .message) == "decide about bob/5")
        try await harness.environment.omemoService.untrustDevice(accountID: harness.accountID, peerJID: bob.description, deviceID: 5)

        #expect(try await harness.outcome(of: .message) == "to bob/2 me/9, without nobody")
        await harness.close()
    }

    @Test func `only a message that asks needs the key of a new device, and it does without one of the user's own`() async throws {
        let harness = try await Harness.connect(devices: [bob: [1, 2], account: [9]], levels: [bob: [1: .trusted]], asks: false)
        harness.server.setBundle(.unreadable, of: 2, ownedBy: bob.description)
        harness.server.setBundle(.unreadable, of: 9, ownedBy: testJIDString)

        for action in Harness.Action.allCases {
            let outcome = try await harness.outcome(of: action)
            #expect(outcome.hasPrefix("to bob/1"), "\(action): \(outcome)")
        }
        #expect(await harness.bundleRequests(for: 2) == 0)
        #expect(await harness.bundleRequests(for: 9) == 0)

        harness.chatService.asksAboutUndecidedDevices = true
        let error = await #expect(throws: ChatService.ChatServiceError.self) { try await harness.perform(.message) }
        if case .omemoDeviceListUnavailable(bob)? = error {} else { Issue.record("Threw \(String(describing: error))") }

        harness.server.setBundle(.published, of: 2, ownedBy: bob.description)
        try await harness.environment.omemoService.untrustDevice(accountID: harness.accountID, peerJID: bob.description, deviceID: 2)
        #expect(try await harness.outcome(of: .message) == "to bob/1, without me/9")
        await harness.close()
    }

    @Test func `with Trust On First Use on, a message goes to new devices without asking`() async throws {
        let harness = try await Harness.connect(devices: [bob: [2], account: [9]], trustOnFirstUse: true)

        #expect(try await harness.outcome(of: .message) == "to bob/2 me/9, without nobody")
        await harness.close()
    }

    @Test func `with encryption off, a new device holds nothing back, and nobody is named as left out`() async throws {
        let harness = try await Harness.connect(devices: [bob: [2]], encryptionEnabled: false)

        try await harness.perform(.message)
        try await harness.chatService.requireDecidedDevices(inConversation: harness.chat().id, accountID: harness.accountID)

        #expect(await harness.sentMessages().count { $0.contains("<body>secret</body>") } == 1)
        #expect(harness.reports.all.isEmpty)
        #expect(await harness.bundleRequests() == 0)
        await harness.close()
    }

    @Test func `the contact's unanswered request for unencrypted messages comes before a question about devices`() async throws {
        let harness = try await Harness.connect(devices: [bob: [2]])
        let chat = try harness.chat()
        try await harness.chatService.store.updateConversation(chat.id) {
            $0.plaintextRequest = PlaintextRequest(requester: bob.description, reason: nil, isConfirmed: false)
        }

        for action in Harness.Action.allCases {
            let error = await #expect(throws: ChatService.ChatServiceError.self, "\(action)") { try await harness.perform(action) }
            if case .plaintextRequested? = error {} else { Issue.record("\(action) threw \(String(describing: error))") }
        }
        #expect(await harness.sentMessages().isEmpty)
        await harness.close()
    }

    /// This device counts as trusted there, so only the others are asked about, and the account is named once.
    @Test func `a chat with oneself asks about the user's other devices`() async throws {
        let harness = try await Harness.connect(devices: [account: [9]])
        let send = { try await harness.chatService.sendMessage(to: account, body: "note", accountID: harness.accountID) }
        try await harness.chatService.setEncryptionEnabled(
            true, for: harness.chatService.openConversation(jidString: testJIDString, accountID: harness.accountID).id, accountID: harness.accountID
        )

        let error = await #expect(throws: ChatService.ChatServiceError.self) { try await send() }
        guard case let .undecidedDevices(_, undecided)? = error else { Issue.record("Threw \(String(describing: error))"); return }
        #expect(undecided.devices.map(\.deviceID) == [9])
        #expect(undecided.readerJIDs == [testJIDString])

        harness.chatService.asksAboutUndecidedDevices = false
        try await send()
        #expect(harness.reports.all.map(\.leftOut) == [
            LeftOutDevices(people: [Person(jid: testJIDString, undecidedDeviceIDs: [9], hasApprovedDevice: true)])
        ])
        await harness.close()
    }

    // MARK: - Rooms

    /// Runs `body` with the user in a room of `members`, whose `devices` and the account's are decided about as in the table.
    private func joinedRoom(
        _ devices: [BareJID: [UInt32]], members: [BareJID], asks: Bool, _ body: (Harness) async throws -> Void
    ) async throws {
        let harness = try await Harness.connect(devices: devices, levels: devices.mapValues(Self.levels(of:)), members: members, asks: asks)
        for member in members {
            harness.server.setBundle(.withoutPreKeys, of: 4, ownedBy: member.description)
        }
        try await harness.server.joinRoom(in: harness.environment)
        try await body(harness)
        await harness.close()
    }

    @Test(arguments: [true, false])
    func `a room message goes to the trusted devices without a question, and names whom it leaves out`(asks: Bool) async throws {
        let erin = try #require(BareJID.parse("erin@example.com"))
        let devices: [BareJID: [UInt32]] = [bob: [1, 2], carol: [], dave: [4], erin: [3], account: [9]]
        try await joinedRoom(devices, members: [bob, carol, dave, erin], asks: asks) { harness in
            for action in Harness.Action.allCases {
                let outcome = try await harness.outcome(of: action, inRoom: true)
                #expect(outcome == (action.isChange ? "to bob/1" : "to bob/1, without bob/2 carol dave/4 me/9"), "\(action)")
            }
            #expect(harness.reports.all.last?.leftOut == LeftOutDevices(people: [
                Person(jid: bob.description, undecidedDeviceIDs: [2], hasApprovedDevice: true),
                Person(jid: carol.description, undecidedDeviceIDs: [], hasApprovedDevice: false),
                Person(jid: dave.description, undecidedDeviceIDs: [4], hasApprovedDevice: false),
                Person(jid: testJIDString, undecidedDeviceIDs: [9], hasApprovedDevice: true)
            ]))
            try await harness.chatService.requireDecidedDevices(inConversation: harness.chat(inRoom: true).id, accountID: harness.accountID)
            for deviceID: UInt32 in [2, 4, 9] {
                #expect(await harness.bundleRequests(for: deviceID) == 0)
            }
        }
    }

    @Test(arguments: [true, false])
    func `when no member has a trusted device, everything waits for a decision about the members' new ones`(asks: Bool) async throws {
        let devices: [BareJID: [UInt32]] = [bob: [2, 4], carol: [], dave: [3, 5], account: [9]]
        try await joinedRoom(devices, members: [bob, carol, dave], asks: asks) { harness in
            for action in Harness.Action.allCases {
                let outcome = try await harness.outcome(of: action, inRoom: true)
                #expect(outcome == "decide about bob/2 dave/5", "\(action)")
            }
            let error = await #expect(throws: ChatService.ChatServiceError.self) {
                try await harness.chatService.requireDecidedDevices(inConversation: harness.chat(inRoom: true).id, accountID: harness.accountID)
            }
            guard case let .undecidedDevices(_, undecided)? = error else { Issue.record("Threw \(String(describing: error))"); return }
            #expect(!undecided.hasApprovedDevice)
            #expect(!undecided.isFirstDecision)
            #expect(undecided.readerJIDs == Set([bob, carol, dave].map(\.description)))
        }
    }

    @Test(arguments: [[3], [4], []] as [[UInt32]])
    func `when no decision can give a member a trusted device, a room message is refused without a question`(bobs: [UInt32]) async throws {
        try await joinedRoom([bob: bobs, account: [9]], members: [bob], asks: true) { harness in
            for action in Harness.Action.allCases {
                let outcome = try await harness.outcome(of: action, inRoom: true)
                #expect(outcome == "none trusted", "\(action)")
            }
        }
    }

    // MARK: - Decisions During a Send

    struct LateDecision: CustomTestStringConvertible {
        let bobs: [UInt32]
        let level: OMEMOTrustLevel
        var asks = false
        let message: String
        let change: String

        var testDescription: String {
            "bob \(bobs), 2 becomes \(level)\(asks ? ", asking" : "")"
        }
    }

    /// `ducko` stores a decision about bob's device 2 once the send has read the decisions, and before it reads them again
    /// to ask about the device.
    @Test(arguments: [
        LateDecision(bobs: [2], level: .trusted, message: "to bob/2, without nobody", change: "to bob/2"),
        LateDecision(bobs: [2], level: .trusted, asks: true, message: "to bob/2, without nobody", change: "to bob/2"),
        LateDecision(bobs: [2, 5], level: .trusted, message: "to bob/2, without bob/5", change: "to bob/2"),
        LateDecision(bobs: [2, 5], level: .trusted, asks: true, message: "decide about bob/5", change: "to bob/2"),
        LateDecision(bobs: [1, 2], level: .trusted, asks: true, message: "to bob/1 bob/2, without nobody", change: "to bob/1"),
        LateDecision(bobs: [2], level: .untrusted, message: "none trusted", change: "none trusted")
    ], [UndecidedSendHarness.Action.message, .reaction])
    func `a decision stored while a send looks at the devices counts for it`(late: LateDecision, action: UndecidedSendHarness.Action) async throws {
        let harness = try await Harness.connect(devices: [bob: late.bobs], levels: [bob: Self.levels(of: late.bobs)], asks: late.asks)
        try await decide(late.level, in: harness)

        #expect(try await harness.outcome(of: action) == (action.isChange ? late.change : late.message))
        // Only what asks about every device needs the key of one that is still undecided.
        #expect(await harness.bundleRequests(for: 5) == (late.bobs.contains(5) && late.asks && !action.isChange ? 1 : 0))
        await harness.close()
    }

    @Test func `a decision about the user's own device stored while a message looks at the devices counts for it`() async throws {
        let harness = try await Harness.connect(devices: [bob: [1], account: [9]], levels: [bob: [1: .trusted]])
        try await decide(.trusted, about: 9, of: account, in: harness)

        #expect(try await harness.outcome(of: .message) == "to bob/1 me/9, without nobody")
        await harness.close()
    }

    /// Bob signs out of his last device then.
    @Test(arguments: [UndecidedSendHarness.Action.message, .reaction])
    func `a contact who lists no device any more by the second look is refused for that`(action: UndecidedSendHarness.Action) async throws {
        let harness = try await Harness.connect(devices: [bob: [2]])
        let module = try #require(await harness.environment.accountService.connectedClient(for: harness.accountID)?.module(ofType: OMEMOModule.self))
        await beforeSecondLook(atDevicesOf: bob, in: harness) {
            try? harness.server.setDevices([], of: bob.description)
            _ = try? await module.fetchListedDevices(of: bob, forceRefresh: true)
        }

        let error = await #expect(throws: ChatService.ChatServiceError.self) { try await harness.perform(action) }
        if case .omemoNoLocalDevices(bob)? = error {} else { Issue.record("Threw \(String(describing: error))") }
        #expect(await harness.sentMessages().isEmpty)
        await harness.close()
    }

    @Test(arguments: [UndecidedSendHarness.Action.message, .reaction])
    func `a member's device trusted while a room send looks at the devices gets it`(action: UndecidedSendHarness.Action) async throws {
        try await joinedRoom([bob: [2, 5], carol: [6]], members: [bob, carol], asks: true) { harness in
            try await decide(.trusted, in: harness)

            let outcome = try await harness.outcome(of: action, inRoom: true)
            #expect(outcome == (action.isChange ? "to bob/2" : "to bob/2, without bob/5 carol/6"))
            for deviceID: UInt32 in [5, 6] {
                #expect(await harness.bundleRequests(for: deviceID) == 0)
            }
        }
    }

    private func decide(_ level: OMEMOTrustLevel, about deviceID: UInt32 = 2, of owner: BareJID = bob, in harness: Harness) async throws {
        let store = harness.server.store
        let decision = try OMEMOTrust(
            accountJID: testJIDString, peerJID: owner.description, deviceID: deviceID,
            fingerprint: harness.server.fingerprint(of: deviceID, ownedBy: owner.description), trustLevel: level
        )
        await beforeSecondLook(atDevicesOf: owner, in: harness) { try? await store.saveTrust(decision) }
    }

    /// `owner`'s rows are read before and after their lists, so the third read belongs to the second look.
    private func beforeSecondLook(atDevicesOf owner: BareJID, in harness: Harness, _ action: @escaping @Sendable () async -> Void) async {
        let store = harness.server.store
        await store.setBeforeDeviceLoad(of: owner.description) {
            await store.setBeforeDeviceLoad(of: owner.description) {
                await store.setBeforeDeviceLoad(of: owner.description, action)
            }
        }
    }

    // MARK: - Held Actions

    /// Neither the chat nor the message would keep the change from going out in the clear.
    @Test func `an action held for a message is over once encryption is switched off while an arrival is pending`() async throws {
        let harness = try await Harness.connect(devices: [bob: [200]])
        let (chat, accountID) = try (harness.chat(), harness.accountID)
        let message = ChatMessage(
            id: UUID(), conversationID: chat.id, stanzaID: "m1", fromJID: bob.description, body: "Lunch?", timestamp: Date(),
            isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
        )
        await harness.transcripts.addMessage(message)
        #expect(try await harness.chatService.storedForHeldAction(changing: message, in: chat, accountID: accountID)?.message?.id == message.id)
        let release = AsyncSemaphore()
        harness.chatService.holdArrivals(from: bob, accountID: accountID, until: release)

        let held = Task { try await harness.chatService.storedForHeldAction(changing: message, in: chat, accountID: accountID) != nil }
        await leaveTimeForUnwantedWork()
        var unencrypted = chat
        unencrypted.encryptionEnabled = false
        try await harness.environment.store.upsertConversation(unencrypted)
        await release.signal()

        #expect(try await !held.value)
        await harness.close()
    }

    // MARK: - Reactions Under the Pointer

    @Test(arguments: [false, true])
    func `asking how a reaction would go out looks up no key`(inRoom: Bool) async throws {
        try await joinedRoom([bob: [2], account: [9]], members: [bob], asks: true) { harness in
            let chat = try harness.chat(inRoom: inRoom)

            #expect(await !harness.chatService.reactionsGoUnencrypted(in: chat, accountID: harness.accountID))

            #expect(await harness.bundleRequests() == 0)
        }
    }

    private static func levels(of devices: [UInt32]) -> [UInt32: OMEMOTrustLevel] {
        levels.filter { devices.contains($0.key) }
    }
}
