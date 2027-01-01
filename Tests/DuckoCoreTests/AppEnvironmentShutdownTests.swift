import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

@MainActor
private func makeEnvironment() -> AppEnvironment {
    AppEnvironment(
        store: MockPersistenceStore(),
        transcripts: MockTranscriptStore(),
        credentialStore: NullCredentialStore()
    )
}

// MARK: - Tests

enum AppEnvironmentShutdownTests {
    struct Shutdown {
        @Test
        @MainActor
        func `shutdown returns promptly when no service tasks are pending`() async {
            let environment = makeEnvironment()

            let clock = ContinuousClock()
            let elapsed = await clock.measure {
                await environment.shutdown(within: .seconds(3))
            }
            #expect(elapsed < .seconds(1))
        }

        @Test
        @MainActor
        func `shutdown cancels a pending task and returns once it unwinds`() async {
            let environment = makeEnvironment()
            let slow = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
            environment.registerPendingTaskForTesting(slow)

            let clock = ContinuousClock()
            let elapsed = await clock.measure {
                await environment.shutdown(within: .seconds(5))
            }
            // Cancellation unwinds the sleep, so shutdown returns well before the 5 s deadline.
            #expect(elapsed < .seconds(2))
            #expect(slow.isCancelled)
        }

        @Test
        @MainActor
        func `shutdown returns at the deadline when a task ignores cancellation`() async {
            let environment = makeEnvironment()
            // Swallows cancellation (`try?`) and runs past the deadline, so the bounded await in
            // `shutdown` must fall through on its own timer rather than wait for the task to finish.
            let stuck = Task {
                let end = ContinuousClock.now + .seconds(2)
                while ContinuousClock.now < end {
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
            environment.registerPendingTaskForTesting(stuck)

            let clock = ContinuousClock()
            let deadline = Duration.milliseconds(300)
            let elapsed = await clock.measure {
                await environment.shutdown(within: deadline)
            }
            #expect(elapsed >= deadline)
            #expect(elapsed < deadline + .seconds(1))
            #expect(stuck.isCancelled)

            _ = await stuck.value
        }
    }

    struct ArrivalDraining {
        /// The message may come from nowhere else, so neither the disconnect nor the shutdown's cancellation drops it.
        @Test
        @MainActor
        func `messages waiting to be stored when the account disconnects are stored and counted before the shutdown returns`() async throws {
            let store = MockPersistenceStore()
            let transcripts = MockTranscriptStore()
            let environment = AppEnvironment(store: store, transcripts: transcripts, credentialStore: NullCredentialStore())
            let accountID = try await environment.accountService.createAccount(jidString: testJIDString)
            let contact = try #require(BareJID(localPart: "contact", domainPart: "example.com"))
            await store.addConversation(Conversation(
                id: UUID(), accountID: accountID, jid: contact, type: .chat, isMuted: false, unreadCount: 0, createdAt: Date()
            ))
            let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
            await store.installConversationWriteGate(entered: entered, release: release)
            for id in ["m1", "m2"] {
                var message = XMPPMessage(type: .chat, to: JID.parse(testJIDString), id: id)
                message.from = .bare(contact)
                message.body = id
                environment.accountService.onEvent?(.messageReceived(message), accountID)
            }
            await entered.wait()
            // Armed: the second message waits for the first.
            try await eventually { environment.chatService.pendingArrivals(from: contact, accountID: accountID) == 2 }

            await environment.accountService.disconnect(accountID: accountID)
            let shutdown = Task { await environment.shutdown(within: .seconds(5)) }
            await release.signal()
            await shutdown.value

            #expect(await Set(transcripts.messages.map(\.body)) == ["m1", "m2"])
            #expect(try await store.fetchConversations(for: accountID).first?.unreadCount == 2)
        }
    }

    struct ArrivalDropping {
        /// Stored after the deletion, it would leave a transcript the user asked to delete.
        @Test
        @MainActor
        func `a message still waiting to be stored when its account is deleted with its history is not stored`() async throws {
            let store = MockPersistenceStore()
            let transcripts = MockTranscriptStore()
            let environment = AppEnvironment(store: store, transcripts: transcripts, credentialStore: NullCredentialStore())
            let accountID = try await environment.accountService.createAccount(jidString: testJIDString)
            let contact = try #require(BareJID(localPart: "contact", domainPart: "example.com"))
            await store.addConversation(Conversation(
                id: UUID(), accountID: accountID, jid: contact, type: .chat, isMuted: false, unreadCount: 0, createdAt: Date()
            ))
            let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
            await store.installConversationWriteGate(entered: entered, release: release)
            for id in ["m1", "m2"] {
                var message = XMPPMessage(type: .chat, to: JID.parse(testJIDString), id: id)
                message.from = .bare(contact)
                message.body = id
                environment.accountService.onEvent?(.messageReceived(message), accountID)
            }
            await entered.wait()
            try await eventually { environment.chatService.pendingArrivals(from: contact, accountID: accountID) == 2 }

            // The removal waits for the first message, which is being stored.
            let removal = Task { await environment.removeAccount(accountID, includeHistory: true) }
            try await eventually { environment.chatService.pendingArrivals(from: contact, accountID: accountID) == 0 }
            await release.signal()
            await removal.value
            await environment.shutdown(within: .seconds(5))

            #expect(await transcripts.messages.isEmpty)
            #expect(try await store.fetchAllConversations().isEmpty)
        }
    }

    struct ArrivalKeeping {
        @Test
        @MainActor
        func `messages still waiting when an account is removed with its history kept are stored`() async throws {
            let store = MockPersistenceStore()
            let transcripts = MockTranscriptStore()
            let environment = AppEnvironment(store: store, transcripts: transcripts, credentialStore: NullCredentialStore())
            let accountID = try await environment.accountService.createAccount(jidString: testJIDString)
            let contact = try #require(BareJID(localPart: "contact", domainPart: "example.com"))
            let release = AsyncSemaphore()
            environment.chatService.holdArrivals(from: contact, accountID: accountID, until: release)
            var message = XMPPMessage(type: .chat, to: JID.parse(testJIDString), id: "m1")
            message.from = .bare(contact)
            message.body = "m1"
            environment.accountService.onEvent?(.messageReceived(message), accountID)
            try await eventually { environment.chatService.pendingArrivals(from: contact, accountID: accountID) == 2 }

            let removal = Task { await environment.removeAccount(accountID, includeHistory: false) }
            await leaveTimeForUnwantedWork()
            await release.signal()
            await removal.value

            #expect(await transcripts.messages.map(\.body) == ["m1"])
            let chats = try await store.fetchAllConversations()
            #expect(chats.map(\.jid) == [contact])
            #expect(chats.first?.accountID == nil)
        }
    }

    /// What a message is stored as is decided by the session it came in, though its turn comes once that is gone.
    @MainActor
    struct ArrivalsOfAnEndedSession {
        private let room = BareJID(localPart: "room", domainPart: "conference.example.com")!

        private func stanza(_ id: String, from nickname: String = "bob", _ content: String) -> String {
            "<message from='\(room)/\(nickname)' to='\(testJIDString)/ducko' type='groupchat' id='\(id)'>\(content)"
                + "<stanza-id xmlns='urn:xmpp:sid:0' id='s-\(id)' by='\(room)'/></message>"
        }

        /// Joins the room, which advertises stanza-ids and is non-anonymous, and holds the store at the first message there.
        private func joinedHarness() async throws -> (harness: ActionHarness, chat: Conversation) {
            let harness = await ActionHarness(answeringDiscoOf: [])
            await harness.transports[0].answerDiscoInfo(of: room.description, features: [XMPPNamespaces.stanzaID, XMPPNamespaces.mucNonAnonymous])
            try await harness.connect()
            try await harness.joinLeavingBookmark(room)
            let chatService = harness.environment.chatService
            try await eventually { chatService.roomAdvertises(XMPPNamespaces.stanzaID, room: room, accountID: harness.accountID) }
            await harness.transport.simulateReceive(
                "<presence from='\(room)/bob'><x xmlns='http://jabber.org/protocol/muc#user'>"
                    + "<item affiliation='member' role='participant' jid='bob@example.org/phone'/></x></presence>"
            )
            try await eventually { chatService.participantCount(forRoomJIDString: room.description, accountID: harness.accountID) == 2 }
            return try await (harness, #require(harness.storedRoom(room)))
        }

        /// Receives `stanzas` with the first one held, disconnects, and lets them be stored.
        private func receive(_ stanzas: [String], beforeDisconnectOf harness: ActionHarness) async throws {
            let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
            await harness.store.installFetchConversationGate(entered: entered, release: release)
            for stanza in stanzas {
                await harness.transport.simulateReceive(stanza)
            }
            let chatService = harness.environment.chatService
            try await eventually { chatService.pendingArrivals(from: room, accountID: harness.accountID) == stanzas.count }
            await harness.environment.accountService.disconnect(accountID: harness.accountID)
            await release.signal()
            await harness.environment.shutdown(within: .seconds(5))
        }

        @Test func `room messages in line at a disconnect keep their server ids, and the changes behind them apply`() async throws {
            let (harness, chat) = try await joinedHarness()
            await harness.transcripts.addMessage(ChatMessage(
                id: UUID(), conversationID: chat.id, stanzaID: "own", fromJID: room.description, body: "Mine", timestamp: Date(), isOutgoing: true,
                isDelivered: false, isEdited: false, type: "groupchat"
            ))

            try await receive([
                stanza("m1", "<body>held</body>"), stanza("m2", "<body>moderated</body>"), stanza("m3", "<body>retracted</body>"),
                "<message from='\(room)' to='\(testJIDString)/ducko' type='groupchat'><retract xmlns='urn:xmpp:message-retract:1' id='s-m2'>"
                    + "<moderated xmlns='urn:xmpp:message-moderate:1' by='\(room)/mod'/></retract></message>",
                stanza("c3", "<retract xmlns='urn:xmpp:message-retract:1' id='s-m3'/>"),
                stanza("c1", "<reactions xmlns='urn:xmpp:reactions:0' id='s-m1'><reaction>👍</reaction></reactions>"),
                stanza("c0", from: "alice", "<body>Mine, fixed</body><replace xmlns='urn:xmpp:message-correct:0' id='own'/>")
            ], beforeDisconnectOf: harness)

            let stored = try await harness.transcripts.fetchMessages(for: chat.id, before: nil, limit: 10)
            let received = stored.filter { !$0.isOutgoing }.sorted { ($0.serverID ?? "") < ($1.serverID ?? "") }
            #expect(received.map(\.serverID) == ["s-m1", "s-m2", "s-m3"])
            #expect(received.map(\.isRetracted) == [false, true, true])
            #expect(received.first?.shownReactions.map(\.emoji) == ["👍"])
            #expect(stored.first(where: \.isOutgoing)?.body == "Mine, fixed")
        }

        @Test func `the echo of an own correction in line at a disconnect leaves the text of the one sent after it`() async throws {
            let (harness, chat) = try await joinedHarness()
            let original = ChatMessage(
                id: UUID(), conversationID: chat.id, stanzaID: "own", fromJID: room.description, body: "Helo", timestamp: Date(), isOutgoing: true,
                isDelivered: false, isEdited: false, type: "groupchat"
            )
            await harness.transcripts.addMessage(original)
            for text in ["First", "Second"] {
                try await harness.environment.chatService.sendCorrection(of: original, newBody: text, in: chat, accountID: harness.accountID)
            }
            let sent = try #require(await harness.transport.waitForSent { $0.contains("<body>First</body>") })
            let id = try #require(extractIQID(from: sent))

            try await receive([
                stanza("m1", "<body>held</body>"),
                stanza(id, from: "alice", "<body>First</body><replace xmlns='urn:xmpp:message-correct:0' id='own'/>")
            ], beforeDisconnectOf: harness)

            #expect(try await harness.transcripts.findMessage(id: original.id, conversationID: chat.id)?.body == "Second")
            #expect(await harness.transcripts.amendments.count == 2)
        }

        @Test func `an encrypted carbon in line at a disconnect is stored decrypted`() async throws {
            let harness = try await EncryptedSendHarness.connect()
            let carbon = try await ForwardedMessage(message: harness.sentByBob("hello", id: "b1"), timestamp: nil)
            let peer = try #require(carbon.message.from?.bareJID)
            let release = AsyncSemaphore()
            let chatService = harness.chatService
            chatService.holdArrivals(from: peer, accountID: harness.accountID, until: release)
            let receiving = Task { await chatService.handleEvent(.messageCarbonReceived(carbon), accountID: harness.accountID) }
            await Task { @MainActor in }.value

            await harness.accountService.disconnect(accountID: harness.accountID)
            await release.signal()
            await receiving.value

            #expect(await harness.transcripts.messages.map(\.body) == ["hello"])
        }

        @Test func `a message still in line once the account's removal disconnected it never begins`() async throws {
            let harness = await ActionHarness()
            let chatService = harness.environment.chatService
            let release = AsyncSemaphore()
            var hasBegun = false
            chatService.holdArrivals(from: room, accountID: harness.accountID, until: release)
            _ = chatService.takeUpArrival(from: room, accountID: harness.accountID) {
                hasBegun = true
                return nil
            }

            let ending = Task { await chatService.endQueuedOperations(accountID: harness.accountID) }
            try await eventually { chatService.chatQueues.isEmpty }
            await release.signal()
            await ending.value

            #expect(!hasBegun)
        }
    }

    struct OwnAvatarReadDraining {
        @Test
        @MainActor
        func `shutdown ends a read of the own vCard that another device's presence started`() async throws {
            let transport = MockTransport()
            let server = ScriptedAvatarServer()
            await server.serve(on: transport)
            await transport.answerDiscoInfo(of: testJIDString)
            let factory = MockXMPPClientFactory(
                transport: transport, modules: [ServiceDiscoveryModule(), PEPModule(), VCardModule(), PresenceModule(), MUCModule()]
            )
            let environment = AppEnvironment(
                store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: MockCredentialStore(), clientFactory: factory
            )
            let accountID = try await environment.accountService.createAccount(
                jidString: testJIDString, host: "example.com", port: 5222, requireTLS: false
            )
            let connection = Task { try await environment.accountService.connect(accountID: accountID, password: "secret") }
            await simulateNoTLSConnect(transport)
            try await connection.value
            // The first read ended, which advertised that there is no picture.
            _ = try await sentStanza(on: transport) { $0.contains("<presence") && $0.contains("<photo/>") }
            server.change { $0.vcardGet = .none }
            await transport.clearSentBytes()
            await transport.simulateReceive("""
            <presence from='\(testJIDString)/phone'><x xmlns='\(XMPPNamespaces.vcardAvatarUpdate)'>\
            <photo>\(String(repeating: "a", count: 40))</photo></x></presence>
            """)
            let read = try await sentStanza(on: transport, matching: isOwnVCardGet)

            await environment.shutdown(within: .seconds(5))

            #expect(environment.avatarService.takePendingTasks().isEmpty)
            let id = try #require(extractIQID(from: read))
            await transport.simulateReceive("<iq type='result' id='\(id)'>\(vcardBody(binval: AvatarPayloads.validPNGBase64))</iq>")
            await leaveTimeForUnwantedWork()
            #expect(environment.avatarService.ownAvatarHash(for: accountID) == nil)
            await environment.accountService.disconnect(accountID: accountID)
        }
    }

    struct ServiceTaskDraining {
        @Test
        @MainActor
        func `shutdown drains pending tasks owned by ChatService and FileTransferService`() async {
            let environment = makeEnvironment()
            let chatTask = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
            let fileTask = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
            environment.chatService.registerPendingTaskForTesting(chatTask)
            environment.fileTransferService.registerPendingTaskForTesting(fileTask)

            await environment.shutdown(within: .seconds(5))

            // shutdown concatenates each service's `takePendingTasks()`; dropping a source would leave the
            // corresponding task uncancelled.
            #expect(chatTask.isCancelled)
            #expect(fileTask.isCancelled)
        }

        @Test
        @MainActor
        func `ChatService takePendingTasks drains and clears typing-debounce tasks`() async throws {
            let store = MockPersistenceStore()
            let transcripts = MockTranscriptStore()
            let transport = MockTransport()
            let factory = MockXMPPClientFactory(transport: transport, modules: [ChatStatesModule()])
            let accountService = makeAccountService(store: store, clientFactory: factory)
            let chatService = ChatService(store: store, transcripts: transcripts, filterPipeline: MessageFilterPipeline())
            chatService.setAccountService(accountService)

            let connectTask = Task { @MainActor in
                try await accountService.createAndConnect(
                    jidString: testJIDString, password: "secret", host: "example.com", port: 5222
                )
            }
            await simulateNoTLSConnect(transport)
            let accountID = try await connectedAccountID(from: connectTask, on: accountService)

            let sendsChatStates = ChatPreferences.shared.enableChatStates
            defer { ChatPreferences.shared.enableChatStates = sendsChatStates }
            ChatPreferences.shared.enableChatStates = true
            let peer = try #require(BareJID(localPart: "contact", domainPart: "example.com"))
            await chatService.userIsTyping(in: peer, accountID: accountID)

            let drained = chatService.takePendingTasks()
            #expect(drained.count == 1)
            // The store is cleared, so a second drain is empty.
            #expect(chatService.takePendingTasks().isEmpty)
            for task in drained {
                task.cancel()
            }

            await accountService.disconnect(accountID: accountID)
        }
    }
}
