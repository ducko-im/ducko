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
            // Armed: the second message waits for the first in the chat's queue.
            try await eventually { environment.chatService.conversationQueues.values.first?.pending == 2 }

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
            try await eventually { environment.chatService.conversationQueues.values.first?.pending == 2 }

            let waiting = environment.chatService.conversationQueues.values.first?.tail

            await environment.removeAccount(accountID, includeHistory: true)
            await release.signal()
            await waiting?.value
            await environment.shutdown(within: .seconds(5))

            #expect(await !transcripts.messages.contains { $0.body == "m2" })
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
